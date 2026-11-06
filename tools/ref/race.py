"""A race replay (several cars): every car's laps, your pace against the AI, contacts and incidents.
Usage: race.py <replay> <track key as in the app's files>
Per car: 5 strings, int frames, int (6), frames x 300 bytes (same frame as replay.py), then a short block whose
length varies (36-44 bytes seen); the next car starts at the next string, found by scanning.
"""
import os
import struct
import sys

import numpy as np
from scipy.signal import savgol_filter
from scipy.spatial import cKDTree

import bestlaps as BL
import refline as R
from replay import FRAME, POS, GAS, BRAKE

G = 9.81


def read_all(path):
    b = open(path, 'rb').read()
    o = 0

    def i32(at=None):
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

    if i32() != 16:
        raise SystemExit('only replay version 16 is decoded')
    dt = struct.unpack_from('<d', b, o)[0] / 1000
    o += 8
    s(), s(), s()
    ncars, _, frames, objs = i32(), i32(), i32(), i32()
    o += frames * (4 + 12 * objs)
    ok_id = lambda t: t and all(ch in b'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-' for ch in t)

    def header_at(at):
        L = struct.unpack_from('<i', b, at)[0]
        if not 3 <= L <= 80:
            return False
        t = b[at + 4:at + 4 + L]
        if not ok_id(t) or b'_' not in t:
            return False
        L2 = struct.unpack_from('<i', b, at + 4 + L)[0]
        return 1 <= L2 <= 80

    end = len(b)
    if b[-8 - 23:-8] == b'__AC_SHADERS_PATCH_v1__':
        end = struct.unpack_from('<I', b, len(b) - 8)[0]     # CSP's own section starts here
    cars = []
    for c in range(ncars):
        car, driver = s(), s()
        s(), s(), s()
        nf = i32()
        i32()
        start = o
        # the frame size depends on the car (300 bytes for most; cars with more parts have more): find where the next
        # car starts and divide; what is left over (less than a frame) is the car's short trailing block
        if c < ncars - 1:
            nxt = next((at for at in range(start + nf * 200, min(end, start + nf * 800)) if header_at(at)), None)
            if nxt is None:
                raise SystemExit(f'car {c + 2}: header not found')
        else:
            nxt = end
        size = (nxt - start) // nf
        fr = np.frombuffer(b, dtype=np.uint8, count=nf * size, offset=start).reshape(nf, size)
        yaw = -fr[:, 32:34].copy().view('<f2').astype(float).ravel()     # heading (rad), same convention as atan2(vx, vz)
        cars.append(dict(car=car, driver=driver, size=size, yaw=yaw, pos=fr[:, POS:POS + 12].copy().view('<f4').reshape(nf, 3).astype(float),
                         gas=fr[:, GAS] / 255.0 if size == FRAME else None, brake=fr[:, BRAKE] / 255.0 if size == FRAME else None))
        o = nxt
    return dt, cars


