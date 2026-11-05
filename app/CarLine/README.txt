CARLINE v0.7.0 - Racing line computed from your car's data
=========================================================

A dynamic racing line for Assetto Corsa. Instead of guessing how much grip
the car has, it reads the car's own physics data and works out how hard it
can corner, brake and accelerate at every speed:

- tyres.ini: friction of the compound you're on, and how it drops with load
- aero.ini: downforce and drag of every wing, at the angle of your setup
- brakes.ini, electronics.ini: brake torque, brake bias, ABS
- car.ini, suspensions.ini: mass with your fuel, weight distribution, CG
- drivetrain.ini, engine.ini, power.lut: gears, torque, turbo, traction

So an F1 car gets ~4 g at 200 km/h and a road car on street tyres ~0.9 g,
from the first lap. Track grip, compound, fuel, brake bias and wing angles
are followed live.

The line itself is computed for your car too. When the track loads, it
computes the least-curvature line inside the track edges (milliseconds),
so a good line is there right away. Then it tunes it for your car on
another CPU core and updates it when done. Saved per car and track.

While you drive, it watches the g-forces the car really holds. If the car
does more than its data predicts, the model is raised (per car, saved).
On top of that, per-corner learning fine-tunes each corner: clean faster
passes move the brake point later, going off moves it earlier. With other
cars on track the speed doesn't learn (a slipstream makes a pass look faster
than it is); your line and the lateral limits still do. A switch in Drive
turns this off.

REQUIREMENTS
- Content Manager + Custom Shaders Patch (CSP).
- A track with ai/fast_lane.ai (almost all have it).

INSTALL
1. Copy this folder to assettocorsa\apps\lua\CarLine.
2. The game's ideal line is turned off by the app (if not, press its key: I by default).
3. On track: apps bar (right edge) -> "CarLine" and optionally "CarLine HUD".

READING THE LINE
- Green (CLEAR): you have margin.
- Yellow / orange (READY): braking zone coming, or on a wet road you are
  close to the top speed the straight allows.
- Red (BRAKE): at your current speed you can't make that part of the track.
  Brake as late as possible once it reaches your car.
- A marker across the line (violet by default) shows the exact brake point.
- Ctrl+Shift+D turns the line on/off.

TABS
- Drive: line on/off, brake point marker, game's ideal line off, fastest
  line for this car. Pick the style and its settings show under it. Car
  tuning (closed): grip/braking multipliers, wet grip loss, margins (1.00 =
  on the limit; warns too late -> lower it, too early -> raise it).
- Look: colours, day/night brightness, distance ahead, warning length, and
  the brake marker (size, position against the line, fade, preview).
- Laps: ideal lap time against your best, sector times, and (closed) what
  it learned per corner, reset, track map.
- About: version, author and Discord for feedback.

The car's data is always used and learning is always on.

LICENSE
Copyright (c) 2026 Brollix. Free for personal use; no selling or
redistributing modified copies. See LICENSE.txt.
