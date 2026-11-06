"""Model lap time on the app's saved line vs the best lap you really drove (from the learn_*.txt files)."""
import glob, os, re, subprocess
import numpy as np
import refline as R

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\assettocorsa"
APPDIR = os.path.join(GAME, 'apps', 'lua', 'CarLine')
CARS = os.path.join(GAME, 'content', 'cars')
TESTER = os.path.join(R.HERE, '..', 'bin', 'CarModelTester.exe')
CARLINE = os.path.join(R.APP)

def track_dir(key):
    """'ks_monza66_full' -> 'ks_monza66/full' (layout folders), or the plain folder."""
    cands = [key]
    parts = key.split('_')
    for i in range(len(parts) - 1, 0, -1):
        cands.append('_'.join(parts[:i]) + '/' + '_'.join(parts[i:]))
    for c in cands:
        if os.path.exists(os.path.join(R.TRACKS, c, 'ai', 'fast_lane.ai')):
            return c
    return None

def main():
    rows = []
    for lp in sorted(glob.glob(os.path.join(APPDIR, 'line_*.txt'))):
        name = os.path.basename(lp)[5:-4]
        if re.search(r'_(c\d+|w\d+_\d+)$', name):      # wet line variants: grip differs, skip
            continue
        car_id, _, tkey = name.partition('__')
        best = None
        for suffix in ('_opt', ''):
            lf = os.path.join(APPDIR, f'learn_{name}{suffix}.txt')
            if os.path.exists(lf):
                for line in open(lf):
                    if line.startswith('B;') and float(line.split(';')[1]) > 10000:
                        best = float(line.split(';')[1]) / 1000
                        break
            if best: break
        if not best:
            continue
        td = track_dir(tkey)
        if not td:
            continue
        cf = os.path.join(R.CACHE, f'car_{car_id}.txt')
        if not os.path.exists(cf):
            subprocess.run([TESTER, CARLINE, CARS, 'export', car_id, cf], capture_output=True)
            if not os.path.exists(cf):
                continue
        car = R.Car(car_id)
        track = R.Track(td, car)
        txt = open(lp).read().split('\n')
        n = np.array([float(x) for x in txt[1].split(',') if x.strip()])
        if len(n) != track.N:
            n = np.interp(np.linspace(0, len(n), track.N, endpoint=False), np.arange(len(n)), n)
        lap, _ = R.lap_time(track, car, n)
        rows.append((car_id, td, best, lap))
        print(f'{car_id:34s} {td:26s} your best {R.fmt(best)}  model {R.fmt(lap)}  model is {100*(best-lap)/best:5.1f}% faster ({best-lap:+.1f} s)', flush=True)
    if rows:
        pct = [100*(b-l)/b for _, _, b, l in rows]
        print(f'\n{len(rows)} cases: median {np.median(pct):.1f}% faster, range {min(pct):.1f}% to {max(pct):.1f}%')


if __name__ == '__main__':
    main()
