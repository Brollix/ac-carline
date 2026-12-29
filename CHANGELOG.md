# Changelog

Versions follow `MAJOR.MINOR.PATCH` while the app is pre-1.0: a new minor version for a feature that changes how the line is computed or drawn, a patch for a fix.

---

## Unreleased

| Area | Change |
|---|---|
| Line | No more weaving in chicanes (fn_imola, Variante Alta): the tuning uses a handful of control points per corner instead of one every 3 m, and a wavy line costs time. Changes of curvature per lap on fn_imola: 285 to 31, for 0.24 s of model lap time. Saved lines are computed again |
| Line | **Smoothing** slider (Drive tab): from the fastest line to the smoothest |
| Learning | What you teach it shows up while you drive, between corners, with a message ("Line updated: C5 +4 km/h"). Before, it waited until the car was stopped, in the pits or paused |
| Learning | A pass is no longer counted twice when the line on the road was older than what had been learned, or when the car model had risen from the same g-forces (a corner could end up faster than anything the car had done) |
| Replay | The line is hidden in replays (Setup tab to change it), and nothing is learned from them |
| Window | Reordered: Drive has only what you change while driving, with Cautious / Normal / Aggressive for braking and corner speed; the new Setup tab has the rest |
| Car model | Cars whose data the game can't hand to apps (protected `data.acd`, #2) get a model of their own instead of none. It starts from the kind of car (formula, GT3, GT4, street..., from its public description), and then learns tyre grip and downforce separately from what the car is seen doing, so one corner teaches all of them. Against 29 sessions with 7 protected GT3 cars, it starts about 16% low in corners and ends about right. Not yet driven in the game with a protected car |
| Pace | Less cautious by default: **Normal** is now the limit the car's data gives (it was 0.95 of it; cars were measured cornering 11-22% harder than their data says) and **Aggressive** goes over it. The old default is **Cautious**. Saved default margins move to the new Normal |
| Learning | What a car does over its data also counts, by half, at speeds it has not been seen at yet |
| Learning | Your own trajectory no longer replaces the line where joining it would make the corner slower (at fn_imola C6, a flat-out kink, it bent the line into an S and asked for 177 km/h instead of 252). Lines already learned that way are dropped when they load |
| Learning | A car's grip and braking over its data are only believed when seen twice, and without what the banking, a compression or a slope add. It used to keep the single highest reading ever: a GT3 had +26% grip at 80-100 km/h, and a line 12% too fast there. What cars with readable data had learned that way starts again |
| Car model | Downforce and drag come from the car's file, as before. If the file can't be read or gives a drag no car has (RSS Ferrari 296 GT3: no downforce and 432 km/h of top speed), they are taken from what the game reports after 4 s of driving fast and straight, checked against the load on the tyres. `carline.log` shows both. Not yet tried in the game |
| Line | No more swerve at the start/finish line (fn_imola: the line opened up to 5.7 m on the straight). The step between the last point of the track and the first was not as long as the others, and the line was computed as if it were. The line of every track is computed again once |
| Learning | Braking counts more than corner speed: the braking point is learned at once, the corner speed 40% of the way per pass |
| Learning | Your own trajectory is copied much less: only in a real corner (never on a straight or a flat-out kink), and only if you were at least 1% faster in two passes, with the same speed or more and less sideways force than on the app's line |
| Line | **Lock the line** (Drive tab): the shape stays as it is, braking and speed keep learning |
| Line | **Recompute the line** and the Smoothing slider now drop what was copied from your trajectory; the speeds learned stay |
| Line | One braking zone per turn. A turn with two slow points went red, let go and went red again; if there is no room to gain 10 km/h between them, the line now asks to brake once and hold (fn_imola: 10-12 such places per lap down to 1-2) |
| Learning | A car touching the ground or a kerb is no longer taken for a crash (Oschersleben C9: the corner lost 8% of its speed lap after lap without a crash). It has to lose speed too |
| Car model | Cars whose downforce makes no sense in the file nor in the game (RSS GT cars with their own physics) get it from the load on the tyres, once two readings agree |
| Learning | How hard you brake is read from the whole braking zone, not from its single highest point, and not from a corner taken slowly. It could ask for 50% more braking than the car has shown; now 30% at most |
| Learning | A car that does far more than the app thought (RSS Formula Hybrid) is learned in about two braking zones. Until now anything over 1.3 times the car model was thrown away, so the braking point stayed early for good |
| Learning | Braking is read from the first instant of the braking, where a car with downforce brakes hardest, and a corner taken much faster than the line is learned whole at once |
| Car model | A car whose downforce can't be understood starts with that of its kind instead of none, until it is measured on the first straight |
| Line | Corner exits use the whole road where that is faster (Fuji, the hairpin of sector 2). 0.02 to 0.3 s a lap on the tracks tried |
| Line | No more swing just after the finish line (Lausitzring: up to 13 m to the side on the straight). Where the lap closes the game can leave a gap or repeat a stretch, and the line bent to make up for it |
| Learning | Braking is learned both ways. It only ever went up: going straight on into a big run-off (Road America T5) counted as a fast pass, and the marker came later every lap (#4). Now a missed corner moves it earlier at once, and so do two passes braking at the limit without slowing down as much as the line asks, or three braking well before it |
| Learning | The braking learned per corner starts again once, as the old one could be too high |
| Car model | Downforce measured from the tyres is an average of every reading, so fast corners no longer change by 20 km/h between laps |
| Learning | Fixes from a full review of the logic. The corner speed comes down too, without an off: two passes with the tyres at their limit and slower than the line. It no longer creeps up in every clean pass |
| Learning | "Recompute the line", the Smoothing slider, the rain and the end of the tuning no longer erase learned corners: each one goes to the nearest corner of the new line |
| Learning | Nothing is learned from a pass that starts past the apex (leaving the pits, a new line). Going off and back to the pits takes back what that pass taught |
| Learning | Two corners close together no longer add up their learned speeds. The safety and braking margins are no longer learned away |
| Learning | Rain and dry stay apart in every setup, best lap included. Grip seen in the rain or braking in a dip no longer counts as dry grip: the grip learned per car starts again once |
| Car model | AWD2 cars drive all four wheels. The braking of cars without ABS no longer jumps between two values |
| HUD | It no longer freezes with the line hidden, and "Next corner" is the next one, not the slowest within 800 m |
| Markers | The gear shown is the one for this corner, not for a slower one after it |
| Tracks | Point-to-point tracks no longer ask for a stop just before the finish |
| Performance | While driving, the speed profile is computed on another CPU core; without that, a slice per frame |

---

## 0.8.0: the app in modules, a wet line that keeps a measured distance from the edges, and no zig-zags on bumpy tracks

*Includes everything in 0.7.2 and 0.7.3 below (the same work, in the module layout).*

| Area | Change |
|---|---|
| **Wet line** | Measured on the road: with water, the tyres slip 2 to 3 times more within about 0.75 m of the track edge, and the same lap in the dry shows nothing of the sort. The line now keeps a distance between the tyres and the edge that goes from the dry one (0.2 m) to the new **Wet: distance from the edges** (0.9 m by default, in Car tuning) with the road fully wet, following the water level. It replaces **Wet: room from the edges**, which added up to 1 m on top and left the line farther away than needed. The wet lines saved before are not used and are computed again |
| **No more zig-zags** | On some tracks (Lausitzring, reported in issue #3) the fastest line came out with small kinks, 5 to 10 cm every 2 m, drawn as a zig-zag. The optimizer's smallest moves were shorter than what the lap model can see, so nothing ever took them out. After each optimizer pass the line now gets a light smoothing, kept only if the lap is not slower: on Lausitzring the kinks over 5 cm went from 43 to 3, and in the offline tests every lap got slightly faster. Saved lines are computed again |
| **Credits and contributing** | CarLine started from Domino Line (MIT), and the README, the license file and the About tab now say so. About also links the GitHub page, for the newest version, issues and contributions |
| **Settings hint** | The compact **CarLine HUD** window now says, in one small line, that the settings are in the **CarLine** window of the apps bar. It goes away for good the first time that window is opened |
| **Diagnostics** | A wet edge test (switch in the closed **Diagnostics** section, off by default) writes how much the tyres slip by distance to the edge and by lateral g to `wetedge_c<distance>_<time>.log`, to repeat the measurement with another car or track |
| **Under the hood** | The app is no longer one 2,900-line file: the log, the saved options and the shared state, and the window, are modules (`cl_log.lua`, `cl_cfg.lua`, `cl_state.lua`, `ui\core.lua`, `ui\tabs.lua`). Nothing changes in what it does; the window modules live in the new `ui` folder, which the zip and `install.bat` copy |

---

## 0.7.3: a line that knows the road, the walls and what the tyres can do at once

| Area | Change |
|---|---|
| **Braking while turning** | The speed profile gave the car its full braking (and full traction) while it was still turning near its limit, so in a left-right sequence the marker for the second corner came while the car was still leaning on the first one, and it slid, ABS or not. Now braking and acceleration only get what turning leaves free (the friction circle). Brake markers in linked corners come earlier and the speeds there are lower |
| **Calibration per speed** | When the car did more than its data predicts, the whole model was raised by the best ratio seen at any speed (up to x1.30), so a fast corner with downforce made slow corners ask for 2 g. It is now kept per 10 km/h and only raises the speeds where the car really did more. The old calibration file is ignored |
| **Hills, compressions and banking** | The road was flat for the model. Now a compression (Eau Rouge) adds grip and a crest takes it away, a slope helps or hurts braking and acceleration, and a road banked towards the inside of a turn adds grip (off-camber takes it away). Heights come from the AI line and the banking from the road under each point; both checked against replays |
| **Walls** | On street circuits the track's edge data can reach past the wall, so the line ran almost under it. A ray along the road finds walls before (or just past) the edge, and the line keeps 0.5 m from them (**wallClear**) instead of the 0.2 m kept from a painted edge |
| **A smoother, faster line** | The optimizer moves the line with smooth curves instead of bumps that joined into S bends, and never clips them at the edges: no more zig-zags (worst kink 0.86 m to 0.19 m at Miami) and 0.1 to 0.2 s faster. After it, a second, slower pass runs in the background (never in the game's thread) and gains up to 0.6 s more. Saved lines are computed again |
| **Tyres and air** | The model now follows the game's tyre temperature grip and the car's own wear curve, and the air density from the temperature and pressure (cold air: more downforce and more drag). Shown in the `conditions` line of `carline.log` |
| **Corners from the car** | Corner detection used a fixed 240 km/h: it now uses the car's own top speed. The braking zone of each corner is the distance the car really needs to brake from top speed to that corner, not a fixed 250 m |
| **Crashes** | A hit against a wall or a car now counts as a bad pass, and the car is watched for 150 m after the corner: a crash, an off or a spin just after it takes back what the pass taught, lowers the corner a little and stops it learning upward for two clean passes |
| **Lift corners** | Where you keep lifting off at top speed without braking, and the model had full throttle, two laps at the same place add a corner with the speed you carry |
| **No stutter** | Nothing is recomputed while you drive: what a corner teaches, a lift corner, the lap confirmed, a new best lap and changes of the tyres, fuel, air or calibration wait until the car is stopped, in the pits or paused, and are applied then. The line is computed when the track loads and during the lap only compares your speed with it. Recomputing at corners had caused hundreds of slow frames per session in the first build of this version (one of them ended in a crash) |

---

## 0.7.2: the wet grip can come back up, the line follows the road's banking and a storm is not night

| Area | Change |
|---|---|
| **Learning in the rain** | What the app learns per corner (carried speed up to x1.5, braking, your best lap and line) was one set per car and track, so what was learned in the dry was applied on a wet road too: on Monza 66 the first two corners went into the rain with +26% and +33% on their speed, and the brake markers came far too late. Wet (water step 1 or more) and dry are now learned in separate files (`learn_..._wet.txt`): the first laps in the rain start from the car model with nothing learned, and the dry files are kept as they were. The set switches by itself when the rain starts or stops |
| **Laps map** | The track map in Laps was a mirror image of the game's own map (only one axis was flipped). Both are flipped now. The track is still turned so its longest side is horizontal, so the orientation is not the game's, only the handedness |
| **Banking** | On a banked or cambered road the line stayed parallel to the horizon instead of tilting with the road. The strip is now laid on the road: when the track loads the app measures how much the road slopes under every point and the two sides of the strip follow it |
| **Night in a storm** | A storm at midday is as dark as a night sky, so the line was drawn at night brightness (burnt to white) with heavy rain. With water on the road and the clock between 10:00 and 15:00, only a much blacker sky counts as night now. Dry roads and night rain are unchanged. If the line is still too bright in a storm at dusk or dawn, lower **Night brightness** |
| **Live wet grip** | The grip the app learns on a wet road could only go down: each slide took 5% off (down to 60%) and nothing ever gave it back, so after a few slides the markers stayed too cautious for the rest of the session, and the bonus for a car that holds more grip than predicted never worked either. A bug swallowed by a protected call stopped the recovery from running; it does now |
| **Wet line** | When the water level changed (rain starting or stopping), the line for the new level was never loaded or computed and the old one stayed on screen. It is now, as the 0.6.1 notes say |

---

## 0.7.1: one brake marker at a time and a guide for what is on the road

| Area | Change |
|---|---|
| **Brake markers** | With the line drawn far ahead, every corner in view had its own circle and gear number, so the screen filled with numbers. Now only the nearest brake marker is drawn; **Markers at once** in Look (Brake marker) shows up to 4 |
| **Gear number** | Smaller by default, with its own **Gear number size** slider in Look |
| **Gear to drop to** | It dropped a gear more than needed (2nd for a corner 3rd takes flat out). Now it is the highest gear that still gives at least 75% of the best drive force at that speed, capped by what the tyres can put down, using the real revs. A gear already shown stays while it gives 65% or more, so a corner on the edge between two gears stops flipping while its marker is on screen |
| **Guide** | Drive starts with a closed section, **What am I looking at?**, that explains the line colours, the circle (it fades as you ease off the brake) and the number in it. The brake marker settings now have tooltips |

---

## 0.7.0 (never published): learning that ignores traffic, and a fix for the learned acceleration

*No zip or release was made for this version. These changes shipped inside 0.7.1.*

| Area | Change |
|---|---|
| **Learning with traffic** | With another car on track (AI included) a pass no longer changes corner speed, the braking factor or the off/spin penalty: a slipstream makes a pass look faster than the car is. Your own line and the lateral limits keep learning, and clean passes still count. The window says when it is skipping. A switch in Drive, **Learn speed only when alone on track**, turns this off |
| **Learned acceleration** | It moves both ways now and stays within 15% of what the car's data says. Before, one lucky run (a slipstream, a downhill) stuck for good and made the exits look faster than the car is |
| **Game's ideal line** | CarLine sends the game's `IDEAL_LINE` command (the binding in `cfg\controls.ini`, key **I** by default; it was documented as Ctrl+I by mistake) instead of trying four guessed names, and logs what came back |
| **Diagnostics** | A surface probe (switch in the closed **Diagnostics** section at the end of Drive, off by default) writes the physics surface across the track every 30 m to `probe.log`, next to the rain numbers, to find out whether the track data says where puddles gather |

---

## 0.6.1: gear to drop to and a wet line that avoids the edges

| Area | Change |
|---|---|
| **Gear to drop to** | The brake marker shows, as a number in its centre, the gear to be in for the corner it leads to: the highest one that keeps the engine in its power band (from 85% of peak power up to just under the limiter), from the car's gears, torque curve and tyre radius. A switch in Look turns it off. `carline.log` lists the gear the model picks at 50 to 250 km/h |
| **Wet line** | Puddles gather at the sides, so with water on the road the line keeps more room from the track edges (up to 1 m extra per side with the road fully wet, setting **Wet: room from the edges** in Car tuning). The line is computed again when the water level changes by a step (at most once every 20 s) and saved per level; dry roads are untouched |
| **Brake marker** | Its opacity can now reach 0 when almost no braking is needed, and the gear fades with it |

---

## 0.6.0: faster learning, sector times and a circle for the brake point

| Area | Change |
|---|---|
| **Faster learning** | A clean pass is applied at the apex (provisional, weight 70%), gains weight with each track sector crossed cleanly (the game's sector splits; if the track has none, each next corner's apex), and is confirmed when the lap is completed. An off or a spin in that corner takes it back |
| **Braking learned per corner** | If you slowed down from a point in the red and still made the corner, that braking becomes the model's for that approach (up to x1.5), so the red moves to where you really brake |
| **Smoother motion** | Finer colour steps, the standing height is smoothed along the line, and the animation is frame-rate independent |
| **Brake marker** | A circle on the road, colour and size are settings. It glides along the line instead of jumping, fades as the braking still needed gets smaller, and can be moved against the line: side, up or down, forward or back. A **Preview** switch shows one on the line ahead of the car (following it) to set it up without waiting for a braking zone |
| **Window** | Tabs are Drive, Look, Laps and About. Pick a line style in Drive and its settings show right under it. Car tuning is a closed section of Drive. What it learned per corner and the track map are closed sections of Laps. The car's data and learning are always on, so their switches are gone |
| **Sector times** | Laps shows this lap's sectors, the last lap, the best of each sector and the gap, and the best sectors added up. Only where the track has sectors |
| **Line style** | The red part rises like a wave and comes down as it turns into the other colours (wave height setting) |

---

## 0.5.0: brake marker, About tab and a reorganized window

| Area | Change |
|---|---|
| **Brake marker** | A marker across the line at the exact brake point: a flat bar with a low wall on its near edge. Colour, width and height are settings. Not drawn on wet straights limited by top speed (**SLOW DOWN**), because that is not a braking zone |
| **Game's ideal line** | CarLine turns it off by itself when it is on (it overlapped the line). It tries the Ctrl+I command and logs the result in `carline.log`; a switch in Drive disables this |
| **Window** | Tabs are now Drive, Look, Car, Learning and About. Colours (four now), brightness, sizes and the marker live in Look. Diagnostics are hidden unless enabled in About |
| **Shape thickness** | Thickness slider back for Chevrons and Arrows |
| **Lap time** | Learning shows the ideal lap time (of the line being drawn, at the limit of the car), your best lap and the gap |
| **About** | Version (read from `manifest.ini`), author and Discord for feedback |

---

## 0.4.0: night, wet weather and a minimal settings window

| Area | Change |
|---|---|
| **Night** | Separate **Day brightness** and **Night brightness**, blended through dusk and dawn so the line never dips. Night counts five times, because exposure rises at night |
| **Night detection** | Read from the sky the game is rendering, not from the clock or the sun angle (they disagree under Pure weather). **Preview night** lets you tune it in daylight |
| **Wet grip** | Water on the road takes grip off: slicks lose most of it, rain, wet and inter tyres a quarter of that. Cornering loses more than braking |
| **Aquaplaning** | Computed from tyre pressure: grip falls with speed, and a wet road gets a top speed for straights. Dry roads are untouched |
| **SLOW DOWN** | That straight is coloured but stays flat (only a real braking zone stands up), and the HUD says **SLOW DOWN** |
| **Live grip** | A tyre well past its grip peak lowers the model's grip (once per slide). A car holding more lateral g than predicted raises it, up to x1.3, and that weighs more than a slide. **SLIP** shows in the HUD |
| **Instant learning** | A clean, faster pass moves a corner's limit straight to the speed you carried (+1%), instead of at most 3% per pass |
| **Warnings** | The yellow to orange warning is a share of the braking distance plus a lead time at your speed, longer when wet |
| **HUD words** | Follow the colour just ahead of the car: CLEAR, READY, BRAKE |
| **Interface** | Real colour pickers for the three colours. Drive, Learning and Settings tabs cut down to what is used |
| **Log** | `carline.log` also records the conditions (grip, water, sky, brightness) for diagnosis |

---

## 0.3.1: fix for a load failure

| Area | Change |
|---|---|
| **Fix** | The script failed to load in the game: LuaJIT allows at most 200 local variables per function. Sections are now grouped into blocks and tables |
| **Log** | Errors go to `carline.log` (`logs.bat` shows it) |
| **Tests** | The offline check (`test-modelo.bat check`) looks for LuaJIT's limits before the game does |

---

## 0.3.0: plug-and-play line

| Area | Change |
|---|---|
| **Instant line** | The least-curvature line is computed in milliseconds when the track loads (coarse to fine), so a good line is there from the first metre |
| **Background tuning** | Then it is tuned for the car on a background worker (no FPS cost) with adaptive control points and local re-evaluation. The line updates by itself when done, and is saved per car and track |
| **Tools** | `tools/bench.lua` measures lap time against computing time of each pass |

---

## 0.2.0: fastest line for each car

| Area | Change |
|---|---|
| **Per-car line** | The line is computed for each car: the least-curvature line inside the track edges, refined for lap time with the car model |
| **Setting** | Room kept from the track edge (negative uses kerbs) |

---

## 0.1: first release

| Area | Change |
|---|---|
| **Car model** | Built from the car's own physics files (`data.acd` included): corner, braking and acceleration limits at every speed. Follows tyre compound, fuel, brake bias, ABS, track grip and wing angles live |
| **Learning** | From the g-forces the car really holds and from every corner you drive |
| **Warnings** | Separate corner and braking margins; yellow to orange warning sized to each braking zone |
| **Look** | Chevrons, Arrows, Blocks or Line with their own size settings; colours that look emissive by day and night |
