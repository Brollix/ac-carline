# tools/ref: offline benchmark of the racing line (Python, not shipped)

Question it answers: how close does `app/CarLine/lineopt.lua` get to the best line under the **same lap-time model**?

| File | What it does |
|---|---|
| `refline.py` | Car and track loaders, a port of `full()` (checked against Lua to 0.0001 s), the app's own line through `lupa`, and the reference optimum (CasADi + IPOPT, line and speeds together, sparse B-spline line) |
| `check_port.py <car> <track>` | Confirms the Python lap time equals the one `lineopt.lua` reports |
| `run_ref.py [cars] [tracks]` | The benchmark: writes `cache/results.csv` and `cache/line_*.npz` |
| `roughness.py` | Re-scores the lines with finer/coarser curvature windows, to catch a line that only wins by exploiting the 16 m curvature window |

Setup (once):

```
python -m venv tools/ref/.venv
tools/ref/.venv/Scripts/python.exe -m pip install lupa numpy scipy matplotlib casadi
test-modelo.bat check        # builds tools/bin/CarModelTester.exe
tools\bin\CarModelTester.exe app\CarLine "<cars dir>" export <carId> tools\ref\cache\car_<carId>.txt
```

Tracks come straight from `content/tracks/<track>[/<layout>]/ai/fast_lane.ai` (AI line + left/right distances to
the edges). Left/right order of the two distances is assumed, not verified; both optimizers get the same bounds.
Scope: same model as the app (no friction circle, no tyre temperature). It measures optimizer quality, not realism.
