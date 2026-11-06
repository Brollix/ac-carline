# Game data inventory: what Assetto Corsa + CSP expose to a Lua app that CarLine does not use yet

Date: 2026-11-06. Read-only study; nothing in the game was run. Everything marked **(verified)** was read in the SDK stubs, decoded from game files, or computed from them; **(inferred)** means a reasonable reading that the files cannot prove; section 3 lists what could not be checked.

Sources read:
- CSP Lua SDK stubs: `...\assettocorsa\extension\internal\lua-sdk\ac_apps\lib.lua` (18,443 lines; the full app API; `ac_car_cphys`, `ac_track_script`, `ac_new_modes`, `ac_tools`, `ac_online_script` add no track/physics data an app can use), `...\extension\internal\lua-shared\sim\{surfaces,ghost,cars,weather,ai,motec}.lua`, `lua-shared\utils\binary.lua`.
- CarLine code: `app\CarLine\{CarLine,carmodel,lineopt,lineworker,cl_cfg,cl_state}.lua`, `ui\{core,tabs}.lua` (the "used" column comes from grep, not memory).
- Game files: 131 `fast_lane.ai`, 89 `ideal_line.ai`, 131 `surfaces.ini`, 203 cars' data via `tools\bin\CarModelTester.exe ... raw <car> <file>`, `extension\config\rain_fx.ini`, track `extension\ext_config.ini`. Content Manager source (`C:\Users\agusb\ac-contentmanager\actools\AcTools\AiFile\AiPointExtra.cs`) for the `.ai` layout.
- Real CarLine output in the installed app folder: `...\assettocorsa\apps\lua\CarLine\calib_*.txt` (21 cars) and `carline.log`.
- Scratch scripts (decoders, scans) are in the session scratchpad, not in the repo.

---------------------------------------------------------------------------

## 1. Summary: the 10 untapped sources, ranked by expected impact on line accuracy

Effort: S = under a day, M = a few days, L = a week or more.

| # | Source | Exact API / file | Effort | Why it matters (evidence) |
|---|--------|------------------|--------|---------------------------|
| 1 | **Elevation: gradient and vertical curvature** in the speed model | `fast_lane.ai` extra `Grade` (dy/ds, verified); or the `P[i].y` CarLine already has from `physics.raycastTrack` (`CarLine.lua:1127`) | S | The profile is flat: `latAcc/brakeAcc/accelAt` (`CarLine.lua:154-173`) take speed only. `FY[i]` (slope) exists only for drawing (`CarLine.lua:131-139`). Grade is over 3% on 60% of Spa and 65% of the Nordschleife points, max 16%; `g*grade` = up to 1.6 m/s2 of braking/acceleration. Vertical curvature changes tyre load: up to +1.3 g compression / -0.9 g crest at 180 km/h (Spa, smoothed AI heights). |
| 2 | **Banking / cross-slope** per point in corner speed | `physics.raycastTrack(pos, dir, len, point, normal)` (normal out-param, unused) ; CarLine already computes `PAL.gradX/gradZ` (`CarLine.lua:1155-1168`) but only draws with it | S | Max AI-file `Camber` 0.096 at Spa (5.5 deg), 0.307 at the Nordschleife (17.9 deg). Lateral capacity changes by roughly `g*sin(bank)` (+0.1 to +0.3 g); not in `cornerSpeed` (`CarLine.lua:176`). The AI-file `Camber` field itself could not be tied to its own normal (section 3), so use raycast normals. |
| 3 | **Measure real mu from the tyres instead of LAT_EFF + up-only calibration** | `ac.getCar(0).wheels[i].{dy, dx, fy, fx, load, slipAngle, ndSlip, slipRatio}`; `car.localAngularVelocity`, `car.acceleration` | M | Calibration files show the model is wrong by a median x1.177 on 21 cars, 3 at the x1.30 cap (section 4). Only `ndSlip` is read today (`CarLine.lua:1295,1645`). `dy/dx` = the game's current friction coefficients (inferred, no description in the SDK): ratio to `DY_REF*(Fz/FZ0)^(LS_EXPY-1)` gives one live correction factor that already contains temperature, wear, pressure, camber, surface and water. |
| 4 | **Tyre thermal / wear / pressure state** | `wheels[i].tyreCore/Inside/Middle/OutsideTemperature`, `tyreOptimumTemperature`, `tyrePressure`, `tyreWear`, `tyreVirtualKM`, `tyreGrain/Blister/FlatSpot`; `tyres.ini` `[THERMAL_*] PERFORMANCE_CURVE`, `WEAR_CURVE`, `PRESSURE_*` | M | `PERFORMANCE_CURVE` is normalised to 1.0 at its peak in all 203 cars (verified), so `DY_REF` is the hot-tyre value. At 20 C the grip multiplier is 0.80-0.99 (median 0.92), at 40 C median 0.95, at 120 C median 0.96. `WEAR_CURVE` ends at 70-98% (median 80%). Not modelled; calibration is up-only. |
| 5 | **The tyre curves the game really uses on modern cars** | `tyres.ini` `DY_CURVE`, `DX_CURVE`, `DCAMBER_LUT`, `COMBINED_FACTOR` (11 / 11 / 10 / 16 cars: Aston Martin GT3 evo, BMW M4 GT3, AMG GT3 evo, Audi R8 evo II, Corvette Z06 GT3, Mustang GT3, ...) | S | `tyreAxle` (`carmodel.lua:92-112`) uses the `DY_REF` power law. For the Aston GT3 evo front tyre the `DY_CURVE` gives 0.78x the power law at 1,500 N, 0.87x at 2,500 N, 0.95x at 5,000 N (verified numerically). `DY0=DY1=0` in that file hints the curve replaces them (inferred). `DCAMBER_LUT` peaks at 1.04 at -4 deg camber; ignored. |
| 6 | **Air density, pressure, temperature, altitude, wind** | `ac.getCarPhysics(0).airDensity` (kg/m3, slipstream-affected) or `sim.ambientTemperature` + `ac.getAirPressure(pos)` (kPa) + `ac.getAirHumidity(pos)`; `sim.baseAltitude`, `car.altitude`; `engine.ini ALTITUDE_SENSITIVITY`; `ac.getWindVelocity()` (vec3, m/s) | S | `carmodel.lua:234` already has `opts.airDensity or 1.225` but `liveInputs` (`CarLine.lua:327-351`) never passes it. Dry-air density spans about 1.06-1.29 kg/m3 over realistic conditions (-12% to +5.5% vs 1.225; computed from p/(R T), inferred use) = same swing in downforce and drag. A 20 km/h wind is +-16% dynamic pressure at 70 m/s. |
| 7 | **Live aero state: ride height, ground effect, DRS, dynamic wings, fins** | `car.rideHeight[0..1]`, `car.aeroLiftFront/Rear`, `car.aeroDrag`, `ac.getCarPhysics(0).wings[i].{cl,cd,aoa,angle,yawAngle,groundHeight}`, `car.drsAvailable/drsActive`; `aero.ini` `LUT_GH_CL`, `DYNAMIC_CONTROLLER_n`, `FIN_n`; `data\drs_zones.ini` | M | `carmodel.lua:219-223` treats ground-height tables as 1 unless they never reach 1. F1 a525: front-wing multiplier 1.13 at 2 cm, rear diffuser 0.60 at 2 cm vs 1.00 at 10 cm. 78/203 cars have dynamic wing controllers, 26 have fins (not read), DRS wing is 16% of the a525 CdA. All the F1/ground-effect cars sit at the calibration cap or well above (section 4). |
| 8 | **Setup-aware inputs** | `ac.getSetupSpinners()` (value, min, max, step, displayMultiplier, units), `ac.getCarPhysics(0).gearRatios/finalRatio`, `ac.getCarMaxSpeedWithGear`, `car.differentialPower/Coast/Preload`, `car.awdFrontShare`; setup items `BRAKE_POWER_MULT`, `FINAL_GEAR_RATIO`, `GEAR_n`, `PRESSURE_xx`, `CAMBER_xx`, `ARB_*` | S-M | CarLine reads gear ratios from `drivetrain.ini` (`carmodel.lua:246-253`) while the setup can replace them with `.rto` sets (Z4 GT3: `[GEAR_n] RATIOS=1st.rto`, `[FINAL_GEAR_RATIO]`); `BRAKE_POWER_MULT` (80-100%) is never read. Only `WING_n` is read, as an integer whose unit is still unconfirmed (NOTAS.md "Pending"). |
| 9 | **What the tyre actually touches: surface grip, kerb/grass type, water** | `wheels[i].surfaceGrip/surfaceExtendedType/surfaceDirt/surfaceValidTrack/waterThickness`; `require('shared/sim/surfaces').raycastDetailed/propertyAccessor`; `surfaces.ini` (`FRICTION` 0.90-1.10 on asphalt, kerbs median 0.95, grass 0.60) | M | Surface `FRICTION` is ignored (only global `roadGrip`). `waterThickness` (m, per wheel) is the only candidate for local wetness (NOTAS says `rainWater` is one global number and the probe could not see puddles): learn it per track position over laps (inferred; whether it varies in space is unverified). |
| 10 | **Reference laps for validation and measured speeds** | `data\ideal_line.ai` (Speed/Gas/Brake recorded; 81 of 89 files usable), `ac.evaluateLapTime()`, `require('shared/sim/ghost')` (`getMetadata`, `getStateAndTransform`, `getTime`), `car.bestLapSplits`, `ac.onTrackPointCrossed` | S-M | A measured speed profile per track (Spa F1 2025: 45-299 km/h, 1.32 g peak lateral, braking on 15% of points) to compare with the model's `VP` offline; the ghost is the only car-specific measured line. Gives a way to tell model error from driver error. |

