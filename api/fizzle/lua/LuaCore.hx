package fizzle.lua;

import fizzle.sema.FileIO;
import fizzle.sema.Paths;
import fizzle.sema.Project;
import fizzle.sema.TypeChecker;

/**
 * Entry points of the compiler when it is itself compiled to Lua (see lua-build.hxml).
 * Results are plain Lua tables:
 *
 *   { errors = "file:line:col: message\n..." or nil,
 *     warnings = "..." or nil,
 *     modules = { { name = "Main", lua = "...", source = "Main.fz" }, ... } }  -- entry first
 *
 * fizzle_api.lua wraps these in the Lua-facing `fizzle` module.
 */
@:expose("core")
@:keep
class LuaCore {
	/** Type checks and compiles a file and every file it #imports. */
	public static function compileFile(path:String, typecheck:Bool):Dynamic {
		return guard(() -> {
			final t = new LuaTranspiler(Paths.directory(Paths.normalize(path)));
			t.typeCheck = typecheck;
			final entry = t.addFile(path);
			result(t, entry != null ? t.transpile() : [], entry != null ? entry.module : null);
		});
	}

	/** Compiles source text. `#import` paths are relative to the current directory. */
	public static function compileString(src:String, name:String, typecheck:Bool):Dynamic {
		return guard(() -> {
			final t = new LuaTranspiler();
			t.typeCheck = typecheck;
			final module = Paths.withoutExtension(Paths.withoutDirectory(name));
			final entry = t.addSource(src, module, name);
			t.project.followImports(entry, "");
			result(t, t.transpile(), entry.module);
		});
	}

	/** Type checks a file and its #imports without generating code. */
	public static function checkFile(path:String):Dynamic {
		return guard(() -> {
			final p = new Project(Paths.directory(Paths.normalize(path)));
			p.addFile(path);
			new TypeChecker(p).check();
			{errors: join(p.report.errors), warnings: join(p.report.warnings), modules: lua.Table.create()};
		});
	}

	public static function runtimeSource():String
		return LuaRuntime.SOURCE;

	/** Sets a function(path) returning a file's contents or nil; nil restores io.open. */
	public static function setReader(fn:Null<String->Null<String>>)
		FileIO.reader = fn;

	/** Makes a URL root ("app://") stand for a folder in #import paths; nil removes it. */
	public static function setUrlRoot(root:String, dir:Null<String>) {
		if (dir == null)
			FileIO.urlRoots.remove(root);
		else
			FileIO.urlRoots.set(root, dir);
	}

	static function result(t:LuaTranspiler, out:Array<LuaTranspiler.LuaOutput>, entry:Null<String>):Dynamic {
		final modules:lua.Table<Int, Dynamic> = lua.Table.create();
		if (t.errors.length == 0) {
			var n = 0;
			final ordered = out.filter(o -> o.module == entry).concat(out.filter(o -> o.module != entry));
			for (o in ordered)
				modules[++n] = {name: o.module, lua: o.lua, source: o.source, map: o.map};
		}
		return {errors: join(t.errors), warnings: join(t.warnings), modules: modules};
	}

	static function join(list:Array<fizzle.Token.ParseError>):Null<String>
		return list.length == 0 ? null : list.map(e -> e.toString()).join("\n");

	static function guard(fn:() -> Dynamic):Dynamic {
		try {
			return fn();
		} catch (e:Dynamic) {
			return {errors: "internal compiler error: " + Std.string(e), warnings: null, modules: lua.Table.create()};
		}
	}

	static function main() {}
}
