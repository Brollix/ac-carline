"""Where does a zig-zag of the line come from? Lateral wobble of the drawn line (world positions) for the AI line,
the smooth stage and the tuned line, and how much the track edges jump from point to point there."""
import sys
import numpy as np
from lupa import LuaRuntime
import refline as R

def wobble(x, z):
    """Distance of each point from the straight segment joining its neighbours (m): a zig-zag shows as +,-,+."""
    xp, zp, xn, zn = np.roll(x, 1), np.roll(z, 1), np.roll(x, -1), np.roll(z, -1)
    dx, dz = xn - xp, zn - zp
    l = np.maximum(np.hypot(dx, dz), 1e-6)
    return ((x - xp) * dz - (z - zp) * dx) / l

def main():
    car = R.Car(sys.argv[1]); track = R.Track(sys.argv[2], car)
    lua = LuaRuntime(unpack_returned_tuples=True)
    lo = lua.eval(f"dofile('{(R.APP + '/lineopt.lua').replace(chr(92), '/')}')")
    inp = track.lua_input(lua, car)
    ns, _, _ = lo.run(inp, 'smooth', None, None)
    nr, _, _, _ = lo.run(inp, 'refine', ns, None)
    arr = lambda t: np.array([t[i] for i in range(1, track.N + 1)])
    lines = {'AI line': np.zeros(track.N), 'smooth': arr(ns), 'tuned': arr(nr)}
    cum = np.arange(track.N) * track.step
    for name, n in lines.items():
        w = wobble(track.px + track.sx * n, track.pz + track.sz * n)
        # zig-zag: wobble changing sign point to point, sized by the smaller of the two
        zz = np.minimum(np.abs(w), np.abs(np.roll(w, -1))) * (np.sign(w) != np.sign(np.roll(w, -1)))
        top = np.argsort(zz)[::-1][:4]
        print(f'{name:8s} worst zig-zags: ' + ', '.join(f'{cum[i]:.0f} m ({zz[i]*100:.1f} cm)' for i in sorted(top)))
    jl, jh = np.abs(np.diff(track.lo, append=track.lo[0])), np.abs(np.diff(track.hi, append=track.hi[0]))
    top = np.argsort(np.maximum(jl, jh))[::-1][:5]
    print('edges: largest jumps between neighbour points: ' + ', '.join(f'{cum[i]:.0f} m ({max(jl[i], jh[i]):.2f} m)' for i in sorted(top)))


if __name__ == '__main__':
    main()