Next in line (not in the top 10, see catalog): ERS/KERS torque (21 cars), turbo lag, brake-disc temperature curves (40 cars), friction-circle coupling (`COMBINED_FACTOR`), slipstream-aware learning gate (`airDensity`), `resetCounter`/`collidedWith`/`isLapValid` as clean "do not learn" flags, `ac.getAssists()`.

---------------------------------------------------------------------------

## 2. Full catalog

"Used?" = yes / no / partly, with the first `file:line`. Line numbers are in `app\CarLine\` unless noted.

### 2a. Environment

| Source | Exact name | Type / units | Used? | What it would improve |
|---|---|---|---|---|
| ac.getSim() | `ambientTemperature`, `roadTemperature` | number, C | no | Tyre warm-up target and cooling; air density (6) |
| ac.getSim().weatherConditions (`ac.ConditionsSet`) | `temperatures.{ambient,road}` C, `wind.{direction deg, speedFrom, speedTo km/h}`, `humidity` 0..1, `pressure` Pa, `rainIntensity`, `rainWetness`, `rainWater`, `currentType/upcomingType` (`ac.WeatherType` 0..32), `transition` 0..1, `trackState.{sessionStart, sessionTransfer 0..100, randomness, lapGain}` | table | no (only the top-level `rain*` of `sim`) | Air density with real humidity/pressure; gust range; the dynamic-track parameters that make `roadGrip` evolve |
| ac.getSim() | `roadGrip` (0..1 "current track grip") | number | yes, `CarLine.lua:336` as a constant multiplier, rebuilt when it changes (`inputsKey`, `:353`) | Already live. `carline.log` shows 1.000 -> 0.938 -> 0.962 within sessions, so it is dynamic |
| ac.getSim() | `rainWater` | number 0..1 ("puddles") | yes, `:340`, `:1944` | Wet model, night shift |
| ac.getSim() | `rainWetness`, `rainIntensity` | number 0..1 | logging only (`:1200`, `:1719`, `ui/tabs.lua:257`) | Wetness rises fast, water slowly (SDK comment): a leading indicator of future water |
| ac.getAirPressure(pos) / getAirHumidity(pos) / getSoundSpeedMs() | | kPa / 0..1 / m/s | no | Air density |
| ac.getCarPhysics(0) (`ac.StateCarPhysics`) | `airDensity` | kg/m3, "affected by slip stream" | no | Density incl. drafting; drafting flag for learning (7, 10) |
| ac.getSim() / car | `baseAltitude` (m at Y=0), `car.altitude` (m) | m | no | Altitude; `engine.ini [ENGINE_DATA] ALTITUDE_SENSITIVITY` (a525 = 0.1) is the car's power sensitivity (unit not documented) |
| wind | `sim.windSpeedKmh`, `sim.windVelocityKmh` (vec2), `sim.windDirectionDeg`, `ac.getWindVelocity()` (vec3 m/s), `ac.getRealTrackHeadingAngle()` | km/h, deg | no | Per-point head/tail wind needs the track heading; track `ext_config.ini` has `[WIND]` only for flag animation (48 tracks have `[RAIN_FX]`, 29 `[WIND]`) |
| time | `sim.timeTotalSeconds`, `timeMultiplier`, `dayOfYear`, `ac.getSunPitchAngle()` | s, deg | yes, night detection (`:1941`, `:1949`) and log (`:1722`) | Not model-related |
| sky | `sim.skyColor`, `horizonColor`, `fogColor`, `lightColor`, `lightDirection` | rgb/vec3 | partly, only `skyColor` (`:1929`) | Night brightness only |
| weather type | `sim.weatherType`, `weatherSkyOcclusion` | enum | no | Alternative to inferring storms from sky luminance (`:1935-1947`) |
| RainFX racing line | `physics.exportRacingLineAsync(cb)` -> compressed blob; `extension\config\rain_fx.ini [RACING_LINE_DEV]` FADING_PERIOD=600 s, SPEED_THRESHOLD=10,90 km/h, BODY_RADIUS=0.6,1.2, BODY_MULT/WHEELS_MULT=0.01 | blob | no | Cars dry a line over the wet road (the section is marked hidden/dev). The blob format is undocumented; not usable directly |
| track rubber | `data\groove.ini` (89 tracks): `GROOVES_NUMBER`, `GROOVE_n {NAME, MIN, MAX, MULT}` | file | no | No Lua API exposes it (grep of the SDK for groove/rubber finds nothing); meaning of MIN/MAX/MULT not verified |
| track wetness materials | `ext_config.ini [RAIN_FX] PUDDLES_MATERIALS/MESHES, SOAKING_*, SMOOTH_*, ROUGH_*` (48 tracks) | mesh name lists | no | Which meshes collect puddles; visual list, only reachable via `ac.INIConfig.trackConfig()` (documented as slow) |
| grip per surface | `surfaces.ini [SURFACE_n]` `KEY, FRICTION, DAMPING, DIRT_ADDITIVE, IS_VALID_TRACK, IS_PITLANE, BLACK_FLAG_TIME, SIN_HEIGHT, SIN_LENGTH, VIBRATION_GAIN/LENGTH, WAV`; system defaults ROAD 1.0, GRASS 0.6 (dirt 1, sin bump 0.03/0.5), KERB 0.92, SAND 0.8 (damping 0.1) | file | partly: probe only (`:1175-1208`, off by default) | 131 track files: asphalt-like 0.90-1.10 (median 0.98), kerb-like 0.84-1.10 (median 0.95), grass 0.60-0.80; 148 surfaces with bump noise |
| per-wheel surface | `wheels[i].surfaceGrip`, `surfaceDamping`, `surfaceDirt`, `surfaceSectionIndex`, `surfaceOriginIndex`, `surfaceType`, `surfaceExtendedType` (Base, ExtraTurf, Grass, Gravel, Kerb, Old, Sand, Ice, Snow, Wall), `surfaceValidTrack`, `surfacePitlane` | per wheel | no (only the count `wheelsOutside`, `:421`) | Live per-tyre surface; kerbs and grass identified exactly; learn where the line may use kerbs |
| per-wheel water | `wheels[i].waterThickness` | m | no | See item 9 |

### 2b. Tyres

| Source | Exact name | Type / units | Used? | What it would improve |
|---|---|---|---|---|
| tyres.ini `[FRONT]/[REAR]` (+ `_n` per compound) | `DY_REF, DX_REF, FZ0, LS_EXPY, LS_EXPX`, `RADIUS`, `WIDTH` | numbers | yes, `carmodel.lua:92-112` | Base mu and load drop |
| tyres.ini | `DY_CURVE`, `DX_CURVE` (LUT of mu vs load N), `DCAMBER_LUT` (LUT grip vs camber deg), `COMBINED_FACTOR` | LUT / number | no | Item 5; 11 cars have the curves (the Aston GT3 evo included) |
| tyres.ini | `DCAMBER_0`, `DCAMBER_1`, `CAMBER_GAIN`, `FRICTION_LIMIT_ANGLE` (deg), `XMU`, `CX_MULT`, `SPEED_SENSITIVITY`, `FALLOFF_LEVEL`, `FALLOFF_SPEED`, `BRAKE_DX_MOD` | numbers | no | Camber loss formula from the file comment: `D = D*(1 - (camRad*DCAMBER_0 + camRad^2*DCAMBER_1))`; `FALLOFF_LEVEL` 0.85-0.88 is the sliding/peak ratio (relevant to what a slide costs) |
| tyres.ini `[THERMAL_*]` | `PERFORMANCE_CURVE` (LUT temperature C -> grip multiplier, peak = 1.0 in 203/203 cars), `SURFACE_TRANSFER, PATCH_TRANSFER, CORE_TRANSFER, FRICTION_K, ROLLING_K, COOL_FACTOR, GRAIN_*, BLISTER_*` | LUT | no (NOTAS "Pending") | Warm-up and cooling model; thermal sensitivity per compound |
| tyres.ini | `WEAR_CURVE` (LUT, x = virtual km (inferred), y = % grip; start 99.5-100, end 70-98 %, median 80 %) | LUT | no | Stint grip loss |
| tyres.ini | `PRESSURE_STATIC` (cold), `PRESSURE_IDEAL`, `PRESSURE_D_GAIN` (grip loss per psi), `PRESSURE_SPRING_GAIN`, `PRESSURE_RR_GAIN`; rare: `PRESSURE_TEMPERATURE_GAIN`, `CAMBER_TEMP_SPREAD_K`, `BLANKETS_TEMP`, `TEMPERATURE` (explosion) | numbers | partly: `PRESSURE_IDEAL` only, for aquaplaning (`carmodel.lua:170`) | Z4 GT3: cold 16 psi, ideal 26 psi, `D_GAIN` 0.005/psi; setup range 15-48 psi |
| tyres.ini | `ROLLING_RESISTANCE_0/1/SLIP`, `RELAXATION_LENGTH`, `FLEX` | numbers | no | Rolling resistance (section 4) |
| tyres.ini | wet-specific keys | none exist | n/a | Wet grip is not in car data: it is CSP-internal (verified: no WET/RAIN/WATER key in 203 cars' `tyres.ini`) |
| StateWheel | `tyreCoreTemperature`, `tyreInsideTemperature`, `tyreMiddleTemperature`, `tyreOutsideTemperature`, `tyreOptimumTemperature`, `temperatureMultiplier` | C | no | Thermal grip factor from the car's own curve |
| StateWheel | `tyrePressure` (dynamic), `tyreStaticPressure` | psi (inferred; unit not stated) | no | Pressure term, aquaplaning speed from real pressure |
| StateWheel | `tyreWear` (0..1), `tyreVirtualKM`, `tyreGrain`, `tyreBlister`, `tyreFlatSpot`, `tyreDirty` | numbers | no | Wear/damage grip loss |
| StateWheel | `load` (N; wrong for remote cars/replays), `loadK`, `slip`, `slipAngle` (deg), `slipRatio`, `ndSlip`, `speedDifference`, `camber` (deg), `toeIn`, `suspensionTravel`, `tyreLoadedRadius`, `dx`, `dy`, `fx`, `fy`, `mz`, `contactNormal`, `contactPoint` | per wheel | partly: `ndSlip` only (`:1295`, `:1645`) | Item 3: measured mu per wheel, camber actually achieved, load transfer measured instead of modelled |
| StateWheel | `brakeTemperature` (0 for most cars), `discTemperature`, `isBlown`, `isHot` | C | no | Brake fade; `brakes.ini [TEMPS_FRONT/REAR] PERF_CURVE` exists in 40 / 203 cars |
| StateCarPhysics.wheels[i] | `tyreCarcassTemperature` (custom-physics tyres only), `roadTemperature` (per wheel, shadow-aware), `discCoreTemperature`, `brakeTorque`, `driveTorque` | | no | Finer thermal state |
| compound | `car.compoundIndex`, `car:tyresName()`, `tyresLongName()`, `ac.getTyresName(car, idx)`, `ac.getTyresIndex`, `require('shared/sim/cars').getTyreType(car, set)` ('TREADED','RACING_TREADED','SEMISLICK','SLICK','RAIN','GRAVEL','ICE','VINTAGE_PERFORMANCE'), `car.isAIUsingRainTyres` | | partly: `compoundIndex` (`:329`); wet tyre is guessed from the name with `find('wet'/'rain'/'inter')` (`carmodel.lua:156-157`) | Structured tyre type instead of a name regex |
| tyre sets | `ac.onTyresSetChange(car, cb)`, `sim.tyreConsumptionRate` (0..1), `ac.getAssists().tyresWear` | | no (the model is rebuilt by polling `compoundIndex` every second) | Event instead of polling; wear multiplier |

### 2c. Car state

| Source | Exact name | Type / units | Used? | What it would improve |
|---|---|---|---|---|
| mass | `car.mass` (kg), `car.ballast`, `car.maxFuel`; car.ini `TOTALMASS`, `[FUEL] FUEL/MAX_FUEL/CONSUMPTION`, `fuel_cons.ini KM_PER_LITER` | | partly: `car.fuel` in 5 L steps, 0.75 kg/L (`CarLine.lua:330,358`, `carmodel.lua:143-145`) | `car.mass` would replace the density guess (whether it includes fuel is unverified). Lap burn is small: Z4 GT3 about 4 L per 7 km (0.2% of mass) |
| damage | `car.damage[0..4]` (0..max collision km/h), `suspensionDamage[0..3]` (0..1), `engineLifeLeft` (1000 new), `gearboxDamage` (0..1), `wheels[i].suspensionDamage` | | no | Mark the model invalid when the car is damaged |
| engine | `rpm`, `rpmLimiter`, `turboBoost`, `turboBoosts[0..7]`, `turboWastegates[0..7]`, `engineBrakeSettingsCount`, `currentEngineBrakeSetting`, `fuelMap`, `isEngineLimiterOn`, `waterTemperature`, `oilTemperature`, `drivetrainPower`, `drivetrainTorque` (W/Nm, physics-only) | | no (model uses `power.lut` and `engine.ini TURBO_n MAX_BOOST` sum, `carmodel.lua:255-261`) | Real boost (lag `LAG_UP/LAG_DN`, `GAMMA`, 166 cars have turbos), real engine power/torque instead of `DRIVE_EFF` |
| gearbox | `gear` (0 N, -1 R), `engagedGear`, `gearCount`, `ac.getCarGearLabel`, `ac.getCarPhysics(0).gearRatios[], finalRatio, gearRatio`, `ac.getCarMaxSpeedWithGear(car, gear)` (km/h) | | partly: `gear` at the corner's slowest point (`:1017`) | Real ratios under the current setup (item 8) |
| ERS / KERS | `kersPresent`, `kersCharge`, `kersInput`, `kersCurrentKJ`, `kersMaxKJ`, `kersLoad`, `kersCharging`, `mgukDelivery`, `mgukRecovery`, `mguhChargingBatteries`, `hasCockpitMGUHMode`; `ers.ini [KINETIC] TORQUE_CURVE` (a525: `kers_torque.lut` 182 Nm to 5,000 rpm, 66 Nm at 15,000), `MAX_KJ_PER_LAP` 4000, `DISCHARGE_TIME` | 21 cars have `ers.ini` | no | Extra drive torque the model lacks; the learned acceleration is capped at 1.15x the model (`:1747`) so it cannot make up an ERS-sized gap |
| DRS / P2P | `drsPresent`, `drsAvailable`, `drsActive`; `drs.ini` (17 cars) `[WING_n] EFFECT/MODE/ANGLE`; `data\drs_zones.ini [ZONE_n] DETECTION/START/END` (normalised, 108 tracks); `p2pStatus`, `p2pActivations`; `engine.ini [PUSH_TO_PASS]` | | no | a525: DRS wing (`WING_7`) is 0.55 of 6.79 ClA and 0.224 of 1.41 CdA (16%) from the files; with `EFFECT=0.0` open DRS would drop CdA by about 16% (inferred); top speed gain on the DRS straights |
| aero live | `aeroLiftFront`, `aeroLiftRear`, `aeroDrag` (coefficients), `rideHeight[0..1]` (m), `cgHeight` (m), `StateCarPhysics.wings[i].{cl (negative = downforce), cd, aoa, angle, yawAngle, groundHeight}` | | no (setup angle only: `ac.getSetupSpinnerValue('WING_n')`, `:347`) | Item 7; sample ClA/CdA vs speed from the game instead of summing wing tables |
| aero files | `aero.ini` `LUT_GH_CL/CD`, `YAW_CL_GAIN`, `ZONE_*`, `[DYNAMIC_CONTROLLER_n] WING, COMBINATOR (ADD/MULT), INPUT (SPEED_KMH 167x, GAS 37x, BRAKE 22x, STEER 16x, LATG 11x), LUT, FILTER, UP_LIMIT, DOWN_LIMIT` (78 cars), `[FIN_n]` (26 cars) | | partly: `CHORD, SPAN, ANGLE, LUT_AOA_*, CL_GAIN, CD_GAIN, POSITION` (`carmodel.lua:209-231`); ground-height LUT approximated; controllers and fins ignored | Z4 GT3: diffuser `+12 deg` under 50 km/h, 0 above 80 (small); active-aero cars lose more |
| electronics | `absMode`, `absModes`, `tractionControlMode`, `tractionControlModes`, `tractionControl2`, `absInAction`, `tractionControlInAction`, `speedLimiterInAction`; `electronics.ini [ABS/TRACTION_CONTROL] SLIP_RATIO_LIMIT, PRESENT, RATE_HZ, MIN_SPEED_KMH`; `ac.getAssists()` {abs, tractionControl 'off/factory/on', stability, damageRate, fuelRate, tyresWear, slipstream, idealLine,...} | | partly: `absMode` (`:333`), ABS `PRESENT` from file | `absInAction`/`tractionControlInAction` are direct "at the limit" signals for calibrating braking/traction |
| brakes | `brakeBias` (used, `:331`), `brakesBiasLimitDown/Up/Step`; `brakes.ini MAX_TORQUE, FRONT_SHARE, [TEMPS_*]`; setup `BRAKE_POWER_MULT` (80-100) | | partly | `BRAKE_POWER_MULT` and fade not read |
| differential / AWD | `differentialPower`, `differentialCoast`, `differentialPreload`, `awdFrontShare`, `awdCenterLock`; `drivetrain.ini [DIFFERENTIAL]`, `[AWD]`, `[AWD2]` | | no | Corner-exit traction; the model has no diff, no yaw balance |
| setup | `ac.getSetupSpinners()` (name, label, min, max, step, value, displayMultiplier, units, itemValues, readOnly), `ac.getSetupSpinnerValue(id, fallback)`, `ac.INIConfig.currentSetup()`, `ac.stringifyCurrentSetup()`, `ac.onSetupFile(cb)`, `ac.isSetupAvailableToEdit()`, `ac.getCarSetupState()` | | partly: `getSetupSpinnerValue('WING_0..12')` | Real-unit setup values (spinners expose `displayMultiplier`/`itemValues`); camber, pressures, ARB, springs, diff |
| suspension files | `suspensions.ini`: `CG_LOCATION, WHEELBASE, TRACK, BASEY, STATIC_CAMBER, SPRING_RATE, [ARB] FRONT/REAR, BUMPSTOP_*, DAMP_*, [HEAVE_*]` | | partly: `CG_LOCATION, WHEELBASE, TRACK, BASEY` (`carmodel.lua:195-203`) | Roll-stiffness distribution (springs+ARB) sets the real front/rear load transfer split; the model splits by weight distribution (`carmodel.lua:285-286`) |
| other | `steerLock`, `steer` (deg), `clutch`, `handbrake`, `fuelPerLap`, `speedLimiter`, `isLapValid`, `lapCutsCount` | | no (gas/brake/gear used) | Validity filtering |

### 2d. Track geometry and files

| Source | Exact name | Type / units | Used? | What it would improve |
|---|---|---|---|---|
| AI spline | `ac.trackProgressToWorldCoordinate(p, linear?)` | vec3 | yes, `:1113-1126` | |
| AI spline | `ac.worldCoordinateToTrackProgress(pos)`, `ac.worldCoordinateToTrack(pos)` (X = normalised lateral -1..1, Y = height above track, Z = progress), `ac.trackCoordinateToWorld`, `ac.hasTrackSpline()` | | no | Lateral offset and height of the car in one call (CarLine computes it by hand at `:1289-1290`) |
| edges | `ac.getTrackAISplineSides(p)` -> vec2 (m to left / right boundary) | | yes, `:1340` | |
| ground | `physics.raycastTrack(pos, dir, length, point?, normal?, includeNoise?, backfaceCulling?)` -> distance or -1 | | partly: distance only (`:1080,1127,1151,1390`) | Normal out-param = banking in one ray; `includeNoise` = bump height from `SIN_HEIGHT` surfaces. SDK: "smaller rays are faster", straight-down slightly faster; no numbers given |
| surface probe | `require('shared/sim/surfaces').raycastDetailed(pos, dir, len, includeNoise, backfaceCulling, wallsMode)` -> {pos, normal, distance, surface{type, key, section, dirtAdditive, grip, damping, isValid, isPitline, blackFlagTime, sinHeight, sinLength, vibrationGain, vibrationLength, wearMultiplier}}; `raycastTypeID`; `propertyAccessor(wheel, key, default)` | | partly: probe, off by default (`:1190`) | Kerb/grass extents and per-point surface grip at load time. Doc says "slow but informative"; no timings |
| turn | `ac.getTrackUpcomingTurn(car)` -> vec2 (distance m, angle deg) | | no | Game's own next-corner estimate |
| sectors | `sim.lapSplits` (normalised), `ac.getTrackSectorName(p)`; `data\sections.ini [SECTION_n] IN/OUT/TEXT` (78 tracks, named corners) | | partly: `lapSplits` (`:801`) | Corner names on HUD/table |
| track | `sim.trackLengthM`, `sim.isTrackOpen`, `ac.getTrackCoordinatesDeg`, `ac.getTrackID/Layout/FullID/Name` | | yes: length (`:1111`), id/layout (`:1588-1589`) | |
| pit | `ai\pit_lane.ai` (same format, 131 files), `sim.speedLimitKmh`, `car.isInPitlane`, `isInPit` | | partly: pit flags (`:967`) | Pit-lane line |
| fast_lane.ai | see appendix A | file | no (only through the 2 API calls above) | Grade, normal, forward vector, radius, left/right, AI speed/gas/brake, camber |
| ideal_line.ai | `data\ideal_line.ai` (89 tracks; version 7 in 83, versions 2/3/6 in 6; 81 have real brake/gas, mean speed above 35 m/s) | file, same layout | no | Item 10 |
| ai hints | `data\ai_hints.ini [HINT_n] START/END/VALUE` (62 tracks, 210 hints, median 0.90, 75 above 1, 131 below 1); Spa Eau Rouge 1.1, Nordschleife Karussell 0.8 | file | no | The track makers' own per-zone speed correction to the AI. Corners where radius alone misjudges speed (compressions, banking); a cheap sanity check for items 1-2 (meaning inferred) |
| corners | `data\ai_corners.ini_` (disabled by the underscore) `[CORNER_n] IN/APEX/OUT` (point indices) | file | no | CarLine detects corners itself |
| payload | `ai\fast_lane_payloads.bin` (zlib; Spa F1 2025: 4,470 points x 21 floats) | file | no | 17 of 21 columns repeat the `.ai` extras; columns 17 and 18 (0..500, capped) and 20 are unknown |
| ui | `ui\ui_track.json` (`length`, `width`, `pitboxes`, `run`, `geotags`) | json | no | Nominal width (Spa F1: "15") |
| drs | `data\drs_zones.ini` | file | no | see 2c |
| files via Lua | `ac.getTrackDataFilename(name)`, `ac.INIConfig.trackData(name)`, `ac.getFolder(ac.FolderID.ContentTracks)`, `ac.decompress`, `require('shared/utils/binary')` (`readData` with `:float()/:int32()`) | | no | Binary `.ai` parsing and `.bin` decompression are possible from an app (I/O access is assumed for `apps/lua`; CarLine already writes files) |

### 2e. Other cars, ghost, replays

| Source | Exact name | Type / units | Used? | What it would improve |
|---|---|---|---|---|
| sim | `carsCount`, `connectedCars`, `closelyFocusedCar` | | partly: `carsCount` (`:925`) | |
| other cars | `ac.getCar(i)`: `position`, `velocity`, `splinePosition`, `isAIControlled`, `aiLevel`, `aiAggression`, `isRemote`, `isConnected` (used), `isInPitlane` (used), `isInPit` (used), `isLapValid`, `racePosition`; `ac.iterateCars.ordered()`, `ac.getGapBetweenCars(a, b)` (s) | | partly: flags only (`:930`) | `othersOnTrack` (`:920`) blocks speed learning if any other car is on track, however far. Distance-based gating or `airDensity`-based slipstream detection would keep learning alive |
| collisions | `car.collidedWith`, `collisionDepth`, `justJumped`, `resetCounter`, `ac.onCarCollision`, `ac.onCarJumped` | | no | Cleaner "do not learn" flags than the speed-jump heuristic (`:1739`) |
| ghost | `shared/sim/ghost`: `getMetadata()` -> {track, trackLayout, car, laptimeMs, temperature, wind, weather, tyres, roadGrip, setup, helpers}; `getStateAndTransform()` -> opacity, mat4x4; `getTime()`, `getAdvantageMs()`, `getCurrentFilename()`, `onNewRecord(cb)` | | no | Ghost track/speed can only be sampled frame by frame while it plays (no API returns the whole record) |
| ac.evaluateLapTime() | {lapTimeMs, sectorTimesMs}, "AC function used by Time Attack", needs `ideal_line.ai` | | no | A game-side lap time for the current car over the ideal line to compare with `St.aiLapT`; how it computes is unverified |
| lap events | `ac.onLapCompleted(car, cb(carIndex, lapTime, valid, cuts, lapsCount, splits, lineCrossTime))`, `ac.onTrackPointCrossed(car, progress, cb(car, timeMs))` (physics-thread precision, SDK says within 3 ms) | | no (polls `lapCount`, `:1268`) | Exact sector/lap timing, validity per lap |
| replay | `ac.onReplay`, `ac.ReplayStream(layout, cb, frameDivisor)`, `ac.writeReplayBlob/readReplayBlob`, `sim.isReplayActive` | | no | Store learning data inside replays; not needed for the line |

### 2f. Telemetry and learning (per-frame car data)

| Source | Exact name | Type / units | Used? | What it would improve |
|---|---|---|---|---|
| g-forces | `car.acceleration` (vec3, "G-forces, X sideways, Z forwards") | G | yes, `acc.x*G` (`:427`, `:1283`, `:1653`) | |
| velocity | `car.velocity` (world m/s), `localVelocity`, `angularVelocity`, `localAngularVelocity`, `compass` | | partly: world `velocity`/`look` for slide angle (`:1658`) | Yaw rate x speed gives a second lateral-acceleration estimate; body slip from `localVelocity` |
| pedals | `gas`, `brake` (used `:1736`), `clutch`, `steer` (deg), `handbrake` | | partly | Steering angle: understeer/oversteer detection against the neutral-steer model |
| speed | `speedKmh` (used `:1732`), `speedMs`, `poweredWheelsSpeed`, `drivetrainSpeed` | | partly | Wheel slip from `poweredWheelsSpeed` vs `speedKmh` |
| wheels | `wheels[i].load, fx, fy, slipAngle, slipRatio, ndSlip, dx, dy, camber, suspensionTravel` | | partly (`ndSlip`) | Item 3: sum of `fy` / mass = lateral capacity actually used; `ndSlip` close to 1 marks the peak |
| off track | `wheelsOutside` (count, used `:421,1018,1281,1651`), `wheels[i].surfaceValidTrack` | | partly | Which wheel |
| laps | `lapTimeMs`, `extrapolatedLapTimeMs`, `previousLapTimeMs` (used `:1271`, `ui/tabs.lua:138`), `bestLapTimeMs` (used `:1769`), `lapCount` (used `:1268`), `currentSplits/lastSplits/bestSplits` (used `ui/tabs.lua:131-133`), `bestLapSplits`, `currentSector`, `performanceMeter` (s vs best), `performanceMeterSpeedDifferenceMs`, `estimatedLapTimeMs`, `isLapValid`, `lapCutsCount`, `bestLapFromGhost` | | partly | `performanceMeter` = the game's delta; `bestLapSplits` = the sector times of the best lap itself |
| physics rate | `physics.startPhysicsWorker(script, data, cb)`: Lua at 333 Hz, "very limited physics API" | | no | Only if 60 Hz frame sampling proves too coarse; slow code hurts physics (SDK warning) |
| Motec | `require('shared/sim/motec').TelemetryCollector(carIndex)` (custom-physics cars only) | | no | Not applicable to most cars |

### 2g. CPhys and shared memory

| Source | What it is | Reachable from a Lua app? | Notes |
|---|---|---|---|
| CPhys car scripts (`ac_car_cphys`) | `ac.StateCphysCar` (`gForces`, `airDensity` kg/m3, `ambientTemperature`, `engineTorque`, `fuelConsumption`, `antirollBarFront/Rear`, `damageLevel[]`, `controllerInputs[256]`) and `ac.StateCphysWheel` (`coreTemperature`, `dynamicPressure`, `staticPressure`, `inflation`, `abs`, `depth`, `ndSlip`, `load`, `fx`, `fy`, `mz`, `dx`, `dy`, `surfaceGrip`, `damperSpeed`), `ac.getSetupValue(id)` | no: car scripts only (car `.ini`/extension config). An app reads the graphics-rate mirror: `ac.getCar(0)`, `ac.getCarPhysics(0)` (gearRatios, wings, airDensity, per-wheel temperatures) | The app-side classes already carry almost every field above; CPhys adds nothing an app cannot get, except physics-rate sampling |
| `StateCarPhysics.scriptControllerInputs[256]` | values a car's physics script publishes (`controllerInputs` as `SCRIPT_n`) | yes, if the car ships a script | Only cars with such scripts (unverified which) |
| `ac.readMemoryMappedFile(name, layout, persist)` | generic shared-memory reader; the stock `acpmf_*` pages are not described in this SDK | yes, read-only | Gives nothing beyond `ac.getCar` as far as the stock pages are known (inferred); the layouts could not be verified here |
| `ac.connect(layout, keepLive, namespace)`, `ac.store/ac.load`, `ac.broadcastSharedEvent/onSharedEvent` | exchange between scripts | yes | CarLine already uses shared events for worker progress (`lineworker.lua:12`) |
| Python functions (`extension\internal\python\functions.txt`: `ext_getTyreTempI/M/O`, `ext_getCGHeight`, `ext_getTireIdealPressure`, `ext_rainParams`, ...) | Python-app API | not from Lua | Names confirm the same data exists; no Lua equivalent beyond the fields already listed |

### 2h. Other things a line / driving-aid app could use

| Source | Exact name | Notes |
|---|---|---|
| `ac.getCarOptimalBrakingAmount(car)` | "estimate of optimal braking amount based on current grip level", -1 if unavailable | A game-side brake-pedal target to compare with the model's braking; unit/range unverified |
| `ac.getCarMaxSpeedWithGear(car, gear)` | km/h per gear, -1 if unknown | Cross-check of gear ratios and top speed (`m.vTop`, shown as 293 km/h for the a525) |
| `sim.raceFlagType`, `raceFlagCause`, `ac.onSessionStart`, `ac.getSession(i)` (type, laps, leaderboard) | session awareness | Practice vs race (fuel, wear); yellow flags |
| `sim.allowedTyresOut`, `isLapValid`, `lapCutsCount` | cut/valid rules | Edge margin policy when track limits are enforced |
| `sim.mechanicalDamageRate`, `tyreConsumptionRate`, `fuelConsumptionRate` (0..1 each, as documented) | rates | Scale wear/fuel models |
| `ac.setTrackCondition(key, value)` / `ac.TrackCondition(expr)` | CSP track conditions (visual) | Not physics |
| `physics.setGripDecrease`, `setAirDensityMultiplier`, ... | write access; invalidate laps | Never use from CarLine |

---------------------------------------------------------------------------

## 3. Claims that could NOT be verified (and why)

| Claim | Status | Why |
|---|---|---|
| `wheel.dy` / `dx` are the live friction coefficients | inferred | SDK lists `dx`, `dy` as bare `number` with no description (`lib.lua:4895-4896`); the name matches AC's tyre model |
| `wheel.fx` / `fy` units (N) and sign | inferred | Described only in the CPhys class ("Force along / across car tyre"), no unit; the app class has no description |
| `wheel.waterThickness` varies in space (local puddles) | unverified | SDK: "Water thickness in meters". Whether it samples the puddle map under the tyre or the global `rainWater` could only be settled in the game |
| `wheel.surfaceGrip` = `FRICTION` x `roadGrip` or `FRICTION` alone | unverified | Only "Grip of the surface below the wheel" |
| `tyrePressure` unit is psi | inferred | Not stated; `tyres.ini` is in psi |
| How `PERFORMANCE_CURVE` / `WEAR_CURVE` combine with `DY_REF` (multiplicative; wear x axis = virtual km) | inferred | Tyre model is closed; only the LUT contents and "temperature/grip relation" comment are verifiable |
| CSP uses `DY_CURVE` instead of `DY_REF`+`LS_EXPY` when both exist | inferred | `DY0=DY1=0` and a curve file suggest it; not stated in any file |
| Camber formula sign convention (`DCAMBER_0/1`) | unverified | With the typical `DCAMBER_1 = -13` the loss formula in the file comment returns to zero loss near 7 deg; sign of camber (inside/outside) not defined |
| AI-file `Camber` field meaning and sign | unverified | Magnitude 0.03-0.31; correlation with the file's own normal projected on the side axis is only -0.11 (Spa), 0.14 (Nordschleife), 0.37 (Imola), and its sign does not follow the turn direction (22-70% positive-into-turn). Not safe to use without a raycast check |
| `fast_lane.ai` `Tag` | unknown | 0 in 129 of 130 files |
| `fast_lane_payloads.bin` columns 17, 18, 20 | unknown | 0..500 (capped) x2 and a small signed value |
| `ideal_line.ai` header `LapTime`/`SampleCount` | partly | Non-zero only in some v7 files (Spa root: 141,969 ms, 1,420 samples); zero in the F1 2025 layouts. Versions 2/3/6 (6 files, e.g. Imola) use a different layout the CM loader rejects |
| Spa `ideal_line.ai` lateral g values of up to +-9 g | noise | Spa root layout `ObsoleteLatG` +-9; only radius-derived g (max 1.32) is used above |
| `drs.ini EFFECT=0.0` means the flap's lift/drag go to zero when DRS opens | inferred | No documentation read; the 16% CdA figure depends on it |
| ERS adds the `kers_torque.lut` torque at the wheels during the stated discharge time | inferred | Behaviour of `MAX_KJ_PER_LAP`, `DISCHARGE_TIME`, the controller maps not documented |
| `ALTITUDE_SENSITIVITY` unit/effect | unknown | 0.1 for the a525, no description in the files |
| Rolling-resistance formula `4*(RR0 + RR1*v^2)` N | inferred | From the comments in `tyres.ini`; the slip term (`ROLLING_RESISTANCE_SLIP`) is left out |
| Cost of `raycastTrack` / `raycastDetailed` | unverified | The SDK gives only qualitative notes; no timings were taken (the game was not run) |
| `car.mass` includes fuel; fuel density | unverified | `mass` documented only as "Car mass in kg" |
| `ac.getCarOptimalBrakingAmount` / `ac.evaluateLapTime` internals | unknown | Only their one-line docs |
| Whether `apps/lua` apps may read arbitrary game folders and binary files | partly | CarLine already uses `io.load/io.save/io.open` in its own folder; reading `content\tracks\...\*.ai` was not tested (the SDK says only "not available to scripts without I/O access") |
| Standard AC shared-memory pages (`acpmf_physics` etc.) | unverified | No layout in this SDK; `ac.readMemoryMappedFile` is generic |
| RainFX racing-line state is active in the default config | unverified | The `[RACING_LINE_DEV]` section of `rain_fx.ini` is marked hidden; there is no readable per-position API (only an opaque blob) |
| `ac.worldCoordinateToTrack` X is normalised by the AI-spline sides | inferred | Doc says "0 right in the middle, -1 left side, 1 right side" |
| Air density numbers (1.06-1.29 kg/m3) | computed | From p/(R T) with assumed 35 C/95 kPa to 0 C/101.3 kPa; the game's own formula is not in the files |

---------------------------------------------------------------------------

## 4. What the current code assumes or ignores that the data contradicts

### 4.1 Constants (`carmodel.lua:24-27`)

| Constant | What the data says |
|---|---|
| `LAT_EFF = 0.92` (`:24`, used `:288`) | Real calibration results, `...\apps\lua\CarLine\calib_*.txt` (21 cars): lateral ratio median **x1.177**, mean 1.178, min 1.030, max 1.300; 18 of 21 above 1.05; **3 at the 1.30 cap** (`CAL_MAX`, `CarLine.lua:306`: Aston GT3 evo, F1 RB21B, Tatuus FA1). So the effective factor is about 0.92 x 1.18 = 1.08: the model is low for most cars, by up to 30%+ for aero cars. Caveat: `SEEN_LAT` keeps the highest filtered value per 10 km/h bin (`:431`), a max statistic that biases the ratio up; and the 11 modern GT3-type cars have `DY_CURVE` mu 5-22% *below* the model's power law at typical loads (item 5), so the true gap in other terms is larger than the net ratio. The errors cancel, which hides which term is wrong. |
| `BRAKE_EFF = 0.95` (`:25`, used `:309`, `:340`) | Brake calibration median **x1.010**, 8 of 21 exactly 1.000; mean 1.076 pulled by 2 cars at the cap (F1 RB21B, Tatuus FA1) and the Aston at 1.26. Braking is mostly tyre-limited, so the constant is about right except for downforce cars (again the aero terms). |
| `DRIVE_EFF = 0.90` (`:26`, used `:324`) | No efficiency or loss key exists in any `drivetrain.ini` / `engine.ini` of the 203 cars (key census): the number has no data source. Learned acceleration (`ACCL`, `CarLine.lua:1736-1751`) is clamped to 1.15 x `model.accel` (`:1747`): ERS cars (21), which the model gives no electric torque, cannot be learned past +15%. |
| `ROLLING = 0.012` (`:27`, used `:309`, `:340`) | The cars' own `ROLLING_RESISTANCE_0/1`: Z4 GT3 4 x (10 + 0.000215 v^2) = 40-46 N (0.0031-0.0035 of weight), a525 25-38 N (0.0028-0.0042), Aston GT3 evo 27-41 N (0.0020-0.0030), Miata 37-61 N. The constant gives 108-162 N: about 3.5x too large (formula inferred, slip term omitted). Effect: about 0.1 m/s2 of deceleration and some kW at top speed; small next to the other errors. |

### 4.2 Structural assumptions

| Assumption (code) | Data |
|---|---|
| **Flat track.** Speed limits depend on speed only: `latAcc/brakeAcc/accelAt` (`CarLine.lua:154-173`), `cornerSpeed` (`:176`), `profileInto` (`:193-219`); `lineopt.lua:46-113` is purely 2D (x, z) and its tables are `lat/brk/acc` by speed. | `fast_lane.ai` `Grade` (verified: matches dy/ds, ratio 0.9997, r = 0.996). |g| over 3%: Spa 60%, Nordschleife 65%, Imola 30%, Red Bull Ring 49%, Laguna Seca 49%, Bahrain 13%, Monza 0%. Max grade: Spa 0.159, Nordschleife 0.161, Laguna Seca 0.258. Longitudinal term `g*grade` up to 1.6 m/s2 (Spa) and 2.5 m/s2 (Laguna) against 5-15 m/s2 of car braking. Normal-load change from vertical curvature (`v^2 * d(grade)/ds / g`, 7-point smoothed AI heights, at 180 km/h): Spa -0.91 to +1.31 g, Nordschleife -1.24 to +1.46 g, Imola -0.57 to +0.95 g, Laguna up to +-2.6 g (upper bound; the car is slow there). |
| **No banking in the speed model.** `PAL.gradX/gradZ` and `SY[i]` (`:1155-1168`, `:131-139`) are used for drawing only. | Spa AI-file `Camber` up to 0.096 (5.5 deg), Nordschleife 0.307 (17.9 deg); half of Spa's points above 2 deg. See section 3 on the field's reliability. |
| **No friction circle.** Brake, lateral and drive limits are independent tables (`profileInto`: braking sweep and acceleration sweep over a corner-speed cap, `CarLine.lua:193-219`). | `tyres.ini COMBINED_FACTOR` (16 cars, e.g. 2.23 on the Aston GT3 evo), `XMU`, `FRICTION_LIMIT_ANGLE`, `FALLOFF_*`. Trail-braking and traction-limited exits are modelled by a single "min" per point, and the code treats a point's lateral and longitudinal budget as separate. |
| **Constant air density 1.225** (`carmodel.lua:234`; never passed in `liveInputs` `CarLine.lua:327-351`) | Item 6: 1.06-1.29 kg/m3 realistic; `engine.ini ALTITUDE_SENSITIVITY`, `car.altitude`. |
| **No tyre temperature, wear or pressure** (`carmodel.lua:92-112`; NOTAS "Pending") | `PERFORMANCE_CURVE`: peak 1.0 in 203/203 cars; at 20 C min 0.80, p10 0.80, median 0.92, p90 0.97; at 40 C median 0.95 (p10 0.88); 60 C median 0.98; 100 C 0.98 (min 0.94); 120 C median 0.96 (min 0.92). Z4 GT3 medium slick: 0.80 at 20 C, 0.88 at 40, 0.95 at 60, 1.0 at 80, 0.985 at 100, 0.96 at 120. F1 a525 soft: 0.88/0.90/0.98/1.0. `WEAR_CURVE` end value median 80% (min 70, max 98) at about 27.5 virtual km (a525 soft 78% at 12.7). Pressure: Z4 GT3 cold 16 psi vs ideal 26 psi, 0.5% per psi. Calibration is up-only (`:395-414`), so after warm-up and wear the model stays too high and only per-corner learning pulls it down. |
| **Tyre load sensitivity from `DY_REF` power law** (`carmodel.lua:99-103`) | Aston GT3 evo (user's test car): `DY_CURVE` vs power law, front: 1,500 N 1.72 vs 2.20 (0.78x); 2,500 N 1.65 vs 1.91 (0.87x); 3,500 N 1.58 vs 1.73 (0.91x); 5,000 N 1.49 vs 1.57 (0.95x); 7,000 N 1.39 vs 1.43 (0.97x). Rear within 0.3%. `DCAMBER_LUT` (cmbr.lut): 1.04 at -4 deg camber, 1.00 at 0, 0.97 at +2. |
| **Camber, toe, ARB, springs ignored; load transfer split by weight distribution** (`carmodel.lua:285-286`) | `suspensions.ini` STATIC_CAMBER (a525: -3.0 / -2.0), `[ARB] FRONT 64000 / REAR 15000`, springs 40000 / 30000 (a525); `wheels[i].camber` live. |
| **Static aero, ground effect approximated as 1** (`carmodel.lua:219-223`; `LUT_GH_CL` peak used only if below 1) | a525: front wing 1.13 at 2 cm, 1.12 at 4 cm, 1.02 at 6 cm, 0.97 at 10 cm; rear diffuser 0.60 at 2 cm, 0.94 at 4 cm, 1.00 at 10 cm. 292 of 796 wings (37%) have a non-trivial ground-height CL table; 78 cars have dynamic controllers; 26 cars have fins. |
| **DRS not modelled** | a525 `WING_7` (DRS): ClA 0.55 and CdA 0.224 of totals 6.79 / 1.41 (CdA -16% if its effect goes to 0, inferred); `data\drs_zones.ini` for 108 tracks. |
| **Gear ratios from `drivetrain.ini`** (`carmodel.lua:246-253`) | Setup can substitute ratios (`[GEAR_n] RATIOS=*.rto`, `[FINAL_GEAR_RATIO]` in Z4 GT3 `setup.ini`); `ac.getCarPhysics(0).gearRatios` gives the live ones. |
| **Braking: no engine braking, no brake fade, brake power setup ignored** (`carmodel.lua:237-243, 293-312`) | `engine.ini [COAST_*]` (a525 coast 120 Nm at 11,500 rpm), `brakes.ini [TEMPS_*]` (40 cars), setup `BRAKE_POWER_MULT` 80-100. |
| **Mass = TOTALMASS + fuel x 0.75 kg/L, rebuilt in 5 L steps** (`carmodel.lua:143-145`, `CarLine.lua:358`) | Per-lap burn is small (a525 2.25 km/L, 7 km = 3.1 L = 2.3 kg = 0.25%; Z4 GT3 1.77 km/L = 4 L = 3 kg = 0.2%), so the step (up to 2.5 L = about 1.9 kg) is fine for racing; matters for multi-lap fuel loads. `car.mass` would settle the density guess. |
| **Surface grip = one global `roadGrip`** (`CarLine.lua:336`) | `surfaces.ini FRICTION` 0.90-1.10 on asphalt (median 0.98), kerbs median 0.95, grass 0.60; Spa F1 files have asphalt variants 0.96-0.98 and kerbs 0.94; `wheels[i].surfaceGrip` per tyre. |
| **Edges from `ac.getTrackAISplineSides`, capped at 15 m** (`CarLine.lua:1373-1374`); kerbs and run-off not distinguished | `surfaces.ini` kerb/valid flags (`IS_VALID_TRACK`), `raycastDetailed` types; widths in the AI files: Spa F1 p5/p50/p95 = 9.7 / 10.4 / 15.3 m, Nordschleife 7.7 / 8.1 / 11.9 m (min 5.0 m). |
| **Wet: single global `rainWater`, aquaplaning from `PRESSURE_IDEAL`** (`carmodel.lua:170-175`, `CarLine.lua:340`) | `wheels[i].waterThickness` (m), `tyrePressure` live; no wet keys in car files (wet behaviour is CSP-internal). |
| **Traffic gate: any other car on track blocks speed learning** (`CarLine.lua:920-936`, `:983`) | Positions, `airDensity` (slipstream), `getGapBetweenCars` allow a distance/draft-based gate. |
| **Wet tyre detection by name regex** (`carmodel.lua:156-157`) | `shared/sim/cars.getTyreType` returns 'RAIN', 'SLICK', ... |
| **`liveInputs` polls 13 setup ids as integers** (`CarLine.lua:346-349`) | `ac.getSetupSpinners()` gives value, `displayMultiplier`, `units`, `itemValues`; the unit question is still open in NOTAS.md. |

### 4.3 What the AI file's own speeds are not

`fast_lane.ai` `Speed` (AI target speed): Spa F1 2025 8.8-51.8 m/s, mean 28.75; Monza mean 17.6 m/s; implied lateral g at Monza corners median 0.12 (v^2/(R g)). It is a conservative AI baseline, not a limit: do not use it as one. `ideal_line.ai` is the driven reference (Spa F1 2025: 45-299 km/h, mean 170, braking on 15% of points, lateral g median 0.66 / p90 1.00 / max 1.32).

---------------------------------------------------------------------------

## Appendix A. `fast_lane.ai` layout (decoded and checked against 131 files)

Format version 7 (CM loader `AcTools\AiFile\AiSpline.cs`, `AiPoint.cs`, `AiPointExtra.cs`). All little-endian.

| Part | Content |
|---|---|
| Header | int32 version (7), int32 point count N, int32 `LapTime` (0 in fast lane), int32 `SampleCount` (0) |
| N x 20 bytes | float x, y, z, float cumulative length, int32 id (0..N-1) |
| int32 count + N x 72 bytes | 18-float extra record per point (below) |
| rest | int32 flag (1 = grid present) + spatial grid (about 2.3 MB at Spa), not decoded here |

Extra record (index = the 0-based position in the 18 floats):

| i | Name (AcTools) | Check (verified) |
|---|---|---|
| 0 | `Speed` m/s | AI target speed; Spa 8.8-51.8; not a limit (4.4) |
| 1 | `Gas` 0..1 | AI throttle |
| 2 | `Brake` 0..1 | AI brake (non-zero on 3.4% of Spa points) |
| 3 | `ObsoleteLatG` | = `Direction * Speed^2 / (Radius * 9.81)`, r = 0.990 |
| 4 | `Radius` m | = 1 / curvature of the point path, median ratio 0.998, r = 0.990; 1e5-1e8 on straights |
| 5 | `SideLeft` m | distance to the left boundary (same as `ac.getTrackAISplineSides().x`, per the SDK) |
| 6 | `SideRight` m | idem, right |
| 7 | `Camber` | unreliable relation to the normal (section 3) |
| 8 | `Direction` | turn direction, +-1; correlates 1.00 with the sign of curvature (left/right not determined) |
| 9-11 | `Normal` | unit road normal; ny 0.948-1.000 at Spa |
| 12 | `Length` | segment length (1.53 m median = point spacing) |
| 13-15 | `ForwardVector` | unit tangent; [14] is sin of the slope |
| 16 | `Tag` | 0 in 129 / 130 files |
| 17 | `Grade` | = dy/ds (ratio 0.9997, r = 0.996); |grade| max 0.16 (Spa), 0.258 (Laguna) |

`ideal_line.ai` uses the same layout (83 of 89 are version 7; Spa F1: `Speed` 12.6-83.2 m/s, `Gas`, `Brake` 0..1 real driver data); `pit_lane.ai` too (extras without radius/camber/grade). `fast_lane_payloads.bin` = zlib of [int N][N x 21 floats]: columns 0-15 repeat the extras (reordered), 17-18 (0..500) and 20 unknown.

## Appendix B. Tyre census (203 cars, default compound)

- `PERFORMANCE_CURVE` present in 203/203, peak 1.0 in 203/203; grip multiplier at 20 / 40 / 60 / 80 / 100 / 120 C, median (min): 0.92 (0.80) / 0.95 (0.85) / 0.98 (0.94) / 1.00 (0.98) / 0.98 (0.94) / 0.96 (0.92).
- `WEAR_CURVE` in 203/203; first value about 100%, last median 80% (70-98%).
- `DY_REF` in 203/203 (no old DY0/DY1-only tyres); extended keys: `DY_CURVE` + `DX_CURVE` 11 cars, `DCAMBER_LUT` 10, `COMBINED_FACTOR` 16, `PRESSURE_TEMPERATURE_GAIN` 11, `CAMBER_TEMP_SPREAD_K` 11.
- Compound names with wet/rain/inter: 'Wet' x20, 'Intermediate' x20.
- Other data census: `ers.ini` 21 cars, `drs.ini` 17, `brakes.ini [TEMPS_*]` 40, turbos 166, `[DYNAMIC_CONTROLLER_n]` 78, `[FIN_n]` 26, `ai_hints.ini` 62 tracks, `groove.ini` 89, `sections.ini` 78, `drs_zones.ini` 108, `ideal_line.ai` 89.

## Appendix C. Reproduce

- Car file: `tools\bin\CarModelTester.exe app\CarLine "C:\Program Files (x86)\Steam\steamapps\common\assettocorsa\content\cars" raw <carId> <file>` (works for `.ini` and `.lut`).
- `.ai` decode: 4 x int32 header, N x (4 float + int32), int32 count, N x 18 float (Appendix A).
- Calibration ratios: `...\assettocorsa\apps\lua\CarLine\calib_<car>.txt` = `lateral;braking`.
