"""Reference optimizer for CarLine's racing line (offline benchmark, not shipped with the app).

It answers one question: how close does app\\CarLine\\lineopt.lua (a heuristic: nudge one control point at a
time, keep it if the lap gets faster) get to the best line under the SAME lap-time model?

Everything the app sees is reproduced exactly:
  * car      -> lateral / braking / acceleration limits per m/s, dumped by `CarModelTester.exe ... export`
                (same carmodel.lua the game runs)
  * track    -> the track's own fast_lane.ai (AI line + left/right distances to the edges), resampled to a
                uniform step, like the input lineopt.lua receives
  * lap time -> `lap_time()` below is a line-by-line port of full() in lineopt.lua (checked against it)
  * app line -> lineopt.lua itself, run through LuaJIT-compatible Lua (lupa)
The reference is a nonlinear program (CasADi + IPOPT) over the line AND the speed profile at once, which
is the exact minimum of the app's own objective (sum of ds / v).
"""
import os
import struct
import time

import numpy as np
from scipy.interpolate import CubicSpline

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.normpath(os.path.join(HERE, '..', '..', 'app', 'CarLine'))
CACHE = os.path.join(HERE, 'cache')
TRACKS = r'C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\content\tracks'
VCAP = 420 / 3.6


# --------------------------------------------------------------------------------------------- car

class Car:
    def __init__(self, car_id):
        path = os.path.join(CACHE, f'car_{car_id}.txt')
        with open(path) as f:
            head = f.readline().split()
            rows = np.loadtxt(f)
        self.id = car_id
        self.mass, self.half_width, self.v_top = float(head[3]), float(head[7]), float(head[9])
        self.compound = head[5]
        self.v = rows[:, 0]
        self.lat, self.brk, self.acc = rows[:, 1], rows[:, 2], rows[:, 3]

    def look(self, table, v):
        """Same as look() in lineopt.lua: linear table, 1 m/s per entry, clamped at both ends."""
        return np.interp(v, self.v, table)


# ------------------------------------------------------------------------------------------- track

class Track:
    """The input table lineopt.lua gets: N points, `step` metres apart, sideways axis and allowed offsets."""

    def __init__(self, name, car, step=2.0, margin=0.2):
        path = os.path.join(TRACKS, name, 'ai', 'fast_lane.ai')
        b = open(path, 'rb').read()
        _, n, _, _ = struct.unpack('<4i', b[:16])
        pts = np.frombuffer(b, dtype='<f4', count=n * 5, offset=16).reshape(n, 5).astype(float)
        off = 16 + n * 20
        cnt = struct.unpack('<i', b[off:off + 4])[0]
        ext = np.frombuffer(b, dtype='<f4', count=cnt * 18, offset=off + 4).reshape(cnt, 18).astype(float)
        self.name = name
        x, z, d = pts[:, 0], pts[:, 2], pts[:, 3]
        left, right = ext[:, 5], ext[:, 6]
        total = d[-1] + np.hypot(x[0] - x[-1], z[0] - z[-1])
        self.length = total
        self.N = int(round(total / step))
        self.step = total / self.N
        s = np.arange(self.N) * self.step
        dd = np.append(d, total)
        close = lambda a: np.append(a, a[0])
        self.px = np.interp(s, dd, close(x))
        self.pz = np.interp(s, dd, close(z))
        self.py = np.interp(s, dd, close(pts[:, 1]))
        # vertical curvature (+ in a compression) and slope (sine, + uphill): same maths as PAL.verticalShape
        w = max(2, int(np.floor(8 / self.step + 0.5)))
        L = w * self.step
        ya, yc = np.roll(self.py, w), np.roll(self.py, -w)
        raw = (yc - 2 * self.py + ya) / (L * L)
        self.kv = sum(np.roll(raw, -o) for o in range(-w, w + 1)) / (2 * w + 1)
        t = (yc - ya) / (2 * L)
        self.sn = t / np.sqrt(1 + t * t)
        lft = np.interp(s, dd, close(left))
        rgt = np.interp(s, dd, close(right))
        nxt = lambda a: np.roll(a, -1)
        dx, dz = nxt(self.px) - self.px, nxt(self.pz) - self.pz
        ln = np.hypot(dx, dz)
        self.sx, self.sz = dz / ln, -dx / ln              # sideways (the AI file's left side)
        # cross slope (banking): rise of the road per metre towards the + side, from the AI file's road normal
        # (columns 9-11), smoothed over the curvature window. + side = sx (the AI file's left).
        nrm = np.c_[np.interp(s, dd, close(ext[:, 9])), np.interp(s, dd, close(ext[:, 10])), np.interp(s, dd, close(ext[:, 11]))]
        xs_raw = -(nrm[:, 0] * self.sx + nrm[:, 2] * self.sz) / np.maximum(nrm[:, 1], 0.5)
        self.xs = sum(np.roll(xs_raw, -o) for o in range(-w, w + 1)) / (2 * w + 1)
        half = car.half_width + margin
        # sx points to what the AI file calls left (checked against replays: the car stays inside the road this way, and
        # the app's own vote at the apexes says the same)
        self.lo = -np.maximum(rgt - half, 0)
        self.hi = np.maximum(lft - half, 0)

    def lua_input(self, lua, car):
        t = lambda a: lua.table_from([float(v) for v in a])
        return lua.table_from({'N': self.N, 'step': self.step, 'px': t(self.px), 'pz': t(self.pz),
                               'sx': t(self.sx), 'sz': t(self.sz), 'lo': t(self.lo), 'hi': t(self.hi),
                               'lat': t(car.lat), 'brk': t(car.brk), 'acc': t(car.acc),
                               'kv': t(self.kv), 'sn': t(self.sn), 'xs': t(self.xs),
                               'tableStep': 1, 'vcap': VCAP})


