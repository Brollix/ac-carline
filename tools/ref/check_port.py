"""Checks that the Python lap_time() gives the same lap times lineopt.lua reports (so both sides judge a line
the same way), and times the app's optimizer. Usage: check_port.py <car> <track>"""
import sys
import time

import refline as R

car = R.Car(sys.argv[1])
track = R.Track(sys.argv[2], car)
print(f'{car.id} on {track.name}: {track.length:.0f} m, {track.N} points of {track.step:.2f} m, '
      f'width {track.hi.mean() - track.lo.mean():.1f} m usable')
t0 = time.time()
app = R.run_app(track, car)
print(f'lineopt.lua: smooth {app["t_smooth"]:.1f} s, refine {app["t_refined"]:.1f} s ({app["control_points"]} control points)')
for label, lua_lap, n in (('AI line', app['lua_ai'], 0 * app['n_smooth']),
                          ('smooth ', app['lua_smooth'], app['n_smooth']),
                          ('refined', app['lua_refined'], app['n_refined'])):
    py_lap, _ = R.lap_time(track, car, n)
    print(f'  {label}  lua {R.fmt(lua_lap)}  python {R.fmt(py_lap)}  diff {py_lap - lua_lap:+.4f} s')
