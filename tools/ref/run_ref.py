"""Benchmark: lineopt.lua's line vs the reference optimum, for several cars and tracks (same lap-time model).

Usage: run_ref.py [car,car,...] [track,track,...]      (cars need cache\\car_<id>.txt: see README.md)
Writes cache\\results.csv (one row per case, appended as it goes) and cache\\line_<car>__<track>.npz.
"""
import csv
import os
import sys
import time

import numpy as np

import refline as R

CARS = sys.argv[1].split(',') if len(sys.argv) > 1 else ['bmw_z4_gt3', 'ks_mazda_miata', 'f1_2025_a525', 'bmw_m3_e30']
TRACKS = sys.argv[2].split(',') if len(sys.argv) > 2 else ['ks_laguna_seca', 'fn_imola', 'fn_hungaroring',
                                                           'ks_brands_hatch/gp', 'ks_barcelona/layout_gp', 'fn_losail']
out = os.path.join(R.CACHE, 'results.csv')
new = not os.path.exists(out)
fields = ['car', 'track', 'length_m', 'ai', 'smooth', 'app', 'ref', 'gap_s', 'gap_pct', 'smooth_gain_s', 'app_gain_s',
          'ref_gain_s', 'app_w2', 'smooth_w2', 'ref_w2', 'app_secs', 'ref_secs', 'ref_rounds', 'ref_status']
with open(out, 'a', newline='') as fh:
    wr = csv.DictWriter(fh, fields)
    if new:
        wr.writeheader()
    for car_id in CARS:
        car = R.Car(car_id)
        for name in TRACKS:
            if not os.path.exists(os.path.join(R.TRACKS, name, 'ai', 'fast_lane.ai')):
                print(f'skip {name}: no ai\\fast_lane.ai', flush=True)
                continue
            t0 = time.time()
            track = R.Track(name, car)
            print(f'{car_id} {name}: {track.N} points', flush=True)
            app = R.run_app(track, car)
            print(f"    lineopt.lua done: {R.fmt(app['lua_refined'])} in {app['t_smooth'] + app['t_refined']:.0f}s", flush=True)
            ref = R.run_reference(track, car, app['n_refined'], log=lambda m: print(m, flush=True))
            ai = R.lap_time(track, car, 0 * app['n_smooth'])[0]
            sm, ap, rf = app['lua_smooth'], app['lua_refined'], ref['lap']
            row = dict(car=car_id, track=name, length_m=round(track.length), ai=round(ai, 3), smooth=round(sm, 3),
                       app=round(ap, 3), ref=round(rf, 3), gap_s=round(ap - rf, 3), gap_pct=round(100 * (ap - rf) / ap, 2),
                       smooth_gain_s=round(ai - sm, 3), app_gain_s=round(ai - ap, 3), ref_gain_s=round(ai - rf, 3),
                       app_w2=round(R.lap_time(track, car, app['n_refined'], 2)[0], 3),
                       smooth_w2=round(R.lap_time(track, car, app['n_smooth'], 2)[0], 3),
                       ref_w2=round(R.lap_time(track, car, ref['n'], 2)[0], 3),
                       app_secs=round(app['t_refined'], 1), ref_secs=round(ref['seconds'], 1),
                       ref_rounds=len(ref['history']) - 1, ref_status=ref['status'])
            wr.writerow(row)
            fh.flush()
            np.savez(os.path.join(R.CACHE, f'line_{car_id}__{name.replace("/", "-")}.npz'), smooth=app['n_smooth'],
                     app=app['n_refined'], ref=ref['n'], px=track.px, pz=track.pz, sx=track.sx, sz=track.sz,
                     lo=track.lo, hi=track.hi)
            print(f"{car_id:16s} {name:18s} AI {R.fmt(ai)}  smooth {R.fmt(sm)}  app {R.fmt(ap)}  ref {R.fmt(rf)}  "
                  f"gap {ap - rf:+.2f} s ({row['gap_pct']}%)  [{time.time() - t0:.0f}s]", flush=True)
