import haxe.io.Path;
import moontalk.lua.LuaRuntime;
import moontalk.lua.LuaTranspiler;
import sys.FileSystem;
import sys.io.File;

/**
 * Command-line moontalk -> Lua 5.1 transpiler.
 *
 *   haxe lua.hxml <entry.mt>... [-o <dir>] [--bundle <file.lua>] [--root <dir>] [--force]
 *
 *   -o <dir>        write one .lua file per module plus moontalk_runtime.lua (default: out)
 *   --bundle <file> instead, write a single self-contained Lua file that runs the entries
 *   --root <dir>    source root that module names are relative to (default: first entry's folder)
 *   --force         write output even when there are errors
 *   --no-check      skip the type checker (only the generator's looser checks run)
 */
class MoontalkLua {
	static function main() {
		final args = Sys.args();
		final entries:Array<String> = [];
		var outDir = "out";
		var bundle:Null<String> = null;
		var root:Null<String> = null;
		var force = false;
		var check = true;
		var i = 0;
		while (i < args.length) {
			final a = args[i++];
			switch a {
				case "-o": outDir = args[i++];
				case "--bundle": bundle = args[i++];
				case "--root": root = args[i++];
				case "--force": force = true;
				case "--no-check": check = false;
				case "-h" | "--help": usage(0);
				case _ if (StringTools.startsWith(a, "-")):
					Sys.println('Unknown option $a');
					usage(1);
				case _: entries.push(a);
			}
		}
		if (entries.length == 0)
			usage(1);
		if (root == null)
			root = Path.directory(FileSystem.fullPath(entries[0]));

		final t = new LuaTranspiler(root);
		t.typeCheck = check;
		final entryModules = [];
		for (e in entries) {
			final f = t.addFile(e);
			if (f != null)
				entryModules.push(f.module);
		}
		final outputs = t.transpile();

		for (w in t.warnings)
			Sys.println('warning: $w');
		for (e in t.errors)
			Sys.println('error: $e');
		if (t.errors.length > 0 && !force) {
			Sys.println('${t.errors.length} error(s); nothing written (use --force to write anyway)');
			Sys.exit(1);
		}

		if (bundle != null) {
			final dir = Path.directory(bundle);
			if (dir != "")
				FileSystem.createDirectory(dir);
			File.saveContent(bundle, LuaTranspiler.bundle(outputs, entryModules));
			Sys.println('wrote $bundle');
		} else {
			FileSystem.createDirectory(outDir);
			File.saveContent(Path.join([outDir, LuaRuntime.MODULE_NAME + ".lua"]), LuaRuntime.SOURCE);
			for (o in outputs) {
				final path = Path.join([outDir, o.path]);
				FileSystem.createDirectory(Path.directory(path));
				File.saveContent(path, o.lua);
				Sys.println('wrote $path');
			}
		}
		Sys.exit(t.errors.length > 0 ? 1 : 0);
	}

	static function usage(code:Int) {
		Sys.println("usage: haxe lua.hxml <entry.mt>... [-o <dir>] [--bundle <file.lua>] [--root <dir>] [--force] [--no-check]");
		Sys.exit(code);
	}
}
