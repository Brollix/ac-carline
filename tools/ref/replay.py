"""Your best lap from an AC replay against the app's line (old model and new model): speed, brake and throttle.

Replay format (version 16, single car), decoded here:
  header: int version, double interval_ms, 3 strings (weather, track, layout), int cars, int current, int frames,
          int track_objects, then frames x (4 + 12 * track_objects) bytes of track data
  car:    5 strings (car, driver, nation, team, skin), int frames, int (unknown), then frames x 300 bytes
  frame:  bytes 20-31 position x, y, z (float32); byte 264 throttle (0-255); byte 265 brake (0-255)
          (the pedals were found by correlating every byte with the acceleration computed from the positions)
Usage: replay.py <replay> <car> <track key as in the app's files, e.g. miami_f1_layout_f1_2025>
"""
import os
import struct
import sys

import numpy as np
from scipy.spatial import cKDTree

import bestlaps as BL
import fastopt as F
import refline as R

FRAME, POS, GAS, BRAKE = 300, 20, 264, 265


def read_replay(path):
    b = open(path, 'rb').read()
    o = 0

    def i32():
        nonlocal o
        v = struct.unpack_from('<i', b, o)[0]
        o += 4
        return v

    def s():
        nonlocal o
        n = i32()
        v = b[o:o + n].decode('ascii', 'replace')
        o += n
        return v

    version = i32()
    if version != 16:
        raise SystemExit(f'replay version {version}: only 16 is decoded')
    interval = struct.unpack_from('<d', b, o)[0] / 1000
    o += 8
    s(), s(), s()
    cars, _, frames, objs = i32(), i32(), i32(), i32()
    if cars != 1:
        raise SystemExit(f'{cars} cars in the replay: only single-car replays are decoded')
    o += frames * (4 + 12 * objs)
    car = s()
    for _ in range(4):
        s()
    n = i32()
    i32()
    fr = np.frombuffer(b, dtype=np.uint8, count=n * FRAME, offset=o).reshape(n, FRAME)
    pos = fr[:, POS:POS + 12].copy().view('<f4').reshape(n, 3).astype(float)
    return car, interval, pos, fr[:, GAS] / 255.0, fr[:, BRAKE] / 255.0


def main():
    path, car_id, tkey = sys.argv[1], sys.argv[2], sys.argv[3]
    rcar, dt, pos, gas, brake = read_replay(path)
    track = R.Track(BL.track_dir(tkey), R.Car(car_id))
    N, step = track.N, track.step
    idx = cKDTree(np.c_[track.px, track.pz]).query(pos[:, [0, 2]])[1]

    # laps: the track index wraps from the end to the start
    wraps = np.where(np.diff(idx) < -N // 2)[0] + 1
    laps = [(a, b2) for a, b2 in zip(wraps[:-1], wraps[1:])]
    if not laps:
        raise SystemExit('no complete lap in the replay')
    times = [(b2 - a) * dt for a, b2 in laps]
    a, b2 = laps[int(np.argmin(times))]
    print(f'{rcar}: {len(laps)} complete laps, best {R.fmt(min(times))} (laps: {", ".join(R.fmt(t) for t in times)})')

    # best lap on the track points: speed from the positions, pedals as recorded
    seg = slice(a, b2)
    v = np.hypot(np.diff(pos[seg, 0], append=pos[b2, 0]), np.diff(pos[seg, 2], append=pos[b2, 2])) / dt
    v = np.convolve(v, np.ones(5) / 5, mode='same')
    you_v, you_g, you_b = np.full(N, np.nan), np.full(N, np.nan), np.full(N, np.nan)
    for k, j in enumerate(idx[seg]):
        you_v[j], you_g[j], you_b[j] = v[k], gas[a + k], brake[a + k]
    ok = ~np.isnan(you_v)
    for arr in (you_v, you_g, you_b):
        arr[~ok] = np.interp(np.where(~ok)[0], np.where(ok)[0], arr[ok])

    # the app's line, with the app's margins: old model (flat calibration, no friction circle) and new model
    SAFE = 0.95
    txt = open(os.path.join(BL.APPDIR, f'line_{car_id}__{tkey}.txt')).read().split('\n')
    n = np.array([float(x) for x in txt[1].split(',') if x.strip()])
    n = np.interp(np.linspace(0, len(n), N, endpoint=False), np.arange(len(n)), n)
    cal = os.environ.get('OLD_CAL') or open(os.path.join(BL.APPDIR, f'calib_{car_id}.txt')).read().strip()
    cl, cb = (float(x) for x in cal.split(';')) if ';' in cal and not cal.startswith('v2') else (1.0, 1.0)
    old, new = R.Car(car_id), R.Car(car_id)
    old.lat, old.brk = old.lat * cl * SAFE, old.brk * cb * SAFE
    new.lat, new.brk = new.lat * SAFE, new.brk * SAFE
    _, k, vo = F.Sim(track, old).profile(n)
    _, _, vn = F.Sim(track, new, gg=True).profile(n)

    rms = lambda m: np.sqrt(np.mean((you_v - m) ** 2)) * 3.6
    print(f'speed difference over the whole lap (RMS): old line {rms(vo):.0f} km/h, new line {rms(vn):.0f} km/h')
    print(f'lap of each line: old {R.fmt(np.sum(step / np.maximum(1, vo)))}, new {R.fmt(np.sum(step / np.maximum(1, vn)))}\n')

    # corners: the app's own corner points
    corners = []
    for line in open(os.path.join(BL.APPDIR, f'learn_{car_id}__{tkey}_opt.txt')):
        f = line.split(';')
        if len(f) >= 14 and f[0].isdigit():
            corners.append(int(int(f[0]) * N / len(n)))

    def back_from(apex, braking, limit):
        """Metres before the apex where the braking run that ends at the apex begins (None if no braking).
        It never looks past the previous corner (limit, in points), so two corners' braking don't merge."""
        i, gaps, first = apex, 0, None
        for o in range(0, limit):
            j = (apex - o) % N
            if braking(j):
                first, gaps = o, 0
            elif first is not None:
                gaps += 1
                if gaps > 3:
                    break
        return None if first is None else first * step

    print(' corner | min speed km/h        | brake starts, metres before the apex | full throttle again')
    print('        |  you   old   new      |  you    old    new                  | metres after your apex')
    w = int(60 / step)
    for c, m in enumerate(corners, 1):
        prev = corners[c - 2]
        limit = max(1, ((m - prev) % N) // 2 + w) if len(corners) > 1 else int(400 / step)
        win = [(m + o) % N for o in range(-w, w + 1)]
        ya = win[int(np.argmin(you_v[win]))]
        oa = win[int(np.argmin(vo[win]))]
        na = win[int(np.argmin(vn[win]))]
        yb = back_from(ya, lambda j: you_b[j] > 0.1, limit)
        ob = back_from(oa, lambda j: vo[j] > vo[(j + 1) % N] + 1e-6, limit)
        nb = back_from(na, lambda j: vn[j] > vn[(j + 1) % N] + 1e-6, limit)
        on = next((o * step for o in range(int(300 / step)) if you_g[(ya + o) % N] > 0.9), None)
        fmt = lambda x: '  -  ' if x is None else f'{x:5.0f}'
        print(f'  C{c:<4d}|  {you_v[ya]*3.6:4.0f}  {vo[oa]*3.6:4.0f}  {vn[na]*3.6:4.0f}      | {fmt(yb)}  {fmt(ob)}  {fmt(nb)}'
              f'                  | {fmt(on)}')


if __name__ == '__main__':
    main()