# ------------------------------------------------------------------------ lap time (port of full())

def _roll(a, k):
    """a[i + k] with wrap-around."""
    return np.roll(a, -k)


def geometry(track, n, w=None):
    x = track.px + track.sx * n
    z = track.pz + track.sz * n
    d = np.maximum(0.1, np.hypot(_roll(x, 1) - x, _roll(z, 1) - z))
    w = w or max(2, int(np.floor(8 / track.step + 0.5)))
    a_x, a_z, c_x, c_z = _roll(x, -w), _roll(z, -w), _roll(x, w), _roll(z, w)
    abx, abz, acx, acz = x - a_x, z - a_z, c_x - a_x, c_z - a_z
    bcx, bcz = c_x - x, c_z - z
    cross = np.abs(abx * acz - abz * acx)
    den = np.hypot(abx, abz) * np.hypot(bcx, bcz) * np.hypot(acx, acz)
    raw = np.where(den > 1e-6, 2 * cross / np.where(den > 1e-6, den, 1), 0.0)
    k = sum(_roll(raw, o) for o in range(-w, w + 1)) / (2 * w + 1)
    return d, k


def corner_speed(car, k):
    """Same bisection as cornerSpeed() in lineopt.lua, for all points at once."""
    k = np.asarray(k)
    ok_cap = car.look(car.lat, VCAP) >= k * VCAP * VCAP
    lo, hi = np.zeros_like(k), np.full_like(k, VCAP)
    for _ in range(22):
        mid = (lo + hi) * 0.5
        good = car.look(car.lat, mid) >= k * mid * mid
        lo, hi = np.where(good, mid, lo), np.where(good, hi, mid)
    return np.where(ok_cap, VCAP, lo)


try:
    from numba import njit
except ImportError:                                  # slower, same results
    def njit(*a, **kw):
        return (lambda f: f) if not a or not callable(a[0]) else a[0]


@njit(cache=True)
def _sweeps(vp, d, brk, acc):
    """Braking sweep backwards then acceleration sweep forwards, twice (closed lap). Tables: 1 m/s per entry."""
    n = len(vp)
    nt = len(brk)
    for _ in range(2):
        for i in range(n - 1, -1, -1):
            nv = vp[(i + 1) % n]
            x = min(max(nv, 0.0), nt - 1.0)
            j = min(int(x), nt - 2)
            b = brk[j] + (brk[j + 1] - brk[j]) * (x - j)
            lim = (nv * nv + 2 * b * d[i]) ** 0.5
            if lim < vp[i]:
                vp[i] = lim
        for i in range(n):
            pv = vp[i]
            x = min(max(pv, 0.0), nt - 1.0)
            j = min(int(x), nt - 2)
            a = acc[j] + (acc[j + 1] - acc[j]) * (x - j)
            lim = (pv * pv + 2 * a * d[i]) ** 0.5
            nx = (i + 1) % n
            if lim < vp[nx]:
                vp[nx] = lim
    return vp


def profile(car, d, k):
    """Speed profile of the closed lap: corner speeds, then braking and acceleration sweeps (twice)."""
    return _sweeps(corner_speed(car, k).astype(np.float64), np.ascontiguousarray(d, dtype=np.float64),
                   car.brk, car.acc)


def lap_time(track, car, n, w=None):
    d, k = geometry(track, np.asarray(n, dtype=float), w)
    v = profile(car, d, k)
    return float(np.sum(d / np.maximum(1, v))), v


