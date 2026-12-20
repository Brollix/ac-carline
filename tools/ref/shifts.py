"""How much lap time the model's 'instant gear change' is worth, from the car's own gearbox data."""
import os, re, subprocess, sys
import numpy as np
import refline as R, fastopt as F

GAME = r"C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\content\cars"
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
TESTER = os.path.join(ROOT, "tools", "bin", "CarModelTester.exe")
APP = os.path.join(ROOT, "app", "CarLine")
def raw(car, f): return subprocess.run([TESTER, APP, GAME, 'raw', car, f], capture_output=True, text=True).stdout
def val(txt, sec, key, default=None):
    cur = None
    for line in txt.splitlines():
        line = line.split(';')[0].strip()
        m = re.match(r'\[(.+)\]', line)
        if m: cur = m.group(1); continue
        if cur == sec and line.upper().startswith(key + '='):
            return float(line.split('=')[1].split(',')[0])
    return default

car_id, track_name = sys.argv[1], sys.argv[2]
car = R.Car(car_id); track = R.Track(track_name, car)
dt, en, ty = raw(car_id, 'drivetrain.ini'), raw(car_id, 'engine.ini'), raw(car_id, 'tyres.ini')
n_g = int(val(dt, 'GEARS', 'COUNT'))
ratios = [val(dt, 'GEARS', f'GEAR_{g}') for g in range(1, n_g + 1)]
final, t_up = val(dt, 'GEARS', 'FINAL'), val(dt, 'GEARBOX', 'CHANGE_UP_TIME', 0) / 1000
limiter = val(en, 'ENGINE_DATA', 'LIMITER', 0)
radius = val(ty, 'REAR', 'RADIUS', 0.32)
v_top = [limiter * 0.97 * (2 * np.pi / 60) * radius / (r * final) for r in ratios]   # speed at the limiter in each gear
print(f'{car_id}: {n_g} gears, upshift {t_up*1000:.0f} ms, limiter {limiter:.0f} rpm, shift points km/h: ' + ' '.join(f'{v*3.6:.0f}' for v in v_top[:-1]))

# lap on the app's line (as the model sees it)
app = R.run_app(track, car)
sim = F.Sim(track, car)
d, k, vp = sim.profile(app['n_refined'])
base = sim.lap(app['n_refined'])
# upshifts: speed profile crossing a shift point while speeding up
ups = 0
for i in range(len(vp)):
    a, b = vp[i], vp[(i + 1) % len(vp)]
    for v in v_top[:-1]:
        if a < v <= b: ups += 1
# lap with the drive cut during each shift: in gear g (speed span dv_g) the car accelerates a fraction dv/(dv + a*t_up) of the time
spans = [v_top[0]] + [v_top[g] - v_top[g - 1] for g in range(1, n_g)]
acc2 = car.acc.copy()
for i, v in enumerate(car.v):
    g = next((j for j, vt in enumerate(v_top) if v <= vt), n_g - 1)
    dv = max(spans[g], 1e-3)
    acc2[i] = car.acc[i] * dv / (dv + max(car.acc[i], 0) * t_up) if g < n_g - 1 else car.acc[i]
car2 = R.Car(car_id); car2.acc = acc2
t_shift = F.Sim(track, car2).lap(app['n_refined'])
print(f'upshifts per lap: {ups}   x {t_up*1000:.0f} ms = {ups*t_up:.1f} s with the drive cut')
print(f'lap with instant shifts (the model): {R.fmt(base)}   with the {t_up*1000:.0f} ms shifts: {R.fmt(t_shift)}   cost {t_shift-base:.2f} s ({100*(t_shift-base)/base:.1f}%)')
