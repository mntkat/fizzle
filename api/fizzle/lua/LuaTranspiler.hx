package fizzle.lua;

import fizzle.Ast;
import fizzle.Token;
import fizzle.sema.Project;
import fizzle.sema.Symbols;
import fizzle.sema.TypeChecker;

typedef LuaOutput = {
	/** Module name, as passed to `require` (e.g. "lib.Vector"). */
	var module:String;
	/** Output path relative to the output directory (e.g. "lib/Vector.lua"). */
	var path:String;
	var source:String;
	var lua:String;
	/**
	 * A version 3 source map of `lua` back to `source` (JSON). Generated code is line-aligned
	 * (see LuaGen.generate), so each line maps to the same line of the .fz file.
	 */
	var map:String;
}

/**
 * Transpiles a set of fizzle files to Lua 5.1.
 *
 *   final t = new LuaTranspiler("src");
 *   t.addFile("src/Main.fz");          // follows #import
 *   final out = t.transpile();          // type checks first
 *   if (t.errors.length == 0) for (o in out) File.saveContent(o.path, o.lua);
 *
 * Each file becomes one Lua module. Namespaces become global tables; top-level declarations
 * outside any namespace become globals. Generated modules need the runtime module
 * (`LuaRuntime.SOURCE`, saved as `fizzle_runtime.lua`), or use `bundle()` for one file.
 */
class LuaTranspiler {
	public final project:Project;
	public var errors(get, never):Array<ParseError>;
	public var warnings(get, never):Array<ParseError>;
	public var files(get, never):Array<FileInfo>;
	public var rootNs(get, never):NsInfo;
	public var classes(get, never):Array<ClassInfo>;

	/**
	 * Run the type checker before generating code (default). When it runs, it is the one
	 * source of diagnostics; the generator's own, looser checks are only used without it.
	 */
	public var typeCheck = true;

	inline function get_errors()
		return project.report.errors;

	inline function get_warnings()
		return project.report.warnings;

	inline function get_files()
		return project.files;

	inline function get_rootNs()
		return project.rootNs;

	inline function get_classes()
		return project.classes;

	/** @param rootDir Source root: module names are file paths relative to it. */
	public function new(?rootDir:String) {
		project = new Project(rootDir);
	}

	/** Parses a file and, recursively, the files it `#import`s. */
	public function addFile(path:String):Null<FileInfo>
		return project.addFile(path);

	/** Adds source text directly (no file system). `#import`s in it are not followed. */
	public function addSource(src:String, module:String, ?fileName:String):FileInfo
		return project.addSource(src, module, fileName);

	/** Checks and generates Lua for every added file. */
	public function transpile():Array<LuaOutput> {
		project.analyze();
		for (c in classes)
			if (!c.isForeign) // a foreign class's members are the Lua class's own
				for (m in c.members)
					if (["new", "__init", "__index", "__name", "__super", "__tostring", "__operators", "__events"].contains(m.name)
						|| StringTools.startsWith(m.name, "__op_"))
						project.report.error('\'${m.name}\' is reserved by the Lua runtime and cannot be a member name', MemberTools.pos(m));
		if (typeCheck)
			new TypeChecker(project).check();

		final out:Array<LuaOutput> = [];
		for (f in files) {
			final gen = new LuaGen(this, f);
			final lua = gen.generate();
			final path = f.module.split(".").join("/") + ".lua";
			out.push({
				module: f.module,
				path: path,
				source: f.path,
				lua: lua,
				map: LuaSourceMap.lineAligned(lua, gen.mappedLines, f.path, fizzle.sema.Paths.withoutDirectory(path))
			});
		}
		project.report.sort();
		return out;
	}

	/**
	 * One self-contained Lua file: the runtime and every module are registered in
	 * `package.preload`, then the entry modules are required in order. Each module is loaded as
	 * its own chunk named after its .fz file, so error messages say e.g. `Main.fz:12:`.
	 */
	public static function bundle(outputs:Array<LuaOutput>, entryModules:Array<String>):String {
		final b = new StringBuf();
		b.add("-- Bundled by the fizzle Lua transpiler.\n");
		b.add("local __load = loadstring or load\n");
		b.add('package.preload["${LuaRuntime.MODULE_NAME}"] = assert(__load(${longString(LuaRuntime.SOURCE)}, "@${LuaRuntime.MODULE_NAME}.lua"))\n');
		for (o in outputs)
			b.add('package.preload[${LuaNames.quote(o.module)}] = assert(__load(${longString(o.lua)}, ${LuaNames.quote("@" + chunkName(o))}))\n');
		// Lua 5.1 can't print a thrown object (e.g. an Error), so uncaught ones are turned into text.
		b.add("local __ok, __err = xpcall(function()\n");
		for (m in entryModules)
			b.add('\trequire(${LuaNames.quote(m)})\n');
		b.add("end, function(e) if type(e) ~= \"string\" then e = tostring(e) end return debug.traceback(e, 2) end)\n");
		b.add("if not __ok then error(__err, 0) end\n");
		return b.toString();
	}

	/** Name a module's chunk should have in Lua error messages: its .fz path relative to the root. */
	public static function chunkName(o:LuaOutput):String
		return o.module.split(".").join("/") + ".fz";

	/** A Lua long string holding `s` exactly. */
	public static function longString(s:String):String {
		var eq = "";
		while (s.indexOf("]" + eq + "]") >= 0 || StringTools.endsWith(s, "]" + eq))
			eq += "=";
		// a newline right after the opening bracket is skipped by Lua
		return '[$eq[\n$s]$eq]';
	}

	// ------------------------------------------------------------------ used by LuaGen

	public function warn(msg:String, pos:Position)
		if (!typeCheck)
			project.report.warn(msg, pos);

	public function error(msg:String, pos:Position)
		if (!typeCheck)
			project.report.error(msg, pos);

	public function lookup(name:String, ctx:Ctx):Null<Sym>
		return project.lookup(name, ctx);

	/**
	 * A type parameter is generated as its constraint (`T : Node` is used as a Node), or as
	 * an unknown type; a `Class<T>` is a table of unknown members.
	 */
	public function resolveType(t:Null<TypeHint>, ctx:Ctx, ?warnPos:Position):Null<Ty>
		return erased(project.resolveType(t, ctx, typeCheck ? null : warnPos));

	static function erased(t:Null<Ty>):Null<Ty> {
		return switch t {
			case null: null;
			case TyParam(p): erased(p.constraint);
			case TyClassOf(_) | TyGeneric(_, _): null;
			case TyArray(e): TyArray(erased(e));
			case TyDict(k, v): TyDict(erased(k), erased(v));
			case _: t;
		}
	}
}
