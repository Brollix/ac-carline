"""Fast lap simulator and line optimizer (numba), replacing the IPOPT formulation of refline.py.

Why this and not IPOPT. IPOPT solved for the line AND a speed per point, with the car's tables smoothed by
splines. Every speed constraint was active at the start, the smoothed tables ripple where the real ones kink
(gear changes), and the answer changed with the solver settings. Here the lap simulator is the exact one the app
uses (same tables, same curvature window, same two sweeps), compiled: ~1 ms per lap. The line is a periodic
cubic B-spline (4 coefficients per point, so no zig-zag the curvature window cannot see) and the optimizer is
L-BFGS-B on the coefficients with a parallel finite-difference gradient. No speed variables, no constraints
except a box on the coefficients (a B-spline point is a convex mix of 4 coefficients, so a box on the
coefficients keeps every point inside the track edges).

Optional gg=True adds a friction circle to braking and acceleration: when the car is using part of its tyre
grip to turn, only the rest is left to brake or accelerate (a_long = a_long_max * sqrt(1 - (a_lat/a_lat_max)^2)).
The app's model has no such coupling. The acceleration table is net of drag and power-limited at high speed, so
the circle is applied to it as an approximation: it shows the size and direction of the effect, not an exact value.
"""
import time

import numpy as np
from numba import njit, prange
from scipy.optimize import minimize

VCAP = 420 / 3.6


@njit(cache=True)
def _look(t, v):
    nt = len(t)
    x = v if v > 0.0 else 0.0
    j = int(x)
    if j >= nt - 1:
        return t[nt - 1]
    return t[j] + (t[j + 1] - t[j]) * (x - j)


@njit(cache=True)
def _corner(lat, k, vcap, iters, add=0.0):
    if _look(lat, vcap) + add >= k * vcap * vcap:
        return vcap
    lo, hi = 0.0, vcap
    for _ in range(iters):
        mid = (lo + hi) * 0.5
        if _look(lat, mid) + add >= k * mid * mid:
            lo = mid
        else:
            hi = mid
    return lo


@njit(cache=True)
def _profile(px, pz, sx, sz, kv, sn, xs, n, lat, brk, acc, vcap, w, iters, gg):
    """Lap geometry and speed profile. Same maths as full() in lineopt.lua."""
    N = len(n)
    x = px + sx * n
    z = pz + sz * n
    d = np.empty(N)
    raw = np.empty(N)
    for i in range(N):
        j = (i + 1) % N
        d[i] = max(0.1, np.hypot(x[j] - x[i], z[j] - z[i]))
    bank = np.empty(N)
    for i in range(N):
        a = (i - w) % N
        c = (i + w) % N
        # banking: g * sin(angle) of the road tilted towards the inside of the turn (+ helps, - off-camber)
        side = ((x[a] + x[c]) * 0.5 - x[i]) * sx[i] + ((z[a] + z[c]) * 0.5 - z[i]) * sz[i]
        turn = 1.0 if side > 0 else (-1.0 if side < 0 else 0.0)
        bank[i] = -9.81 * turn * xs[i] / np.sqrt(1.0 + xs[i] * xs[i])
        abx, abz = x[i] - x[a], z[i] - z[a]
        acx, acz = x[c] - x[a], z[c] - z[a]
        bcx, bcz = x[c] - x[i], z[c] - z[i]
        cross = abs(abx * acz - abz * acx)
        den = np.hypot(abx, abz) * np.hypot(bcx, bcz) * np.hypot(acx, acz)
        raw[i] = 2 * cross / den if den > 1e-6 else 0.0
    k = np.empty(N)
    vp = np.empty(N)
    mu, mub = _look(lat, 0.0) / 9.81, _look(brk, 0.0) / 9.81
    for i in range(N):
        s = 0.0
        for o in range(-w, w + 1):
            s += raw[(i + o) % N]
        k[i] = s / (2 * w + 1)
        vp[i] = _corner(lat, k[i] - mu * kv[i], vcap, iters, bank[i])
    for _ in range(2):
        for i in range(N - 1, -1, -1):
            nv = vp[(i + 1) % N]
            b = _look(brk, nv) + mub * nv * nv * kv[i]
            if gg:
                r = min(1.0, k[i] * nv * nv / max(1e-9, _look(lat, nv) + mu * nv * nv * kv[i] + bank[i]))
                b *= np.sqrt(1.0 - r * r)
            b = max(0.1, b + 9.81 * sn[i])
            lim = np.sqrt(nv * nv + 2 * b * d[i])
            if lim < vp[i]:
                vp[i] = lim
        for i in range(N):
            pv = vp[i]
            a = _look(acc, pv)
            if gg:
                r = min(1.0, k[i] * pv * pv / max(1e-9, _look(lat, pv) + mu * pv * pv * kv[i] + bank[i]))
                a *= np.sqrt(1.0 - r * r)
            a -= 9.81 * sn[i]
            lim = np.sqrt(max(0.0, pv * pv + 2 * a * d[i]))
            nx = (i + 1) % N
            if lim < vp[nx]:
                vp[nx] = lim
    return d, k, vp


@njit(cache=True)
def lap_time(px, pz, sx, sz, kv, sn, xs, n, lat, brk, acc, vcap, w, iters, gg):
    d, k, vp = _profile(px, pz, sx, sz, kv, sn, xs, n, lat, brk, acc, vcap, w, iters, gg)
    t = 0.0
    for i in range(len(n)):
        t += d[i] / max(1.0, vp[i])
    return t


@njit(cache=True)
def _offsets(c, bidx, bw):
    N = bidx.shape[0]
    n = np.zeros(N)
    for i in range(N):
        for q in range(bidx.shape[1]):
            n[i] += bw[i, q] * c[bidx[i, q]]
    return n


