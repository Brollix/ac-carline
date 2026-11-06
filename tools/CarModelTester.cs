// Runs the app's car model (app\CarLine\carmodel.lua) outside the game, against the installed cars.
// Car data comes from data.acd or the data folder, read with Content Manager's AcTools (same as the game).
// The Lua side gets the raw text of each file; tools\harness.lua parses it like CSP does.
//
// CarModelTester.exe <app dir> <cars dir> raw <carId> <file>   -> prints a data file
// CarModelTester.exe <app dir> <cars dir> check                -> syntax check of the app's .lua files
// CarModelTester.exe <app dir> <cars dir> smoke <carId>        -> runs the whole app on a fake track
// CarModelTester.exe <app dir> <cars dir> [carId ...]          -> model summary for those cars (or all race cars)

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using AcTools.AcdEncryption;
using AcTools.AcdFile;
using AcTools.DataFile;
using MoonSharp.Interpreter;

static class CarModelTester {
    static string _carsDir;
    static readonly Dictionary<string, DataWrapper> Wrappers = new Dictionary<string, DataWrapper>();

    static string ReadCarData(string carId, string file) {
        DataWrapper data;
        if (!Wrappers.TryGetValue(carId, out data)) {
            data = DataWrapper.FromCarDirectory(Path.Combine(_carsDir, carId));
            Wrappers[carId] = data;
        }
        try {
            return data.Contains(file) ? data.GetData(file) : null;
        } catch (Exception) {
            return null;
        }
    }

    static bool IsRaceCar(string carDir) {
        var ui = Path.Combine(carDir, "ui", "ui_car.json");
        if (!File.Exists(ui)) return false;
        var text = File.ReadAllText(ui);
        return text.IndexOf("\"race\"", StringComparison.OrdinalIgnoreCase) >= 0;
    }

