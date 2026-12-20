<p align="center"><img src="docs/images/logo.png" width="96" alt="CarLine logo"></p>

<h1 align="center">CarLine</h1>

![CarLine at Eau Rouge: the line turns yellow before the corner and the violet circle shows the brake point and the gear](docs/images/eau-rouge.jpg)

**A racing line for Assetto Corsa that knows your car.**
It draws the fastest line on the track and tells you when to brake, using the real physics data of the car you're driving: tyres, downforce, brakes and engine. An F1 car, a GT3 or a road car on street tyres each get their own line from the first lap, with no setup.

Works day and night, dry and wet. Requires [Content Manager](https://acstuff.club/app/) and [Custom Shaders Patch](https://acstuff.club/patch/).

---

## At a glance

| | |
|---|---|
| **Made for your car** | Reads the car's own physics files and works out how hard it can corner, brake and accelerate at every speed |
| **Learns while you drive** | Pass a corner faster and clean, and the line updates at the next point, not at the end of the lap |
| **Visible at night** | Separate Day and Night brightness, blended through dusk and dawn |
| **Understands rain** | Takes grip off for water, tyre type and speed (aquaplaning), and reacts when the car slides |
| **Plug and play** | A good line is there from the first metre; it keeps improving in the background with no FPS cost |

---

## Reading the line

The line is a colour code. You don't need to read numbers:

| Colour | HUD word | What it means | What to do |
|---|---|---|---|
| **Green** | **CLEAR** | You have margin | Keep going |
| **Yellow to orange** | **READY** | A braking zone is coming | Get ready |
| **Red** | **BRAKE** | At this speed you can't make that part of the track | Brake as late as possible once the red reaches your car |

The violet **circle** on the road is the brake point. It fades as the braking still needed gets smaller: ease off the brake with it (trail braking). The **number** in it is the gear to be in for that corner. Only the nearest one is drawn (**Markers at once** in Look). The red markers stand up and fall like dominoes as you brake. The warning length follows how hard the stop is: a big stop warns early, a small lift barely shows.

![Braking into La Source: red line, the brake point circle with gear 1, and BRAKE in the HUD](docs/images/brake.jpg)

**Extra words in the HUD**

| Word | When |
|---|---|
| **SLOW DOWN** | Wet road: you're close to the top speed this straight allows. That stretch stays flat, because it isn't a braking zone yet |
| **SLIP** | A tyre just went past its grip peak on a wet road |

Press **Ctrl+Shift+D** to turn the line on and off.

---

## Install

1. Download `CarLine-v*.zip` from [Releases](../../releases) or from [OverTake](https://www.overtake.gg/downloads/carline.90013/).
2. Drag it into Content Manager and click **Install**.
   (Or extract it into your Assetto Corsa folder so the files end up in `assettocorsa\apps\lua\CarLine`.)
3. On track, open the apps bar (right edge of the screen) and enable **CarLine**.
   **CarLine HUD** is a small window with just the brake call.
4. CarLine turns off the game's own ideal line by itself. If it stays on, press its key (**I** by default).

The track needs `ai/fast_lane.ai` (almost all tracks have it): CarLine reads the track's geometry and edges from it.

---

## The details

<details>
<summary><b>How it works</b></summary>

### 1. It reads your car

CarLine reads the same physics files the game uses (packed `data.acd` included):

| File | What it gives |
|---|---|
| `tyres.ini` | Friction of the compound you're on, and how it drops with load |
| `aero.ini` | Downforce and drag of every wing, at the angle of your setup |
| `brakes.ini`, `electronics.ini` | Brake torque, brake bias, ABS |
| `car.ini`, `suspensions.ini` | Mass with your current fuel, weight distribution, CG height, track width |
| `drivetrain.ini`, `engine.ini`, `power.lut` | Gears, torque, turbo boost, traction |

Some numbers from the model:

| Car | Corner g at 100 / 200 km/h | Braking g at 200 km/h | Speed in a 100 m radius corner |
|---|---|---|---|
| F1 2025 | 2.4 / 4.0 | 3.5 | 257 km/h |
| McLaren 650S GT3 | 1.5 / 1.9 | 1.8 | 145 km/h |
| Mazda MX-5 (street) | 0.95 / 0.91 | 1.05 | 109 km/h |

### 2. It builds the line for that car

1. **At load (milliseconds):** the least-curvature line inside the track edges. It gives most of the total gain, so a good line is there from the first metre.
2. **In the background (another CPU core, no FPS cost):** it nudges the line sideways corner by corner and keeps every change that makes a lap faster with this car's model. Control points are dense in corners and sparse on straights, and only the stretch around each change is recomputed. When it's done, the line updates by itself.

Both are saved per car and track. From the line's curvature and the car model it then works out the top speed at every point and the braking ramp before each corner.

### 3. It keeps up with the session

Tyre compound, fuel, brake bias, ABS, track grip and wing angles are followed live. It also watches the g-forces the car really holds: if the car does more than its data predicts, the model is raised for that car and saved. On top of that, every corner learns from your passes: a clean pass faster than the target moves its brake point later, going off moves it earlier. With other cars on track the speed doesn't learn (a slipstream makes a pass look faster than it is), but your line and the lateral limits still do.

### 4. Night

Day brightness and Night brightness are separate sliders, blended through dusk and dawn so the line never goes dim. Night is read from the sky the game is actually rendering, not from the clock, so it works with weather mods like Pure. A **Preview night** switch lets you tune it in daylight.

### 5. Rain

The game's own road grip doesn't change with rain, so CarLine takes grip off for the water on the road: slicks lose much more than rain tyres, and cornering loses more than braking. Grip also falls with speed (aquaplaning, computed from tyre pressure), which gives wet roads a top speed for straights.

CarLine also watches the car itself. A slide makes the line more cautious (once per slide). A car holding more lateral g than predicted, without sliding, raises the model, and that weighs more than a slide.

On a dry road none of this applies.

</details>

<details>
<summary><b>Settings</b></summary>

| Tab | What's in it |
|---|---|
| **Drive** | **What am I looking at?** (closed: explains the colours, the circle and the number in it), show the line, brake point marker on/off, turn off the game's ideal line, **Learn speed only when alone on track**, fastest line for this car with progress and **Recompute**. Pick the line style (Chevrons, Arrows, Blocks, Line) and its own settings appear right under it (width, thickness, spacing, wave height, height). **Car tuning** (closed): grip and braking multipliers, wet grip loss, corner and braking margins |
| **Look** | The four colours (click a swatch for a colour picker), **Day** and **Night** brightness with **Preview night**, distance ahead, **Ready zone**, and the brake marker (how many at once, size, gear number size, side, up or down, forward or back, fade, and a preview on the line ahead of the car) |
| **Laps** | Ideal lap time, your best and the gap, a table of sector times with the best sectors added up, and a closed section with what it learned per corner, reset and the track map |
| **About** | Version, author and Discord for feedback |

<p align="center"><img src="docs/images/laps-tab.png" width="340" alt="The Laps tab: ideal lap, your best, what it learned per corner and the track map"></p>

The car's data is always used and learning is always on: if it doesn't learn a corner, it is because you aren't beating it (or there are other cars on track).

**Margins** (in Car tuning): 1.00 = on the limit. If it warns too late, lower the margin; too early, raise it.

</details>

<details>
<summary><b>Development</b></summary>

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

</details>

---

[Changelog](CHANGELOG.md) · [License](LICENSE): Copyright (c) 2026 Brollix. Source-available, all rights reserved: free for personal use, no selling or redistributing modified copies.
