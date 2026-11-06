import numpy as np
import refline as R
car = R.Car('bmw_z4_gt3'); track = R.Track('ks_laguna_seca', car)
app = R.run_app(track, car)
ref = R.run_reference(track, car, app['n_refined'])
np.savez('cache/diag_laguna_z4.npz', app=app['n_refined'], smooth=app['n_smooth'], ref=ref['n'])
print('history', [round(h, 3) for h in ref['history']])
for name, n in (('AI', 0 * ref['n']), ('smooth', app['n_smooth']), ('app', app['n_refined']), ('ref', ref['n'])):
    row = [R.lap_time(track, car, n, w)[0] for w in (None, 1, 2, 3, 6)]
    d, _ = R.geometry(track, n)
    d2 = np.abs(np.diff(n, 2))
    print(f'{name:7s} lap(w=4,1,2,3,6) ' + ' '.join(f'{x:7.3f}' for x in row) +
          f' | length {d.sum():7.1f} m | max|d2n| {d2.max():.2f} m | mean|d2n| {d2.mean():.3f} | min/max n {n.min():.1f}/{n.max():.1f}')