@njit(cache=True)
def _obj(c, bidx, bw, px, pz, sx, sz, kv, sn, xs, lat, brk, acc, vcap, w, iters, gg):
    return lap_time(px, pz, sx, sz, kv, sn, xs, _offsets(c, bidx, bw), lat, brk, acc, vcap, w, iters, gg)


@njit(parallel=True, cache=True)
def _obj_grad(c, h, bidx, bw, px, pz, sx, sz, kv, sn, xs, lat, brk, acc, vcap, w, iters, gg):
    C = len(c)
    g = np.empty(C)
    for j in prange(C):
        cp = c.copy()
        cm = c.copy()
        cp[j] += h
        cm[j] -= h
        fp = _obj(cp, bidx, bw, px, pz, sx, sz, kv, sn, xs, lat, brk, acc, vcap, w, iters, gg)
        fm = _obj(cm, bidx, bw, px, pz, sx, sz, kv, sn, xs, lat, brk, acc, vcap, w, iters, gg)
        g[j] = (fp - fm) / (2 * h)
    f = _obj(c, bidx, bw, px, pz, sx, sz, kv, sn, xs, lat, brk, acc, vcap, w, iters, gg)
    return f, g


class Sim:
    """A track + car bound to the compiled simulator."""

    def __init__(self, track, car, gg=False, iters=22, vertical=True, banking=True):
        self.track, self.car, self.gg, self.iters = track, car, gg, iters
        z = np.zeros(track.N)
        self.args = (track.px, track.pz, track.sx, track.sz, track.kv if vertical else z, track.sn if vertical else z,
                     track.xs if banking else z)
        self.tabs = (np.ascontiguousarray(car.lat), np.ascontiguousarray(car.brk), np.ascontiguousarray(car.acc))
        self.w = max(2, int(np.floor(8 / track.step + 0.5)))

    def lap(self, n):
        return lap_time(*self.args, np.ascontiguousarray(n, dtype=np.float64), *self.tabs, VCAP, self.w,
                        self.iters, self.gg)

    def profile(self, n):
        return _profile(*self.args, np.ascontiguousarray(n, dtype=np.float64), *self.tabs, VCAP, self.w,
                        self.iters, self.gg)


def basis(N, spacing):
    """Periodic uniform cubic B-spline: point i = sum_q bw[i,q] * c[bidx[i,q]] (4 coefficients per point)."""
    C = max(8, int(round(N / spacing)))
    u = np.arange(N) * (C / N)
    i = np.floor(u).astype(int)
    f = u - i
    bw = np.stack([(1 - f) ** 3 / 6, (3 * f**3 - 6 * f**2 + 4) / 6,
                   (-3 * f**3 + 3 * f**2 + 3 * f + 1) / 6, f**3 / 6], axis=1)
    bidx = np.stack([(i - 1 + q) % C for q in range(4)], axis=1).astype(np.int64)
    return C, bidx, bw


def dense(C, bidx, bw):
    B = np.zeros((bidx.shape[0], C))
    for q in range(4):
        B[np.arange(bidx.shape[0]), bidx[:, q]] += bw[:, q]
    return B


def knot_bounds(track, C, bidx, bw):
    """Box on the coefficients that keeps every point inside [lo, hi] (convex mix of 4 coefficients)."""
    lo = np.full(C, -np.inf)
    hi = np.full(C, np.inf)
    for q in range(4):
        np.maximum.at(lo, bidx[:, q], np.where(bw[:, q] > 1e-12, track.lo, -np.inf))
        np.minimum.at(hi, bidx[:, q], np.where(bw[:, q] > 1e-12, track.hi, np.inf))
    bad = lo > hi
    mid = 0.5 * (lo + hi)
    lo[bad] = hi[bad] = np.where(np.isfinite(mid[bad]), mid[bad], 0.0)
    return lo, hi


def optimize(sim, n_start, spacings=(16, 8, 4), maxiter=200, h=0.01, log=None):
    """Coarse-to-fine L-BFGS-B on the B-spline coefficients. Never returns a line worse than n_start."""
    track = sim.track
    N = track.N
    best_n = np.clip(np.asarray(n_start, dtype=float), track.lo, track.hi)
    best_t = sim.lap(best_n)
    t0 = time.time()
    n_cur = best_n.copy()
    evals = 0
    for sp in spacings:
        C, bidx, bw = basis(N, sp)
        lo, hi = knot_bounds(track, C, bidx, bw)
        B = dense(C, bidx, bw)
        c0 = np.clip(np.linalg.lstsq(B, n_cur, rcond=None)[0], lo, hi)
        extra = (bidx, bw, *sim.args, *sim.tabs, VCAP, sim.w, sim.iters, sim.gg)

        def fg(c):
            f, g = _obj_grad(c, h, *extra)
            return f, g

        res = minimize(fg, c0, jac=True, method='L-BFGS-B', bounds=list(zip(lo, hi)),
                       options=dict(maxiter=maxiter, maxfun=maxiter * 3, ftol=1e-10, gtol=1e-7))
        evals += res.nfev
        n_new = np.clip(B @ res.x, track.lo, track.hi)
        t_new = sim.lap(n_new)
        if log:
            log(f'    knots every {sp * track.step:4.0f} m: {t_new:8.3f} s  ({res.nit} it, {res.nfev} grads, {time.time() - t0:.0f}s)')
        if t_new < best_t:
            best_t, best_n = t_new, n_new
        n_cur = n_new if t_new < best_t + 0.5 else best_n
    return dict(n=best_n, lap=best_t, seconds=time.time() - t0, grads=evals)
