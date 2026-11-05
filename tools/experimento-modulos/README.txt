Experimento de la Etapa 0 de la modularizacion (docs/0.8.x-modularizacion.md, seccion 5)
==========================================================================================

Para que sirve: el smoke no puede responder cuatro dudas que solo se ven dentro del juego. Hay que
contestarlas antes de mover codigo a modulos, porque deciden donde van los archivos:

  1. ac.storage llamado desde un modulo (cl_cfg.lua) persiste entre reinicios igual que desde el archivo principal.
  2. __dirname dentro de un modulo apunta a la carpeta de la app (de ahi sale dataFolder()).
  3. require('ui/tabs') (modulo en una subcarpeta) anda, y el nombre ui no pisa el global ui de CSP.
     Plan B si falla: la subcarpeta se llama cl_ui (el experimento prueba las dos).
  4. io.save escribe en data\ aunque la carpeta todavia no exista (si no, hay que crearla con io.createDir).

Como correrlo (cerrar el juego antes de instalar):

  1. tools\experimento-modulos\instalar.bat       (copia la app CarLineExp a apps\lua\CarLineExp)
  2. Abrir el juego, entrar a una sesion, abrir la ventana "CarLineExp" de la barra de apps.
  3. Mirar las lineas: PASS en verde / FAIL en rojo. Lo mismo queda en apps\lua\CarLineExp\experimento.log.
  4. Cerrar el juego y abrirlo otra vez, abrir la ventana de nuevo: la linea "runs" tiene que subir de a 1
     y la del archivo de data\ de la vez anterior tiene que pasar a verde.
  5. Pasar el resultado (o el experimento.log) a la sesion de la modularizacion.
  6. Despues se puede borrar la carpeta apps\lua\CarLineExp.

No toca CarLine ni sus archivos guardados.
