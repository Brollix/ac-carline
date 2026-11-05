# CarLine: racing line calculada con los datos del auto

App Lua de CSP para Assetto Corsa: racing line calculada con los datos del auto.

## Estructura

- `app\CarLine\` → la app tal cual va al juego.
  - `CarLine.lua`: la app.
  - `carmodel.lua`: el modelo del auto. Lee `tyres.ini`, `aero.ini`, `brakes.ini`, `electronics.ini`, `car.ini`, `suspensions.ini`, `drivetrain.ini`, `engine.ini` y `power.lut` (de `data.acd` o de la carpeta `data`) y arma tablas por velocidad: agarre lateral, frenada y aceleración máximas.
- `install.bat` → copia la app a `assettocorsa\apps\lua\CarLine`. No borra lo aprendido.
- `test-modelo.bat` → pruebas sin abrir el juego (necesita las DLLs del CM compilado en `C:\Users\agusb\ac-contentmanager`):
  - `test-modelo.bat` → tabla del modelo para todos los autos de carrera (g en curva a 80–250 km/h, frenada, velocidad máxima, velocidad en curvas de radio 30/100/300 m).
  - `test-modelo.bat f1_2025_a525 ks_mazda_miata` → esos autos.
  - `test-modelo.bat raw <auto> <archivo>` → muestra un archivo de datos del auto (desencripta `data.acd`).
  - `test-modelo.bat check` → chequeo de sintaxis de los `.lua`.
  - `test-modelo.bat smoke <auto>` → corre la app entera con un CSP simulado en una pista falsa (rectas, horquilla, curva rápida), 3 vueltas, cambio de cubiertas a mitad. Sirve para encontrar errores antes de probar en el juego. Variables: `CARLINE_CARS=2` (otro auto en pista: la velocidad no debe aprender), `CARLINE_PROBE=1` (prende la sonda), `CARLINE_WET=<agua>` (agua desde el inicio) y `CARLINE_WET_LATER=<agua>` (cambia el agua en el cuadro 900) y `CARLINE_MARKS=<n>` (marcadores de frenada a la vez; por defecto 1: la prueba falla si dibuja más de los que dice el ajuste).
- `tools\` → `CarModelTester.cs` (lee los datos con AcTools del CM y corre Lua con MoonSharp), `harness.lua` (imita `ac.INIConfig` y `ac.DataLUT11` de CSP), `smoke.lua`.

## Cómo calcula

- **Agarre de cubiertas:** `DY_REF`/`DX_REF` del compuesto puesto, con la caída por carga de AC: `mu = DY_REF * (Fz/FZ0)^(LS_EXPY-1)`. Cubiertas viejas sin `DY_REF`: `DY0 + DY1*Fz/1000`.
- **Curva:** suma de `mu*Fz` de las 4 ruedas con transferencia lateral (altura del CG, trocha), más carga aerodinámica repartida por ejes según la posición de cada ala. Se multiplica por `LAT_EFF` (0.92) por deslizamiento, camber, etc.
- **Altura del CG:** `radio - BASEY` en cada eje (comprobado: Miata 0.45 m, F1 0.29 m).
- **Alas:** `CL(ángulo) * CL_GAIN * CHORD * SPAN`. El ángulo sale del setup (`ac.getSetupSpinnerValue('WING_n')`) o de `ANGLE`. Los multiplicadores por altura (`LUT_GH_CL`) se toman en 1 salvo que la tabla nunca llegue a 1. CL positivo = carga hacia abajo.
- **Frenos:** `MAX_TORQUE` es por rueda (con el total, un GT3 no llegaría a 0.9 g). Sin ABS limita el eje que se bloquea primero según el reparto; con ABS cada eje da lo suyo. Suma la resistencia aerodinámica.
- **Aceleración:** mejor marcha a cada velocidad con `power.lut * (1 + turbo)` (`WASTEGATE` si es menor que `MAX_BOOST`; los turbos se suman), tracción del eje motriz y resistencia. La app igual aprende la aceleración real.
- **Marcha sugerida (`model.gearFor(v, prev)`):** la marcha más alta cuya fuerza de tracción a esa velocidad sea al menos `M.GEAR_PULL` (75%) de la mejor, con las vueltas reales (sin el embrague de arranque de `accel`), topada por lo que las cubiertas pueden transmitir (`accel(v)` pasado a fuerza), y bajo el 97% del limitador. Con `prev` se queda en la marcha que ya mostraba mientras dé al menos `M.GEAR_KEEP` (65%): evita que una curva en el borde entre dos marchas cambie de una a otra. Antes pedía 85% de la potencia máxima y bajaba una marcha de más (feedback de Pedrocita: "me dice 2da y la hago en 3ra a fondo"). Solo está probada contra las tablas de la Miata y el F1 de `smoke`; falta manejarla.
- **En vivo** (se recalcula si cambian): compuesto, combustible (de a 5 l), reparto de frenos, ABS, grip de la pista, ángulos de ala.
- **Calibración:** guarda las g más altas sostenidas 0.35 s por cada 10 km/h, sin ruedas afuera. Si el auto hace más que el modelo, sube el modelo (hasta x1.30; si una medición supera eso, la descarta como golpe). Solo sube, por auto, en `calib_<auto>.txt`. Si el modelo se pasa, lo corrige el aprendizaje por curva (al salirte baja esa curva).
- **Márgenes separados:** velocidad en curva (0.95) y frenada (0.95).
- **Colores:** rojo desde el punto de frenada (tu velocidad supera la de la línea). Antes, un tramo de aviso de amarillo a naranja que mide un porcentaje (`warnShare`, 50% por defecto) de la zona de frenada que viene: de tu velocidad a la de esa curva, con la frenada del modelo. Frenada fuerte = aviso largo; levantar = aviso corto. Los 3 colores (go, warning, brake) se eligen en Settings; el naranja es la mezcla de warning y brake.
- **Chevrones:** estilo 4, dibujados con quads (una V), cada `gap` metros en puntos fijos de la pista. Los colores usan `useWhiteRefPoint` de `render.quad` para que se vean emisivos con HDR, de día y de noche.
- **Línea óptima por auto:** la línea de la IA (`fast_lane.ai`) es la misma para todos los autos, así que se usa solo como punto de partida (`PA`). Los bordes salen de `ac.getTrackAISplineSides` (izquierda/derecha); cuál corresponde a nuestro "+costado" se decide votando en las curvas: en el vértice la línea de la IA va pegada al interior. Margen = medio ancho del auto (`halfWidth` del modelo: trocha/2 + ancho de cubierta/2) + `edge`.
  Código en `lineopt.lua` (Lua puro, sin llamadas a CSP, así corre en el juego, en un worker o en las pruebas). Dos etapas, para que sea plug and play:
  1. **Al cargar la pista (milisegundos):** línea de menor curvatura. Cada punto se mueve a donde su curvatura iguala la de sus vecinos (suavizado biarmónico: `(4(p₋₁+p₊₁) − p₋₂ − p₊₂)/6`), sin salir de los bordes. De grueso a fino: primero un punto cada 16 (32 m), después cada 8, 4, 2 y todos, rellenando los nuevos por interpolación (`M.LEVELS`, `M.LEVEL_ITERS`). **Ojo:** ir al medio simple de los vecinos minimiza el largo, no la curvatura, y la línea queda pegada al interior en toda la pista (pasó en la primera versión).
  2. **En segundo plano (segundos):** línea más rápida para el auto. Puntos de control con la fórmula de separación mínima: una cuerda de largo L sobre una curva de radio R se aparta L²/(8R), así que para no apartarse más de `TOL` (5 cm) basta `L = √(8·TOL/curvatura)`, entre 6 y 80 m. Muchos en curvas, pocos en rectas. Empuja un punto de control por vez hacia un costado (la línea entre puntos sigue una mezcla coseno), recalcula las velocidades solo en el tramo afectado (400 m antes, 900 m después; los extremos conservan su velocidad) y se queda con el cambio si baja el tiempo de vuelta. Pasos de 0.8/0.4/0.2/0.1 m, 2 vueltas por paso, y una vuelta completa de control después de cada pasada.
  Corre en un worker de CSP (`lineworker.lua`, otro núcleo; progreso por `ac.broadcastSharedEvent`); si no hay workers, en el hilo principal 4 ms por cuadro. Se guarda en `line_<auto>__<pista>.txt` con la etapa (`smooth`/`refined`); si el ajuste se cortó, sigue la próxima vez. La línea reemplaza a `P` y todo lo demás (curvas, aprendizaje, tu propia línea) se arma sobre ella; el aprendizaje sobre la línea óptima va en archivos aparte (`_opt`).
  **Medido con `test-modelo.bat bench f1_2025_a525`** (pista falsa de 2.3 km, en MoonSharp, que es muchísimo más lento que el LuaJIT del juego): línea de la IA (centro) 40.59 s; suave 34.99 s en 0.8 s de MoonSharp; ajustada 34.20 s en 70 s de MoonSharp. La etapa suave da casi 90% de la mejora. Falta medir los tiempos reales en el juego (la ventana muestra cuántos ms tardó la línea suave).
- `VCAP` = 420 km/h, para que las rectas nunca queden en rojo con autos rápidos.

## Probar en el juego

1. `install.bat` (con el juego cerrado).
2. En pista: barra de apps → CarLine (y CarLine HUD si se quiere). La app apaga sola la línea ideal del juego (comando `IDEAL_LINE`, el de `cfg\controls.ini`, tecla I por defecto); si queda prendida, apretar la tecla.
3. Pestaña Settings → "Car data": muestra lo que leyó del auto. Si dice "Car data not available", anotar el mensaje.

## Pendiente / ideas

- Temperatura y desgaste de cubiertas (`PERFORMANCE_CURVE`, `WEAR_CURVE`): ahora no se usan, la calibración y el aprendizaje compensan.
- Multiplicador por altura de las alas (`LUT_GH_CL`) con la altura real del auto (`car.rideHeight`).
- Confirmar en el juego que `getSetupSpinnerValue('WING_n')` da el ángulo y no la cantidad de clicks (se ve en Settings → "Wings").

## Errores y log

- `logs.bat` muestra `carline.log` (en la carpeta de la app en el juego) y las líneas de CarLine del log de CSP (`Documents\Assetto Corsa\logs\custom_shaders_patch.log`).
- `carline.log`: cada error distinto una sola vez, con el stack, más datos útiles (modelo del auto, bordes de la pista, cuánto tardó la línea). Guarda las últimas 300 líneas entre sesiones. La ventana muestra el último error.
- Los errores que impiden que la app cargue (sintaxis, límites de LuaJIT) solo aparecen en el log de CSP: pasan antes de que la app pueda escribir el suyo.
- **Límites de LuaJIT** que MoonSharp no controla y `test-modelo.bat check` sí: como mucho 200 variables locales vivas a la vez por función y 60 upvalues. El 2026-11-02 la app no cargó por pasarse (216 locales en el archivo principal). Por eso las secciones del auto, de la línea y de la ventana van en bloques `do ... end` y los colores en la tabla `C`.

## Noche, lluvia y agarre en vivo (v0.4.0)

- **Noche:** `ac.getSunPitchAngle()` y el reloj no sirven con Pure (el reloj marca la noche y el sol queda en 40 grados). Se mide el color del cielo que el juego dibuja (`ac.getSim().skyColor`, luminancia) relativo al cielo mas brillante visto (0.2186 al mediodia en Nordschleife). Con nubes de lluvia el cielo tambien baja, asi que el brillo de noche puede entrar de dia. El brillo de noche cuenta x5 (a la noche la exposicion sube y el mismo numero se veia unas 5 veces mas debil), y la mezcla dia/noche es geometrica para que en el crepusculo no baje de ninguno de los dos.
- **Pure fuerza la hora:** el plan que carga la app PurePlanner (`LAST_USED`) pisa la hora de CM y la fecha de verano. No es de CarLine.
- **Agarre en mojado:** `roadGrip` del juego no cambia con la lluvia (se vio 0.938 con agua 0.00 y 0.60). Se usa `rainWater`: recorte = `wetLoss * agua`, x0.25 con goma de lluvia (nombre con wet/rain/inter). En curva se suma un 25% mas del recorte. Aquaplaning: velocidad `9*sqrt(psi)` nudos (PRESSURE_IDEAL del `tyres.ini`), x1.25 con goma de lluvia, x `(1 + 4*(1-agua)^2)`; la perdida crece de 0.6x a 1.3x esa velocidad, y 1.3x es el tope de recta (`model.vWetCap`). Todo es cero con agua 0: en seco el modelo es identico.
- **Tramos del tope de recta (`KCP`):** se pintan con los colores pero se dibujan planos, y el HUD dice SLOW DOWN; solo la zona de frenada real se levanta.
- **Agarre en vivo (`PAL.trackSlip`):** `ndSlip` de las 4 ruedas > 1.5 (o angulo entre el auto y su velocidad > 25 grados) durante 0.15 s baja el multiplicador 5% (una vez por deslizamiento, piso 0.6); si el auto sostiene mas g laterales que `latAcc(v)` sin deslizar, sube hasta 10%/s (tope 1.3). Solo con agua en el asfalto. Cada cambio queda en `carline.log`.
- **Compuestos del Aston Martin GT3 evo:** el mod define la goma de lluvia con el mismo mu que la slick (1.75), asi que la diferencia en mojado sale solo del recorte por agua.
- **`carline.log`** guarda cada 5 s las condiciones (agarre, humedad, agua, cielo, brillo, hora) cuando cambia algo; sirve para ajustar los umbrales manejando.

## Tráfico, aceleración y sonda (v0.7.0)

- **Aprendizaje con tráfico (`S.soloOnly`, prendido por defecto):** `PAL.othersOnTrack()` cuenta los otros autos que no están en boxes (IA incluida; `sim.carsCount`, medio segundo de caché). Si hay alguno durante un pase (`pass.traffic`, también si aparece a mitad de la curva), el pase no cambia la velocidad: ni el aprendizaje provisional del ápice, ni `c.mult`/`c.bmult` al terminar, ni el castigo por salirse o girar. `judgeLine` (línea propia, límites laterales) sigue corriendo y los pases limpios se siguen contando. Con tráfico de IA casi siempre prendido, la velocidad casi no aprende: es a propósito, se apaga en Drive.
- **Aceleración aprendida (`ACCL`):** antes solo subía; ahora sigue al auto en los dos sentidos y no pasa de 1.15 × `model.accel(v)`. La calibración por auto (`calib_*.txt`) sigue siendo solo de subida, como se describe arriba.
- **Línea ideal del juego:** el comando es `IDEAL_LINE` (sección de `cfg\controls.ini`; la tecla por defecto es I, sin modificador). Se manda hasta 3 veces cada 2 s mientras siga prendida, y el log dice qué devolvió.
- **Banda de agua en los bordes:** sigue siendo estática (hasta el 5/11 era `wetEdge`, 1 m extra con la pista totalmente mojada; ahora es `wetClear`, ver más abajo). Los archivos de la pista no traen datos de agua (`rainWater` es un número global); CSP da `require('shared/sim/surfaces').raycastDetailed(pos, dir, largo)` con la superficie bajo un punto (tipo, agarre, `dirtAdditive`, si es pista válida). La sonda (`S.probe`, sección cerrada Diagnostics al final de Drive, apagada por defecto) lo lee cada 30 m a lo ancho de la pista y lo guarda en `probe.log` junto con `rainWater`/`rainWetness`: manejando la misma vuelta en seco y en lluvia se ve si el borde mojado se distingue. Si no, el camino es aprender por telemetría dónde pierde agarre el auto.

- **Prueba del borde mojado (`S.edgeLog`, Diagnostics, apagada por defecto), resultado del 5/11:** la sonda no ve el agua, así que se midió el deslizamiento de las cubiertas (`ndSlip` de la peor, > 1.2) según la distancia entre la cubierta y el borde más cercano, a igual g lateral (`wetedge_<margen×100>_<hora>.log`). F1 `f1_2025_rb21b` en Spa, gomas de lluvia, agua 0.85-0.95. Con el extra de lluvia (entonces `wetEdge`) en 0 (línea pegada al borde) y en 1.20, a menos de ~0.75 m del borde desliza 2 a 3 veces más (0.8-1.2 g: 15% contra 6% del tiempo; 0.4-0.8 g: 10% contra 4%); de 0.75 a 2.5 m queda plano. Control en seco (slicks, extra 0, 5 vueltas): no hay diferencia pegado al borde (0.4-1.2 g: 0 a 2% en todas las distancias), así que el efecto es del agua y no de salir de la curva con acelerador. Conclusión: lo que importa es la distancia total del borde a la cubierta, y alcanza con ~0.8-1.0 m con la pista toda mojada; con `edge` 0.4 y 1.25 m de extra la línea quedaba a 1.65 m, de más. **Aplicado:** el ajuste `wetClear` (0.9 m por defecto, slider "Wet: distance from the edges") es esa distancia total con la pista toda mojada, y la distancia por paso de agua es `edge + max(0, wetClear - edge) × paso/4` (`PAL.wetClearAt`); nunca baja de `edge`. La clave del archivo de lluvia pasó de `_w<paso>_<wetEdge×4>` a `_c<distancia en 5 cm>` (`_c18` = 0.9 m), así que las líneas de lluvia viejas (`_w..`) no se usan y se recalculan; con `wetClear` ≤ `edge` la pista mojada usa la línea seca. El archivo de la prueba se llama `wetedge_c<wetClear×100>_<hora>.log`. Límites: un solo auto y una sola pista; en la corrida de 1.20 m casi no hay tiempo cerca del borde (1 a 2 s por fila); los tiempos de vuelta no se compararon (vueltas 0 con salida de boxes, el agua cambió).

## Plan 0.8.x (documentado, sin construir)

- [`docs/0.8.x-modularizacion.md`](docs/0.8.x-modularizacion.md): partir `CarLine.lua` en módulos (hoy 2.799 líneas, 186 de 200 locales, `update` con ~44 de 60 upvalues). Es lo primero y lo más importante.
- [`docs/0.8.x-base-de-datos.md`](docs/0.8.x-base-de-datos.md): base local en un módulo `cl_store` (huella del auto para detectar aprendizaje viejo, migración sin borrar nada, historial) y, mucho después, exportar/importar para compartir. Se construye sobre la modularización, no antes.
