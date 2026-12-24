CARLINE v0.8.0 - A racing line for Assetto Corsa that knows your car
====================================================================

CarLine draws the fastest line on the track and tells you when to brake,
using the real physics data of the car you're driving: tyres, downforce,
brakes and engine. An F1 car, a GT3 or a road car on street tyres each get
their own line from the first lap, with no setup. Works day and night, dry
and wet.

It reads the same physics files the game uses (packed data.acd included):

- tyres.ini: friction of the compound you're on, and how it drops with load
- aero.ini: downforce and drag of every wing, at the angle of your setup
- brakes.ini, electronics.ini: brake torque, brake bias, ABS
- car.ini, suspensions.ini: mass with your fuel, weight distribution, CG
- drivetrain.ini, engine.ini, power.lut: gears, torque, turbo, traction

Tyre compound, fuel, brake bias, ABS, track grip and wing angles are
followed live. If the car holds more g than its data predicts, the model is
raised for that car and saved.

When the track loads it computes the least-curvature line inside the track
edges (milliseconds), so a good line is there right away. Then it tunes it
for your car on another CPU core (no FPS cost) and updates it when done.
Saved per car and track.

Every corner learns from your passes: a clean pass faster than the target
moves its brake point later, going off moves it earlier. With other cars on
track the speed doesn't learn (a slipstream makes a pass look faster than
it is); your line and the lateral limits still do.

Night is read from the sky the game renders, not from the clock, so it
works with weather mods like Pure. In the rain it takes grip off for the
water, the tyre type and the speed (aquaplaning), and a slide makes the
line more cautious.

REQUIREMENTS
- Content Manager + Custom Shaders Patch (CSP).
- A track with ai/fast_lane.ai (almost all tracks have it).

INSTALL
1. Drag the zip into Content Manager and click Install, or copy this folder
   to assettocorsa\apps\lua\CarLine.
2. On track: apps bar (right edge of the screen) -> CarLine.
   CarLine HUD is a small window with just the brake call.
3. CarLine turns off the game's own ideal line by itself. If it stays on,
   press its key (I by default).
When updating, overwrite this folder: what CarLine learned is kept.

READING THE LINE
- Green (CLEAR): you have margin. Keep going.
- Yellow to orange (READY): a braking zone is coming. Get ready.
- Red (BRAKE): at this speed you can't make that part of the track.
  Brake as late as possible once the red reaches your car.
- The violet circle on the road is the brake point. It fades as the braking
  still needed gets smaller: ease off the brake with it (trail braking).
  The number in it is the gear to be in for that corner.
- SLOW DOWN (HUD): wet road, you're close to the top speed this straight
  allows. SLIP (HUD): a tyre just went past its grip peak on a wet road.
- Ctrl+Shift+D turns the line on and off.

TABS
- Drive: show the line, brake point marker, how hard it asks you to brake
  and corner (Cautious, Normal, Aggressive), Smoothing (low: fastest line,
  high: cleaner and rounder line, a little slower), Lock the line (keeps its
  shape, only learns speed and braking) and what the colours mean.
- Look: line style, distance ahead, brightness and colours. Closed: shape
  and size, night, and the brake marker.
- Laps: ideal lap time against your best, sector times, how many corners it
  learned to take faster, and (closed) each corner, reset and the map.
- Setup: hide the line in replays, turn off the game's ideal line, learn
  speed only when alone on track, fastest line for this car. Closed: car
  margins and grip (1.00 = the data's limit; warns too late -> lower it, too
  early -> raise it), wet road, diagnostics.
- About: version, author, Discord for feedback, and the GitHub page (newest version, issues, contributions).

The car's data is always used and learning is always on.

PROBLEMS
carline.log in this folder has the errors and the car model. Send it with
your report: github.com/Brollix/ac-carline/issues

LICENSE
Copyright (c) 2026 Brollix. Free for personal use; no selling or
redistributing modified copies. See LICENSE.txt.
