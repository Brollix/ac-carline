# CarLine

A dynamic racing line for Assetto Corsa that is computed from **the data of the car you're driving**: tyres, downforce, brakes and engine. It's right for an F1 car, a GT3 or a road car on street tyres from the first lap, with no per-car tuning.

Requires [Content Manager](https://acstuff.club/app/) and [Custom Shaders Patch](https://acstuff.club/patch/).

## How it works

Most racing line apps guess how much grip the car has, or use the same numbers for every car. CarLine reads the car's own physics files (the same ones the game uses, packed `data.acd` included) and works out how hard the car can corner, brake and accelerate at every speed:

| Data | What it gives |
|---|---|
| `tyres.ini` | Friction of the compound you're on, and how it drops with load |
| `aero.ini` | Downforce and drag of every wing, at the angle of your setup |
| `brakes.ini`, `electronics.ini` | Brake torque, brake bias, ABS |
| `car.ini`, `suspensions.ini` | Mass with your current fuel, weight distribution, CG height, track width |
| `drivetrain.ini`, `engine.ini`, `power.lut` | Gears, torque, turbo boost, traction |

**The line itself is computed for the car too, and it's plug and play:**

1. When the track loads, it computes the least-curvature line inside the track edges. This takes milliseconds, so a good line is there from the first metre. In tests it gives most of the total gain.
2. Then, on another CPU core (no FPS cost), it tunes that line for your car: it nudges it sideways corner by corner and keeps every change that makes a lap faster with this car's model. Control points are dense in corners and sparse on straights (spacing `√(8 · 5 cm / curvature)`), and only the stretch of track around each change is recomputed. When it's done, the line updates by itself.

Both are saved per car and track, so next time the tuned line is there straight away.

From that line's curvature and the car model it computes the top speed at every point and the braking ramp before each corner.

It keeps up with the session: tyre compound, fuel, brake bias, ABS, track grip and wing angles are followed live. While you drive, it also watches the g-forces the car really holds; if the car does more than its data predicts, the model is raised for that car and saved. On top of that, every corner learns from your passes: a clean pass faster than the target moves its brake point later, going off moves it earlier.

**Night and rain are part of it.** The line is bright enough to read at any time of day: it has a Day brightness and a Night brightness, blended through dusk and dawn from the sky the game is rendering. On a wet road the game's own road grip doesn't change, so CarLine takes grip off for the water on the road (slicks lose much more than rain tyres), lowers it as speed goes up (aquaplaning, computed from the tyre pressure), and watches the car itself: a slide makes the line more cautious, and a car holding more than predicted raises it.

Some numbers from the model:

| Car | Corner g at 100 / 200 km/h | Braking g at 200 km/h | Speed in a 100 m radius corner |
|---|---|---|---|
| F1 2025 | 2.4 / 4.0 | 3.5 | 257 km/h |
| McLaren 650S GT3 | 1.5 / 1.9 | 1.8 | 145 km/h |
| Mazda MX-5 (street) | 0.95 / 0.91 | 1.05 | 109 km/h |

## Install

1. Download `CarLine-v*.zip` from [Releases](../../releases).
2. Drag it into Content Manager and click **Install**. Or extract it into your Assetto Corsa folder, so the files end up in `assettocorsa\apps\lua\CarLine`.
3. On track, open the apps bar (right edge of the screen) and enable **CarLine**. **CarLine HUD** is a small window with just the brake call.
4. Turn off the game's own ideal line with **Ctrl+I**.

The track needs `ai/fast_lane.ai` (almost all tracks have it): CarLine reads the track's geometry and edges from it.

## Reading the line

- **Green (CLEAR):** you have margin.
- **Yellow to orange (READY):** a braking zone is coming, or on a wet road you are close to the top speed the straight allows (the HUD says **SLOW DOWN** then, and that stretch stays flat). The warning is a share of the braking zone plus a lead time at your speed, so a hard stop warns you early and a small lift barely shows.
- **Red (BRAKE):** at your current speed you can't make that part of the track. Brake as late as possible once the red reaches your car.

Red markers stand up and fall like dominoes as you brake. The HUD word follows the colour just ahead of the car: CLEAR, READY, BRAKE, or SLOW DOWN. **SLIP** shows for a moment when a tyre is past its grip peak on a wet road. **Ctrl+Shift+D** turns the line on and off.

## Settings

- **Drive:** show the line, its style (Chevrons, Arrows, Blocks, Line), the 3D domino option, fastest line for this car on or off, with progress and **Recompute**, and learning on or off.
- **Learning:** aggressive learning, the track map, the table of corners, and a reset.
- **Settings, Car:** use the car's data, grip and braking multipliers (or manual physics if the data can't be read), corner and braking margins (1.00 = on the limit; warns too late: lower one, too early: raise it), and **Wet grip loss (slicks)**, how much grip slicks lose on a fully wet road.
- **Settings, Look:** the three colours (click a swatch for a colour picker), distance ahead, **Ready zone** (length of the warning), **Day brightness**, **Night brightness** (with a **Preview night** switch and a line showing what the app is reading), height and width of the shape.

See [CHANGELOG.md](CHANGELOG.md) for what changed in each version.

## Development

- `app/CarLine/`: the app as it goes into the game. `carmodel.lua` is the car model, `lineopt.lua` the line optimizer (run by `lineworker.lua` on another core), `CarLine.lua` the rest.
- `install.bat`: copies the app into the game folder, keeping what it learned.
- `package.bat`: builds the distributable zip in `dist/`.
- `logs.bat`: shows the app's log (`carline.log` in the app folder: errors with stack traces, car model, line timings) and CarLine's lines from CSP's log (load errors).
- `test-modelo.bat`: offline tests against the installed cars, using Content Manager's AcTools to read car data and MoonSharp to run the Lua code:
  - no arguments: model table for every race car;
  - `<carId> ...`: those cars;
  - `raw <carId> <file>`: prints a car data file (decrypts `data.acd`);
  - `check`: syntax check, plus the LuaJIT limits MoonSharp doesn't enforce (200 locals alive at once, 60 upvalues per function);
  - `smoke <carId>`: runs the whole app with a mocked CSP on a fake track;
  - `bench <carId> [iterations]`: lap time vs computing time of each line pass.

The tests need a Content Manager build for its DLLs (path set at the top of `test-modelo.bat`).

## License

Copyright (c) 2026 Brollix. Source-available, all rights reserved: free for personal use, no selling or redistributing modified copies. See [LICENSE](LICENSE).
