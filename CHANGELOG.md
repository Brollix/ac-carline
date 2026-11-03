# Changelog

Versions follow `MAJOR.MINOR.PATCH` while the app is pre-1.0: a new minor version for a feature that changes
how the line is computed or drawn, a patch for a fix. Each version is a git tag and a GitHub release.

## 0.4.0: night, wet weather and a minimal settings window

**Visible at night**
- Day brightness and Night brightness sliders. The night one counts five times (the exposure rises at night),
  and the two are blended through dusk and dawn so the line never dips.
- Night is read from the sky the game is rendering, not from the clock or the sun angle (they disagree under
  Pure weather). "Preview night" lets you tune it in daylight.

**Wet weather**
- The game's road grip ignores rain, so the water on the road takes grip off. Slicks lose most of it, rain,
  wet and inter tyres a quarter of that, and cornering loses more than braking.
- Aquaplaning computed from the tyre pressure: grip falls with speed, and a wet road gets a top speed for
  straights. That stretch is coloured but stays flat, and the HUD says SLOW DOWN. Dry roads are untouched.
- Live grip: a tyre well past its peak lowers the model's grip (once per slide), a car that holds more
  lateral g than predicted without sliding raises it (up to x1.3, weighing more than a slide). SLIP shows in
  the HUD.

**Learning and warnings**
- A clean, faster pass moves a corner's limit straight to the speed you carried (+1%), instead of at most 3%
  per pass.
- The yellow/orange warning is a share of the braking distance plus a lead time at your speed, longer when wet.
- HUD words follow the colour just ahead: CLEAR, READY, BRAKE.

**Interface**
- Real colour pickers for the three colours. Drive, Learning and Settings tabs cut down to what is used.
- `carline.log` also records the conditions (grip, water, sky, brightness) for diagnosis.

## 0.3.1: fix for a load failure

- The script failed to load in the game (LuaJIT allows at most 200 local variables per function). Sections are
  now grouped into blocks and tables, errors go to `carline.log` (`logs.bat` shows it), and the offline check
  (`test-modelo.bat check`) looks for LuaJIT's limits before the game does.

## 0.3.0: plug-and-play line

- The least-curvature line is computed in milliseconds when the track loads (coarse to fine), so a good line is
  there from the first metre.
- Then it is tuned for the car on a background worker (no FPS cost) with adaptive control points and local
  re-evaluation, and the line updates by itself when done. Saved per car and track.
- `tools/bench.lua` measures lap time against computing time of each pass.

## 0.2.0: fastest line for each car

- The line is now computed for each car: the least-curvature line inside the track edges, refined for lap time
  with the car model.
- Setting for the room kept from the track edge (negative uses kerbs).

## 0.1: first release

- Car model from the car's own physics files (`data.acd` included): corner, braking and acceleration limits at
  every speed. Follows tyre compound, fuel, brake bias, ABS, track grip and wing angles live.
- Learns from the g-forces the car really holds and from every corner you drive.
- Separate corner and braking margins; yellow/orange warning sized to each braking zone.
- Chevrons, Arrows, Blocks or Line with their own size settings; colours that look emissive by day and night.
