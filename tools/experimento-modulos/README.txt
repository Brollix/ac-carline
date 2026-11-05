Stage 0 experiment of the modularization (docs/0.8.x-modularizacion.md, section 5)
=================================================================================

What it is for: the smoke test cannot answer four questions that only show up inside the game. They have to
be answered before any code is moved into modules, because they decide where the files go:

  1. ac.storage called from a module (cl_cfg.lua) persists between restarts just like from the main file.
  2. __dirname inside a module points at the app folder (dataFolder() comes from it).
  3. require('ui/tabs') (a module in a subfolder) works, and the name ui does not clash with CSP's ui global.
     Plan B if it fails: the subfolder is called cl_ui (the experiment tries both).
  4. io.save writes to data\ even when the folder does not exist yet (if not, it has to be created with io.createDir).

How to run it (close the game before installing):

  1. tools\experimento-modulos\instalar.bat      (copies the CarLineExp app to apps\lua\CarLineExp)
  2. Start the game, enter a session, open the "CarLineExp" window from the apps bar.
  3. Read the lines: PASS in green / FAIL in red. The same text is saved in apps\lua\CarLineExp\experimento.log.
  4. Close the game and start it again, open the window again: the "runs" line must grow by 1 and the data\
     line about the previous start must turn green.
  5. Pass the result (or experimento.log) to the modularization session.
  6. Afterwards the folder apps\lua\CarLineExp can be deleted.

It does not touch CarLine or its saved files.
