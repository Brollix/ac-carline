# CarLine: racing line computed from the car's data

A CSP Lua app for Assetto Corsa: a racing line computed from the data of the car you drive.

## Structure

- `app\CarLine\` → the app exactly as it goes into the game.
  - `CarLine.lua`: the app.
  - `carmodel.lua`: the car model. Reads `tyres.ini`, `aero.ini`, `brakes.ini`, `electronics.ini`, `car.ini`, `suspensions.ini`, `drivetrain.ini`, `engine.ini` and `power.lut` (from `data.acd` or from the `data` folder) and builds tables by speed: maximum lateral grip, braking and acceleration.
- `install.bat` → copies the app to `assettocorsa\apps\lua\CarLine`. It does not delete what was learned.
- `test-modelo.bat` → tests without opening the game (needs the DLLs of the compiled Content Manager in `%USERPROFILE%\ac-contentmanager`):
  - `test-modelo.bat` → model table for all the race cars (cornering g at 80–250 km/h, braking, top speed, speed in corners of radius 30/100/300 m).
  - `test-modelo.bat f1_2025_a525 ks_mazda_miata` → those cars.
  - `test-modelo.bat raw <car> <file>` → shows a data file of the car (decrypts `data.acd`).
  - `test-modelo.bat check` → syntax check of the `.lua` files.
  - `test-modelo.bat smoke <car>` → runs the whole app with a simulated CSP on a fake track (straights, a hairpin, a fast corner), 3 laps, a tyre change halfway. It finds errors before trying in the game. Variables: `CARLINE_CARS=2` (another car on track: speed must not learn), `CARLINE_PROBE=1` (turns the probe on), `CARLINE_WET=<water>` (water from the start), `CARLINE_WET_LATER=<water>` (changes the water at frame 900) and `CARLINE_MARKS=<n>` (brake markers at a time; 1 by default: the test fails if it draws more than the setting says).
- `tools\` → `CarModelTester.cs` (reads the data with Content Manager's AcTools and runs Lua with MoonSharp), `harness.lua` (imitates CSP's `ac.INIConfig` and `ac.DataLUT11`), `smoke.lua`.

## How it computes

- **Tyre grip:** `DY_REF`/`DX_REF` of the fitted compound, with AC's load drop: `mu = DY_REF * (Fz/FZ0)^(LS_EXPY-1)`. Old tyres without `DY_REF`: `DY0 + DY1*Fz/1000`.
- **Cornering:** sum of `mu*Fz` over the 4 wheels with lateral load transfer (CG height, track width), plus downforce split between the axles according to the position of each wing. Multiplied by `LAT_EFF` (0.92) for slip, camber, etc.
- **CG height:** `radius - BASEY` on each axle (checked: Miata 0.45 m, F1 0.29 m).
- **Wings:** `CL(angle) * CL_GAIN * CHORD * SPAN`. The angle comes from the setup (`ac.getSetupSpinnerValue('WING_n')`) or from `ANGLE`. The ride-height multipliers (`LUT_GH_CL`) are taken as 1 unless the table never reaches 1. Positive CL = downforce.
- **Brakes:** `MAX_TORQUE` is per wheel (with the total, a GT3 would not reach 0.9 g). Without ABS the axle that locks first limits, according to the bias; with ABS each axle gives what it can. Adds aerodynamic drag.
- **Acceleration:** best gear at each speed with `power.lut * (1 + turbo)` (`WASTEGATE` if it is lower than `MAX_BOOST`; turbos add up), traction of the driven axle and drag. The app learns the real acceleration anyway.
- **Suggested gear (`model.gearFor(v, prev)`):** the highest gear whose tractive force at that speed is at least `M.GEAR_PULL` (75%) of the best one, with the real revs (without the launch clutch of `accel`), capped by what the tyres can transmit (`accel(v)` turned into force), and under 97% of the limiter. With `prev` it stays in the gear it was already showing as long as it gives at least `M.GEAR_KEEP` (65%): this keeps a corner on the edge between two gears from flipping between them. It used to ask for 85% of the maximum power and dropped one gear too many (feedback from Pedrocita: "it says 2nd and I take it in 3rd flat out"). It has only been tested against the Miata and F1 tables of `smoke`; it still has to be driven.
- **Live** (recomputed when they change): compound, fuel (in steps of 5 l), brake bias, ABS, track grip, wing angles.
- **Calibration:** keeps the highest g held for 0.35 s for every 10 km/h, with no wheels outside. If the car does more than the model, the model goes up (to x1.30; if a measurement goes above that, it is dropped as a knock). It only goes up, per car, in `calib_<car>.txt`. If the model overshoots, the per-corner learning corrects it (when you go off, that corner goes down).
- **Separate margins:** corner speed (0.95) and braking (0.95).
- **Colours:** red from the brake point (your speed is above the line's). Before it, a warning stretch from yellow to orange that measures a percentage (`warnShare`, 50% by default) of the braking zone ahead: from your speed to that corner's, with the model's braking. Hard braking = long warning; lifting = short warning. The 3 colours (go, warning, brake) are chosen in Settings; orange is the mix of warning and brake.
- **Chevrons:** style 4, drawn with quads (a V), every `gap` metres at fixed points of the track. The colours use `useWhiteRefPoint` of `render.quad` so they look emissive with HDR, by day and by night.
- **Optimal line per car:** the AI line (`fast_lane.ai`) is the same for every car, so it is only used as a starting point (`PA`). The edges come from `ac.getTrackAISplineSides` (left/right); which one is our "+side" is decided by voting in the corners: at the apex the AI line hugs the inside. Margin = half the car's width (`halfWidth` of the model: track width/2 + tyre width/2) + `edge`.
  Code in `lineopt.lua` (pure Lua, no CSP calls, so it runs in the game, in a worker or in the tests). Two stages, to make it plug and play:
  1. **When the track loads (milliseconds):** least-curvature line. Each point moves to where its curvature equals its neighbours' (biharmonic smoothing: `(4(p₋₁+p₊₁) − p₋₂ − p₊₂)/6`), without leaving the edges. Coarse to fine: first one point in 16 (32 m), then every 8, 4, 2 and all of them, filling the new ones by interpolation (`M.LEVELS`, `M.LEVEL_ITERS`). **Careful:** going to the plain midpoint of the neighbours minimises the length, not the curvature, and the line ends up hugging the inside on the whole track (it happened in the first version).
  2. **In the background (seconds):** fastest line for the car. Control points with the minimum-separation formula: a chord of length L on a curve of radius R strays L²/(8R), so to stay within `TOL` (5 cm) it is enough to use `L = √(8·TOL/curvature)`, between 6 and 80 m. Many in corners, few on straights. It pushes one control point at a time to one side (the line between points follows a cosine blend), recomputes the speeds only over the affected stretch (400 m before, 900 m after; the ends keep their speed) and keeps the change if the lap time goes down. Steps of 0.8/0.4/0.2/0.1 m, 2 laps per step, and a full control lap after each pass.
  It runs in a CSP worker (`lineworker.lua`, another core; progress through `ac.broadcastSharedEvent`); if there are no workers, in the main thread 4 ms per frame. It is saved in `line_<car>__<track>.txt` with the stage (`smooth`/`refined`); if the tuning was cut short, it continues next time. The line replaces `P` and everything else (corners, learning, your own line) is built on top of it; the learning on the optimal line goes in separate files (`_opt`).
  **Measured with `test-modelo.bat bench f1_2025_a525`** (fake 2.3 km track, in MoonSharp, which is far slower than the game's LuaJIT): AI line (centre) 40.59 s; smooth 34.99 s in 0.8 s of MoonSharp; tuned 34.20 s in 70 s of MoonSharp. The smooth stage gives almost 90% of the improvement. The real times in the game still have to be measured (the window shows how many ms the smooth line took).
- `VCAP` = 420 km/h, so straights never turn red with fast cars.

## Trying it in the game

1. `install.bat` (with the game closed).
2. On track: apps bar → CarLine (and CarLine HUD if wanted). The app turns off the game's ideal line by itself (the `IDEAL_LINE` command, the one in `cfg\controls.ini`, key I by default); if it stays on, press the key.
3. Settings tab → "Car data": shows what it read from the car. If it says "Car data not available", note the message.

## Pending / ideas

- Tyre temperature and wear (`PERFORMANCE_CURVE`, `WEAR_CURVE`): not used now, calibration and learning compensate.
- Ride-height multiplier of the wings (`LUT_GH_CL`) with the car's real ride height (`car.rideHeight`).
- Confirm in the game that `getSetupSpinnerValue('WING_n')` gives the angle and not the number of clicks (visible in Settings → "Wings").

## Errors and log

- `logs.bat` shows `carline.log` (in the app's folder in the game) and the CarLine lines of CSP's log (`Documents\Assetto Corsa\logs\custom_shaders_patch.log`).
- `carline.log`: each distinct error only once, with the stack, plus useful data (car model, track edges, how long the line took). It keeps the last 300 lines between sessions. The window shows the last error.
- The errors that stop the app from loading (syntax, LuaJIT limits) only appear in CSP's log: they happen before the app can write its own.
- **LuaJIT limits** that MoonSharp does not check and `test-modelo.bat check` does: at most 200 live local variables at a time per function and 60 upvalues. On 2026-11-02 the app did not load because it went over (216 locals in the main file). That is why the car, line and window sections are in `do ... end` blocks and the colours in the `C` table.

## Night, rain and live grip (v0.4.0)

- **Night:** `ac.getSunPitchAngle()` and the clock are no use with Pure (the clock says night and the sun stays at 40 degrees). Instead it measures the sky colour the game draws (`ac.getSim().skyColor`, luminance) relative to the brightest sky seen (0.2186 at noon on the Nordschleife). With rain clouds the sky also gets darker, so the night brightness can kick in by day. The night brightness counts x5 (at night the exposure goes up and the same number looked about 5 times weaker), and the day/night mix is geometric so that at twilight it does not drop below either of the two.
- **Pure forces the time:** the plan that the PurePlanner app loads (`LAST_USED`) overrides CM's time and the summer date. It is not CarLine's doing.
- **Wet grip:** the game's `roadGrip` does not change with rain (0.938 was seen with water 0.00 and 0.60). `rainWater` is used instead: cut = `wetLoss * water`, x0.25 with a rain tyre (name with wet/rain/inter). In corners a further 25% of the cut is added. Aquaplaning: speed `9*sqrt(psi)` knots (PRESSURE_IDEAL of `tyres.ini`), x1.25 with a rain tyre, x `(1 + 4*(1-water)^2)`; the loss grows from 0.6x to 1.3x that speed, and 1.3x is the straight-line cap (`model.vWetCap`). Everything is zero with water 0: in the dry the model is identical.
- **Straight-cap stretches (`KCP`):** they are painted with the colours but drawn flat, and the HUD says SLOW DOWN; only the real braking zone is raised.
- **Live grip (`PAL.trackSlip`):** `ndSlip` of the 4 wheels > 1.5 (or an angle between the car and its velocity > 25 degrees) for 0.15 s lowers the multiplier by 5% (once per slide, floor 0.6); if the car holds more lateral g than `latAcc(v)` without sliding, it goes up at up to 10%/s (cap 1.3). Only with water on the asphalt. Every change goes into `carline.log`.
- **Compounds of the Aston Martin GT3 evo:** the mod defines the rain tyre with the same mu as the slick (1.75), so the difference in the wet comes only from the water cut.
- **`carline.log`** saves the conditions every 5 s (grip, wetness, water, sky, brightness, time) when something changes; it is useful to tune the thresholds while driving.

## Traffic, acceleration and probe (v0.7.0)

- **Learning with traffic (`S.soloOnly`, on by default):** `PAL.othersOnTrack()` counts the other cars that are not in the pits (AI included; `sim.carsCount`, half a second of cache). If there is any during a pass (`pass.traffic`, also if one shows up mid-corner), the pass does not change the speed: not the provisional apex learning, not `c.mult`/`c.bmult` at the end, not the penalty for going off or spinning. `judgeLine` (own line, lateral limits) keeps running and clean passes are still counted. With AI traffic almost always on, the speed almost does not learn: that is on purpose, and it is switched off in Drive.
- **Learned acceleration (`ACCL`):** it used to only go up; now it follows the car both ways and does not go over 1.15 × `model.accel(v)`. The per-car calibration (`calib_*.txt`) is still up-only, as described above.
- **Game's ideal line:** the command is `IDEAL_LINE` (section of `cfg\controls.ini`; the default key is I, no modifier). It is sent up to 3 times every 2 s while it stays on, and the log says what it returned.
- **Water band at the edges:** still static (`wetEdge`, 1 m with the road fully wet). The track files carry no water data (`rainWater` is a single global number); CSP gives `require('shared/sim/surfaces').raycastDetailed(pos, dir, length)` with the surface under a point (type, grip, `dirtAdditive`, whether it is valid track). The probe (`S.probe`, diagnostics block in Look, off by default) reads it every 30 m across the track and saves it to `probe.log` together with `rainWater`/`rainWetness`: driving the same lap dry and wet shows whether the wet edge can be told apart. If not, the way forward is to learn from telemetry where the car loses grip.
