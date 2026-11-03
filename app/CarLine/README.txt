CARLINE v0.4.0 - Racing line computed from your car's data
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
passes move the brake point later, going off moves it earlier.

REQUIREMENTS
- Content Manager + Custom Shaders Patch (CSP).
- A track with ai/fast_lane.ai (almost all have it).

INSTALL
1. Copy this folder to assettocorsa\apps\lua\CarLine.
2. Turn off the game's ideal line (Ctrl+I).
3. On track: apps bar (right edge) -> "CarLine" and optionally "CarLine HUD".

READING THE LINE
- Green (CLEAR): you have margin.
- Yellow / orange (READY): braking zone coming, or on a wet road you are
  close to the top speed the straight allows.
- Red (BRAKE): at your current speed you can't make that part of the track.
  Brake as late as possible once it reaches your car.
- Ctrl+Shift+D turns the line on/off.

SETTINGS TAB
- Car data: what the app read from the car (tyres, mass, downforce, g at
  100/200/250 km/h, top speed), grip/braking multipliers, and what it
  learned from your driving (with a reset button).
- Margins: corner speed and braking, separately. 1.00 = on the limit.
  Warns you too late -> lower a margin. Too early -> raise it.
- Visual: distance ahead/behind, warning length, height, brightness, colours.
- Shape: Chevrons, Arrows, Blocks or Line (pick in the Drive tab), each
  with its own size in metres and standing height.

LICENSE
Copyright (c) 2026 Brollix. Free for personal use; no selling or
redistributing modified copies. See LICENSE.txt.