    static int Main(string[] args) {
        if (args.Length < 2) {
            Console.WriteLine("Usage: CarModelTester <app dir> <cars dir> [raw <carId> <file> | carId ...]");
            return 1;
        }

        Acd.Factory = new AcdFactory();
        var appDir = args[0];
        _carsDir = args[1];

        if (args.Length >= 5 && args[2] == "raw") {
            Console.WriteLine(ReadCarData(args[3], args[4]) ?? "(missing)");
            return 0;
        }

        if (args.Length >= 5 && args[2] == "export") {
            // Dumps a car's model tables (lat/brake/accel per m/s) to a text file for tools\ref
            var exp = new Script(CoreModules.Preset_Complete);
            exp.Globals["__readCarData"] = (Func<string, string, string>)ReadCarData;
            exp.Globals["__appDir"] = appDir.Replace('\\', '/');
            var harnessPath = Path.Combine(Path.GetDirectoryName(typeof(CarModelTester).Assembly.Location), "..", "harness.lua");
            try {
                exp.DoString(File.ReadAllText(harnessPath), null, "harness.lua");
                var res = exp.Call(exp.Globals.Get("exportCar"), args[3]);
                if (res.IsNil() || res.Type != DataType.String) {
                    Console.WriteLine("ERROR  " + args[3] + ": car model not built");
                    return 3;
                }
                File.WriteAllText(args[4], res.String);
            } catch (InterpreterException e) {
                Console.WriteLine("Lua error: " + e.DecoratedMessage);
                return 2;
            }
            return 0;
        }

        if (args.Length >= 3 && args[2] == "check") {
            // Syntax check of every .lua file in the app (MoonSharp parses Lua 5.2, close enough to CSP's LuaJIT)
            // The app folder and its subfolders (ui\), but not data\ (saved files, not code).
            // Limit of local variables per function: 150 for every file (decided on 2026-11-05; LuaJIT's own is 200).
            var failed = 0;
            var root = Path.GetFullPath(appDir).TrimEnd('\\') + "\\";
            var files = Directory.GetFiles(appDir, "*.lua", SearchOption.AllDirectories)
                .Where(f => !f.Substring(root.Length).StartsWith("data\\", StringComparison.OrdinalIgnoreCase))
                .OrderBy(f => f, StringComparer.OrdinalIgnoreCase);
            foreach (var file in files) {
                var name = Path.GetFullPath(file).Substring(root.Length).Replace('\\', '/');
                try {
                    var text = File.ReadAllText(file);
                    new Script().LoadString(text, null, name);
                    var limits = LuaLimits.Check(text);
                    if (limits.Count == 0) {
                        Console.WriteLine("OK     " + name);
                    } else {
                        foreach (var problem in limits) Console.WriteLine("ERROR  " + name + ": " + problem);
                        failed++;
                    }
                } catch (SyntaxErrorException e) {
                    Console.WriteLine("ERROR  " + e.DecoratedMessage);
                    failed++;
                }
            }
            return failed;
        }

        var toolsDir = Path.Combine(Path.GetDirectoryName(typeof(CarModelTester).Assembly.Location), "..");
        if (args.Length >= 4 && args[2] == "smoke") {
            // Runs the whole app with a mocked CSP on a fake track (tools\smoke.lua)
            var smoke = new Script(CoreModules.Preset_Complete);
            smoke.Globals["__readCarData"] = (Func<string, string, string>)ReadCarData;
            smoke.Globals["__appDir"] = appDir.Replace('\\', '/');
            smoke.Globals["__smokeCar"] = args[3];
            try {
                smoke.DoString(File.ReadAllText(Path.Combine(toolsDir, "harness.lua")), null, "harness.lua");
                smoke.DoString(File.ReadAllText(Path.Combine(toolsDir, "smoke.lua")), null, "smoke.lua");
            } catch (InterpreterException e) {
                Console.WriteLine("Lua error: " + e.DecoratedMessage);
                if (e.CallStack != null) {
                    foreach (var frame in e.CallStack) Console.WriteLine("  at " + frame.Name + " " + frame.Location);
                }
                return 2;
            }
            return 0;
        }

        if (args.Length >= 4 && args[2] == "bench") {
            // Lap time vs computing time of each line pass (tools\bench.lua); optional 5th argument: smoothing iterations
            var bench = new Script(CoreModules.Preset_Complete);
            bench.Globals["__readCarData"] = (Func<string, string, string>)ReadCarData;
            bench.Globals["__appDir"] = appDir.Replace('\\', '/');
            bench.Globals["__benchCar"] = args[3];
            if (args.Length >= 5) bench.Globals["__benchIters"] = int.Parse(args[4]);
            try {
                bench.DoString(File.ReadAllText(Path.Combine(toolsDir, "harness.lua")), null, "harness.lua");
                bench.DoString("__benchPasses = { { name = 'quick', steps = { 0.6 }, sweeps = 1 }, { name = 'full' } }");
                bench.DoString(File.ReadAllText(Path.Combine(toolsDir, "bench.lua")), null, "bench.lua");
            } catch (InterpreterException e) {
                Console.WriteLine("Lua error: " + e.DecoratedMessage);
                return 2;
            }
            return 0;
        }

        var cars = args.Skip(2).ToList();
        if (cars.Count == 0) {
            cars = Directory.GetDirectories(_carsDir).Where(IsRaceCar).Select(Path.GetFileName).OrderBy(x => x).ToList();
        }

        var script = new Script(CoreModules.Preset_Complete);
        script.Globals["__readCarData"] = (Func<string, string, string>)ReadCarData;
        script.Globals["__appDir"] = appDir.Replace('\\', '/');
        var harness = Path.Combine(Path.GetDirectoryName(typeof(CarModelTester).Assembly.Location), "..", "harness.lua");
        try {
            script.DoString(File.ReadAllText(harness), null, "harness.lua");
            var run = script.Globals.Get("runCar");
            foreach (var car in cars) {
                script.Call(run, car);
            }
        } catch (InterpreterException e) {
            Console.WriteLine("Lua error: " + e.DecoratedMessage);
            return 2;
        }
        return 0;
    }
}