def fmt(t):
    return f'{int(t // 60)}:{t % 60:06.3f}'


# ------------------------------------------------------------------------------- the app's own line

def run_app(track, car, **opts):
    """Runs lineopt.lua (smooth, then refine). Returns offsets, lap times reported by Lua and seconds spent."""
    from lupa import LuaRuntime
    lua = LuaRuntime(unpack_returned_tuples=True)
    lineopt = lua.eval(f"dofile('{APP.replace(os.sep, '/')}/lineopt.lua')")
    inp = track.lua_input(lua, car)
    t0 = time.time()
    n_s, lap_ai, lap_s = lineopt.run(inp, 'smooth', None, None)
    t_s = time.time() - t0
    t0 = time.time()
    n_r, _, lap_r, ncp = lineopt.run(inp, 'refine', n_s, None)
    t_r = time.time() - t0
    arr = lambda t: np.array([t[i] for i in range(1, track.N + 1)])
    return dict(n_smooth=arr(n_s), n_refined=arr(n_r), lua_ai=lap_ai, lua_smooth=lap_s, lua_refined=lap_r,
                t_smooth=t_s, t_refined=t_r, control_points=ncp)


# ------------------------------------------------------------------------------ the reference (NLP)

def spline_basis(N, spacing):
    """N x C matrix: offsets = B @ c, c = values at C knots (every `spacing` points), periodic cubic spline."""
    # Uniform periodic cubic B-spline: every point depends on 4 coefficients only, so the matrix is sparse
    # (an interpolating spline has global support: dense matrix, dense derivatives, IPOPT never starts).
    C = max(8, int(round(N / spacing)))
    u = np.arange(N) * (C / N)
    i = np.floor(u).astype(int)
    f = u - i
    w = np.stack([(1 - f) ** 3 / 6,
                  (3 * f**3 - 6 * f**2 + 4) / 6,
                  (-3 * f**3 + 3 * f**2 + 3 * f + 1) / 6,
                  f**3 / 6], axis=1)
    B = np.zeros((N, C))
    for k in range(4):
        B[np.arange(N), (i - 1 + k) % C] += w[:, k]
    return B


