import haxe.io.Path;
import moontalk.lua.LuaTranspiler;
import sys.FileSystem;
import sys.io.File;

/**
 * Transpiles each test/lua/*.mt to a bundle, runs it with Lua 5.1 and compares stdout with
 * the matching .expected file. Set LUA to the interpreter path if `lua` is not on PATH.
 *
 *   haxe lua-test.hxml
 */
class LuaTest {
	static function main() {
		final lua = Sys.getEnv("LUA") != null ? Sys.getEnv("LUA") : "lua";
		final dir = "test/lua";
		final tmp = Path.join([dir, "build"]);
		FileSystem.createDirectory(tmp);
		var failures = 0;
		for (name in FileSystem.readDirectory(dir)) {
			if (Path.extension(name) != "mt")
				continue;
			final base = Path.withoutExtension(name);
			final t = new LuaTranspiler(dir);
			final f = t.addFile(Path.join([dir, name]));
			final out = t.transpile();
			if (t.errors.length > 0) {
				failures++;
				Sys.println('FAIL $name: errors');
				for (e in t.errors)
					Sys.println('  $e');
				continue;
			}
			final bundle = Path.join([tmp, base + ".lua"]);
			File.saveContent(bundle, LuaTranspiler.bundle(out, [f.module]));
			// <Name>.host.lua, if present, is run first (e.g. a stand-in for a host's classes)
			final host = "test/lua/" + base + ".host.lua";
			final p = new sys.io.Process(lua, FileSystem.exists(host) ? ["-e", 'dofile("$host")', bundle] : [bundle]);
			final actual = StringTools.replace(p.stdout.readAll().toString(), "\r\n", "\n");
			final err = p.stderr.readAll().toString();
			final code = p.exitCode();
			p.close();
			final expected = StringTools.replace(File.getContent(Path.join([dir, base + ".expected"])), "\r\n", "\n");
			if (code != 0 || actual != expected) {
				failures++;
				Sys.println('FAIL $name (exit $code)');
				if (err != "")
					Sys.println(err);
				Sys.println("--- expected\n" + expected + "--- actual\n" + actual);
			} else {
				Sys.println('ok   $name');
			}
		}
		// The compiler running inside Lua (built by lua-build.hxml).
		if (FileSystem.exists("bin/moontalk.lua")) {
			final p = new sys.io.Process(lua, ["test/lua/api_test.lua"]);
			final out = p.stdout.readAll().toString() + p.stderr.readAll().toString();
			final code = p.exitCode();
			p.close();
			Sys.print(StringTools.replace(out, "\r\n", "\n"));
			if (code != 0)
				failures++;
		} else {
			Sys.println("skip api_test.lua (run `haxe lua-build.hxml` first)");
		}
		Sys.exit(failures > 0 ? 1 : 0);
	}
}