def laps_of(idx, N, dt):
    wraps = np.where(np.diff(idx) < -N // 2)[0] + 1
    return [(a, b, (b - a) * dt) for a, b in zip(wraps[:-1], wraps[1:])], wraps


def main():
    path, tkey = sys.argv[1], sys.argv[2]
    dt, cars = read_all(path)
    me = cars[0]
    track = R.Track(BL.track_dir(tkey), R.Car(me['car']) if os.path.exists(os.path.join(R.CACHE, f"car_{me['car']}.txt")) else None) \
        if False else None
    # the track only needs the AI line: any exported car works for its width
    any_car = next(c['car'] for c in cars if os.path.exists(os.path.join(R.CACHE, f"car_{c['car']}.txt")))
    track = R.Track(BL.track_dir(tkey), R.Car(any_car))
    N = track.N
    tree = cKDTree(np.c_[track.px, track.pz])
    fmt = R.fmt
    print(f'{len(cars)} cars, {len(me["pos"]) * dt / 60:.1f} min at {1 / dt:.1f} Hz\n')

    rows = []
    for c in cars:
        p = c['pos']
        jump = np.r_[False, np.hypot(np.diff(p[:, 0]), np.diff(p[:, 2])) > 5]
        c['idx'] = tree.query(p[:, [0, 2]])[1]
        laps, wraps = laps_of(c['idx'], N, dt)
        clean = [(a, b2, t) for a, b2, t in laps if not jump[a:b2].any() and t > 60]
        c['laps'], c['clean'] = laps, clean
        c['finish'] = wraps[5] * dt if len(wraps) > 5 else None   # 5th lap completed (race start at first crossing)
        times = [t for _, _, t in clean]
        rows.append((c, min(times) if times else None, np.median(times) if times else None, len(laps)))

    print(' driver                 car                              laps  best      median')
    for c, best, med, nl in sorted(rows, key=lambda r: r[1] or 1e9):
        tag = '  <- you' if c is me else ''
        print(f" {c['driver'][:22]:22s} {c['car'][:32]:32s} {nl:4d}  {fmt(best) if best else '   -    '}  {fmt(med) if med else '   -'}{tag}")

    ai = [r for r in rows if r[0] is not me and r[1]]
    my = next(r for r in rows if r[0] is me)
    if ai and my[1]:
        ai_best = np.array([r[1] for r in ai])
        ai_med = np.array([r[2] for r in ai])
        print(f'\nyou: best {fmt(my[1])}, median {fmt(my[2])} | AI: best laps {fmt(ai_best.min())} to {fmt(ai_best.max())}, '
              f'median of their medians {fmt(np.median(ai_med))}')
        print(f'your median vs the AI median: {100 * (my[2] / np.median(ai_med) - 1):+.1f}%')

    # contacts: the other car's centre within a car length (nose to tail) and a car width (side by side) of yours, in
    # your car's frame. Centre distance alone missed nose-to-tail touches, where the centres are ~4.6 m apart.
    my_p, my_yaw = me['pos'], me['yaw']
    LEN, WID = 4.6, 2.0
    contacts = []
    for c in cars[1:]:
        n = min(len(my_p), len(c['pos']))
        dx, dz = c['pos'][:n, 0] - my_p[:n, 0], c['pos'][:n, 2] - my_p[:n, 2]
        fx, fz = np.sin(my_yaw[:n]), np.cos(my_yaw[:n])
        lon, lat = dx * fx + dz * fz, dx * fz - dz * fx
        close = np.where((np.abs(lon) < LEN) & (np.abs(lat) < WID))[0]
        last = -999
        for f in close:
            if f - last > 200:
                contacts.append((f, c['driver'], lon[f]))
            last = f
    print(f'\ncontacts with other cars (within a car length / width of yours): {len(contacts)}')
    for f, who, lo_ in sorted(contacts)[:15]:
        where = 'in front of you' if lo_ > 1.5 else ('behind you' if lo_ < -1.5 else 'beside you')
        print(f'  {f * dt / 60:5.2f} min, {track.step * me["idx"][f]:5.0f} m on the lap, {who}, {where}')

    # your incidents: lateral g above what the tyres give (a hit or a spin)
    p = my_p
    vx, vz = (savgol_filter(p[:, i], 11, 3, deriv=1, delta=dt) for i in (0, 2))
    ax, az = (savgol_filter(p[:, i], 11, 3, deriv=2, delta=dt) for i in (0, 2))
    sp = np.hypot(vx, vz)
    alat = np.abs(vx * az - vz * ax) / np.maximum(sp, 0.1)
    car = R.Car(me['car'])
    cap = car.look(car.lat, sp) / 0.92
    jump = np.r_[False, np.hypot(np.diff(p[:, 0]), np.diff(p[:, 2])) > 5]
    bad = np.convolve(jump.astype(float), np.ones(23), 'same') > 0
    hit = (sp > 8) & (sp < 100) & ~bad & (alat > 1.35 * cap)
    ev, last = [], -999
    for h in np.where(hit)[0]:
        if h - last > 150:
            ev.append(h)
        last = h
    print(f'\nyour incidents (lateral g above the tyres): {len(ev)}')
    for e in ev:
        near = min(((np.hypot(p[e, 0] - c['pos'][e, 0], p[e, 2] - c['pos'][e, 2]), c['driver']) for c in cars[1:] if e < len(c['pos'])))
        print(f'  {e * dt / 60:5.2f} min, {track.step * me["idx"][e]:5.0f} m, {sp[max(0, e - 60)] * 3.6:4.0f} -> {sp[min(len(sp) - 1, e + 60)] * 3.6:4.0f} km/h, '
              f'nearest car {near[0]:4.1f} m ({near[1]}), throttle {me["gas"][e] * 100:3.0f}% brake {me["brake"][e] * 100:3.0f}%')


if __name__ == '__main__':
    main()