def run_reference(track, car, n_start, spacing=4, max_iter=100, rounds=6, verbose=False, tol=1e-6,
                  round_secs=120, log=None, v_scale=0.97, ipopt_extra=None):
    """Minimum-time line and speed profile under the app's model, started from `n_start`.

    Unknowns: C spline knots of the lateral offset and the speed v_i at every point.
    min  sum D_i / v_i
    s.t. lo <= offset <= hi
         lat(v_i) >= K_i v_i^2                       (cornering, K from the same windowed curvature)
         v_{i+1}^2 <= v_i^2 + 2 acc(v_i) D_i         (acceleration)
         v_i^2     <= v_{i+1}^2 + 2 brk(v_{i+1}) D_i (braking)
    """
    import casadi as ca
    N = track.N
    B = spline_basis(N, spacing)
    C = B.shape[1]
    Bd = ca.DM(__import__('scipy.sparse', fromlist=['csc_matrix']).csc_matrix(B))   # sparse: 4 entries per row
    w = max(2, int(np.floor(8 / track.step + 0.5)))

    def roll(x, k):                                  # x[i + k] with wrap-around
        k %= N
        return ca.vertcat(x[k:], x[:k]) if k else x

    c = ca.MX.sym('c', C)
    v = ca.MX.sym('v', N)
    n = ca.mtimes(Bd, c)
    px, pz, sx, sz = (ca.DM(a) for a in (track.px, track.pz, track.sx, track.sz))
    x = px + sx * n
    z = pz + sz * n
    dx, dz = roll(x, 1) - x, roll(z, 1) - z
    D = ca.sqrt(dx * dx + dz * dz + 1e-6)
    abx, abz = x - roll(x, -w), z - roll(z, -w)
    acx, acz = roll(x, w) - roll(x, -w), roll(z, w) - roll(z, -w)
    bcx, bcz = roll(x, w) - x, roll(z, w) - z
    cross = abx * acz - abz * acx
    den = ca.sqrt((abx**2 + abz**2) * (bcx**2 + bcz**2) * (acx**2 + acz**2) + 1e-9)
    raw = 2 * ca.sqrt(cross**2 + 1e-8) / den
    K = roll(raw, -w)
    for o in range(-w + 1, w + 1):
        K = K + roll(raw, o)
    K = K / (2 * w + 1)

    def table(vals):
        return ca.interpolant('t', 'bspline', [car.v.tolist()], vals.tolist())

    lat, acc, brk = table(car.lat), table(car.acc), table(car.brk)
    v2 = v * v
    vn = roll(v, 1)
    g_corner = lat(v.T).T - K * v2
    g_acc = vn * vn - v2 - 2 * acc(v.T).T * D
    g_brk = v2 - vn * vn - 2 * brk(vn.T).T * D
    g_off = n
    g = ca.vertcat(g_corner, g_acc, g_brk, g_off)
    lbg = np.concatenate([np.zeros(N), np.full(N, -np.inf), np.full(N, -np.inf), track.lo])
    ubg = np.concatenate([np.full(N, np.inf), np.zeros(N), np.zeros(N), track.hi])
    f = ca.sum1(D / v)

    nlp = {'x': ca.vertcat(c, v), 'f': f, 'g': g}
    opts = {'ipopt.max_iter': max_iter, 'ipopt.tol': tol, 'ipopt.print_level': 5 if verbose else 0,
            'print_time': 1 if verbose else 0, 'ipopt.print_timing_statistics': 'yes' if verbose else 'no', 'ipopt.sb': 'yes', 'ipopt.max_cpu_time': float(round_secs), 'ipopt.acceptable_tol': 1e-4, 'ipopt.acceptable_iter': 10,
            'ipopt.mu_strategy': 'adaptive', 'ipopt.bound_relax_factor': 1e-8,
            # The start is the app's own line and profile: every speed constraint is active there. With a tiny barrier
            # IPOPT crawls (steps of 1e-4, minutes per case); starting 3% under the profile with a moderate barrier
            # and pushes of 1e-2 makes it move at once (Imola: 14 s instead of 167 s without any gain).
            'ipopt.mu_init': 1e-2, 'ipopt.bound_push': 1e-2, 'ipopt.bound_frac': 1e-2,
            'ipopt.slack_bound_push': 1e-2, 'ipopt.slack_bound_frac': 1e-2}
    # Two IPOPT set-ups, tried in order in every round until one improves the lap. Which one works depends on the
    # case (Laguna Seca: only the small-barrier one; Imola: the moderate one finds 4.6 s in 13 s while the small
    # one crawls), so a single fixed choice is fragile.
    setups = [dict(v_scale=v_scale, extra=dict(ipopt_extra or {})),
              dict(v_scale=0.98, extra={'ipopt.mu_init': 1e-4, 'ipopt.bound_push': 1e-6, 'ipopt.bound_frac': 1e-6,
                                        'ipopt.slack_bound_push': 1e-6, 'ipopt.slack_bound_frac': 1e-6})]
    solvers = {}

    def get_solver(k):
        if k not in solvers:
            o = dict(opts)
            o.update(setups[k]['extra'])
            solvers[k] = ca.nlpsol('ref', 'ipopt', nlp, o)
        return solvers[k]

    # Rounds: IPOPT works on (line, speeds) together and moves slowly near the optimum, so after each round the
    # speeds are reset to the exact profile of the line found (what the app would compute) and it starts again.
    lbx = np.concatenate([np.full(C, -np.inf), np.full(N, 1.0)])
    ubx = np.concatenate([np.full(C, np.inf), np.full(N, VCAP)])
    c_cur = np.linalg.lstsq(B, n_start, rcond=None)[0]
    n_best = np.clip(B @ c_cur, track.lo, track.hi)
    lap_best, _ = lap_time(track, car, n_best)
    history = [lap_best]
    t0 = time.time()
    status, iters = '', 0
    for _ in range(rounds):
        _, v0 = lap_time(track, car, n_best)
        improved = False
        for k, st in enumerate(setups):
            solver = get_solver(k)
            x0 = np.concatenate([c_cur, np.clip(v0 * st['v_scale'], 1.0, VCAP)])
            sol = solver(x0=x0, lbx=lbx, ubx=ubx, lbg=lbg, ubg=ubg)
            xs = np.array(sol['x']).ravel()
            n_new = np.clip(B @ xs[:C], track.lo, track.hi)
            lap_new, _ = lap_time(track, car, n_new)
            status, iters = solver.stats()['return_status'], iters + solver.stats()['iter_count']
            history.append(lap_new)
            if log:
                log(f'    round {len(history) - 1} (setup {k}): {fmt(lap_new)}  {status}  {solver.stats()["iter_count"]} it  {time.time() - t0:.0f}s')
            if lap_new < lap_best - 0.002:
                gained = lap_best - lap_new
                lap_best, n_best, c_cur = lap_new, n_new, xs[:C]
                improved = gained >= 0.01
                break
        if not improved:
            break
    return dict(n=n_best, lap=lap_best, seconds=time.time() - t0, status=status, iters=iters, history=history)
