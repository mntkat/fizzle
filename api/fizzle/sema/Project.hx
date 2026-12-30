package fizzle.sema;

import fizzle.Ast;
import fizzle.Token;
import fizzle.sema.Symbols;

using Lambda;

/**
 * A set of parsed fizzle files and the symbols they declare: namespaces, classes,
 * functions and variables, with name and type lookup. Shared by the type checker and the
 * code generators.
 *
 *   final p = new Project("src");
 *   p.addFile("src/Main.fz");   // follows #import
 *   p.analyze();
 */
class Project {
	public final report = new Report();
	public final files:Array<FileInfo> = [];
	public final rootNs = new NsInfo("", "", null);
	public final classes:Array<ClassInfo> = [];
	final classByDecl = new haxe.ds.ObjectMap<ClassDecl, ClassInfo>();
	/** Set by the type checker: the declared operator each expression uses, if it uses one. */
	public final operatorUses = new haxe.ds.ObjectMap<Expr, Operators.OperatorUse>();
	final typeParamsByDecl = new haxe.ds.ObjectMap<FuncDecl, Array<TypeParamInfo>>();

	final rootDir:Null<String>;
	final byPath = new Map<String, FileInfo>();
	var analyzed = false;

	/** Builtins usable without `using`. */
	public static final GLOBAL_BUILTINS:Map<String, Sym> = [
		"print" => SymBuiltin("print", TyVoid),
		"String" => SymBuiltin("String", TyString),
		"Int" => SymBuiltin("Int", TyInt),
		"Long" => SymBuiltin("Long", TyInt),
		"Float" => SymBuiltin("Float", TyFloat),
		"Double" => SymBuiltin("Double", TyFloat),
		"Number" => SymBuiltin("Number", TyFloat),
		"Bool" => SymBuiltin("Bool", TyBool),
		"Array" => SymBuiltin("Array", null),
		"Dictionary" => SymBuiltin("Dictionary", null),
		"Object" => SymBuiltin("Object", null),
		"require" => SymBuiltin("require", TyAny),
		"Class" => SymBuiltin("Class", null),
	];

	static final KNOWN_DIRECTIVES = ["import"];

	/**
	 * Built-in classes, declared in fizzle so the checker knows their members. They are global
	 * and also in Std. No code is generated for them: the runtime implements them (runtime.lua).
	 */
	public static final PRELUDE = "class Error {
	public var message : String;
	constructor(message : String = \"\") {
		this.message = message;
	}
	func toString() : String { // runtime: \"Name: message\", or \"Name\" if message is empty
		return message;
	}
}
class RuntimeError extends Error {
}
";

	/** @param rootDir Source root: module names are file paths relative to it. */
	public function new(?rootDir:String) {
		this.rootDir = rootDir == null ? null : FileIO.fullPath(rootDir);
		// Builtin namespaces, so `using Sys;` etc. resolve and `Sys.print(...)` works.
		final sys = defineNamespace(rootNs, "Sys");
		sys.members.set("print", GLOBAL_BUILTINS["print"]);
		sys.members.set("args", SymBuiltin("args", TyArray(TyString)));
		final std = defineNamespace(rootNs, "Std");
		for (n in ["String", "Int", "Long", "Float", "Double", "Number", "Bool", "Object"])
			std.members.set(n, GLOBAL_BUILTINS[n]);
		final coll = defineNamespace(std, "Collections");
		coll.members.set("Array", GLOBAL_BUILTINS["Array"]);
		coll.members.set("Dictionary", GLOBAL_BUILTINS["Dictionary"]);

		final parsed = Parser.parseString(PRELUDE, "<builtin>");
		if (parsed.errors.length > 0)
			throw "fizzle prelude: " + parsed.errors[0].toString();
		final prelude:FileInfo = new FileInfo("<builtin>", "<builtin>", parsed.program);
		for (s in parsed.program.body) {
			collect(s, rootNs, prelude);
			switch s.stmt {
				case SClass(decl): std.members.set(decl.name, rootNs.members.get(decl.name));
				case _:
			}
		}
		for (c in classes) {
			c.isBuiltin = true;
			resolveSuper(c); // now, so a program's own `Error` class can't become their superclass
		}
	}

	// ------------------------------------------------------------------ loading

	/** Parses a file and, recursively, the files it `#import`s. */
	public function addFile(path:String, ?importedFrom:Position):Null<FileInfo> {
		final full = FileIO.fullPath(FileIO.resolveUrl(path));
		final existing = byPath.get(full);
		if (existing != null)
			return existing;
		final src = FileIO.read(full);
		if (src == null) {
			report.error('Cannot find file \'$path\'', importedFrom != null ? importedFrom : {
				file: path,
				line: 1,
				col: 1,
				min: 0,
				max: 0
			});
			return null;
		}
		final file = addSource(src, moduleNameFor(full), full);
		followImports(file, Paths.directory(full));
		return file;
	}

	/** Loads the files `file` #imports, resolving relative paths against `baseDir`. */
	public function followImports(file:FileInfo, baseDir:String) {
		for (d in directives(file.program.body)) {
			switch d.stmt {
				case SDirective("import", arg) if (arg != null):
					final imported = addFile(Paths.join(baseDir, arg), d.pos);
					if (imported != null)
						file.imports.set(arg, imported.module);
				case _:
			}
		}
	}

	/** Adds source text directly (no file system). `#import`s in it are not followed. */
	public function addSource(src:String, module:String, ?fileName:String):FileInfo {
		final result = parse(src, fileName != null ? fileName : module + ".fz");
		for (e in result.errors)
			report.errors.push(e);
		final file = new FileInfo(fileName != null ? fileName : module, module, result.program);
		files.push(file);
		byPath.set(file.path, file);
		for (d in directives(file.program.body)) {
			switch d.stmt {
				case SDirective(name, arg):
					if (!KNOWN_DIRECTIVES.contains(name)) {
						final hint = editDistance(name, "import") <= 2 ? " (did you mean #import?)" : "";
						report.warn('Unknown directive #$name$hint; it is ignored', d.pos);
					} else if (name == "import" && arg == null) {
						report.error("#import needs a file path, e.g. #import \"./Other.fz\"", d.pos);
					}
				case _:
			}
		}
		return file;
	}

	/** The class a declaration made, or null (a declaration this project did not collect). */
	public function classOf(decl:ClassDecl):Null<ClassInfo>
		return classByDecl.get(decl);

	/**
	 * Parse results by file name, kept between projects: a file whose text has not changed
	 * since it was last parsed (a large import such as Sunaba's bindings, checked again on
	 * every keystroke in an editor) is not parsed again. Safe because nothing changes a
	 * program once it is parsed: checkers keep what they work out in tables of their own.
	 * Only files of at least `PARSE_CACHE_MIN` characters are kept.
	 */
	static final parseCache = new Map<String, {src:String, result:Parser.ParseResult}>();

	public static var PARSE_CACHE_MIN = 20000;

	static function parse(src:String, fileName:String):Parser.ParseResult {
		if (src.length < PARSE_CACHE_MIN)
			return Parser.parseString(src, fileName);
		final cached = parseCache.get(fileName);
		if (cached != null && cached.src == src)
			return cached.result;
		final result = Parser.parseString(src, fileName);
		parseCache.set(fileName, {src: src, result: result});
		return result;
	}

	function moduleNameFor(full:String):String {
		var rel = Paths.withoutExtension(full);
		final root = rootDir != null ? rootDir : FileIO.cwd();
		if (root == "" || root == ".") {
			if (Paths.isAbsolute(rel) || StringTools.startsWith(rel, ".."))
				rel = Paths.withoutDirectory(rel);
		} else if (StringTools.startsWith(rel.toLowerCase(), (StringTools.endsWith(root, "/") ? root : root + "/").toLowerCase())) {
			rel = rel.substr(StringTools.endsWith(root, "/") ? root.length : root.length + 1);
		} else {
			rel = Paths.withoutDirectory(rel);
		}
		// '.' separates directories in module names (as in Lua's require)
		return [for (part in rel.split("/")) sanitize(part)].join(".");
	}

	static function sanitize(part:String):String {
		final b = new StringBuf();
		for (i in 0...part.length) {
			final c = part.charCodeAt(i);
			final ok = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code
				|| c == "-".code;
			b.addChar(ok ? c : "_".code);
		}
		return b.toString();
	}

	public static function directives(body:Array<Stmt>):Array<Stmt> {
		final out = [];
		for (s in body) {
			switch s.stmt {
				case SDirective(_, _): out.push(s);
				case SNamespace(_, inner, _): for (d in directives(inner)) out.push(d);
				case _:
			}
		}
		return out;
	}

	// ------------------------------------------------------------------ analysis

	/** Collects declarations from every file, then resolves `using`s and superclasses. Runs once. */
	public function analyze() {
		if (analyzed)
			return;
		analyzed = true;
		for (f in files)
			for (s in f.program.body)
				collect(s, rootNs, f);
		for (f in files)
			resolveUsings(f);
		for (c in classes)
			if (!c.isBuiltin)
				resolveSuper(c);
	}

	function defineNamespace(parent:NsInfo, name:String):NsInfo {
		switch parent.members.get(name) {
			case SymNamespace(ns):
				return ns;
			case _:
		}
		final full = parent.name == "" ? name : parent.name + "." + name;
		final ns = new NsInfo(full, name, parent);
		parent.members.set(name, SymNamespace(ns));
		return ns;
	}

	function define(ns:NsInfo, name:String, sym:Sym, pos:Position) {
		final builtinClass = switch ns.members.get(name) {
			case SymClass(c): c.isBuiltin;
			case _: false;
		}
		if (ns.members.exists(name) && !builtinClass) { // a program may redefine a builtin class
			final what = ns.name == "" ? "the global scope" : 'namespace ${ns.name}';
			report.warn('Duplicate declaration of \'$name\' in $what; the later one wins', pos);
		}
		ns.members.set(name, sym);
	}

	function collect(s:Stmt, ns:NsInfo, file:FileInfo) {
		switch s.stmt {
			case SNamespace(path, body, _):
				var inner = ns;
				for (part in path) {
					switch inner.members.get(part) {
						case null | SymNamespace(_):
						case _: report.error('\'$part\' is already declared and is not a namespace', s.pos);
					}
					inner = defineNamespace(inner, part);
				}
				for (x in body)
					collect(x, inner, file);
			case SVar(v):
				define(ns, v.name, SymVar({decl: v, ctx: {file: file, ns: ns}}), v.pos);
			case SFunc(f):
				define(ns, f.name, SymFunc({decl: f, ctx: {file: file, ns: ns}}), f.pos);
			case SClass(decl):
				final c = new ClassInfo(decl, ns, file);
				c.isForeign = decl.foreign == true;
				annotations(c);
				for (m in decl.members) {
					switch m.kind {
						case FVar(v):
							addMember(c, v.name, v.modifiers.contains(MStatic), MField(v), m.pos);
						case FFunc(f) if (f.op != null):
							c.operators.push({
								decl: f,
								op: f.op,
								unary: f.op == "-" && f.params.length == 0,
								method: null,
								isStatic: f.modifiers.contains(MStatic),
								owner: c
							});
						case FFunc(f):
							addMember(c, f.name, f.modifiers.contains(MStatic), MMethod(f), m.pos);
							if (f.property != null)
								addProperty(c, f, m.pos);
							if (f.meta != null)
								methodAnnotations(c, f);
						case FConstructor(_, params, body):
							if (c.ctor != null)
								report.error('Class ${c.name} has more than one constructor', m.pos);
							c.ctor = {params: params, body: body, pos: m.pos};
						case FClass(inner):
							report.error('Nested classes are not supported (${inner.name})', m.pos);
					}
				}
				classes.push(c);
				classByDecl.set(decl, c);
				define(ns, decl.name, SymClass(c), decl.pos);
			case _:
		}
	}

	/** `@require("module")`: where a foreign class comes from. It is the only annotation. */
	function annotations(c:ClassInfo) {
		if (c.decl.meta == null)
			return;
		for (a in c.decl.meta) {
			switch a.name {
				case "require":
					if (!c.isForeign) {
						report.error('@require is only for foreign classes: use var ${c.name} := require(...) for a Lua class without declared members', a.pos);
						continue;
					}
					switch a.args {
						case [{expr: EConst(CString(path))}]:
							if (c.requirePath != null)
								report.error('Class ${c.name} has more than one @require', a.pos);
							c.requirePath = path;
						case _:
							report.error('@require takes one string: the module to load, e.g. @require("sunaba.core.BaseClass")', a.pos);
					}
				case _:
					report.error('Unknown annotation @${a.name}', a.pos);
			}
		}
	}

	/** `@op(A + B)`, `@op(-A)`: the method is what the operator does. It is a method's only annotation. */
	function methodAnnotations(c:ClassInfo, f:FuncDecl) {
		for (a in f.meta) {
			if (a.name != "op") {
				report.error('Unknown annotation @${a.name}', a.pos);
				continue;
			}
			final found = switch a.args {
				case [{expr: EBinop(op, {expr: EIdent("A")}, {expr: EIdent("B")})}]: {op: op, unary: false};
				case [{expr: EAssign(op, {expr: EIdent("A")}, {expr: EIdent("B")})}]: {op: op, unary: false};
				case [{expr: EUnop(op, _, {expr: EIdent("A")})}]: {op: op, unary: true};
				case _: null;
			}
			if (found == null) {
				report.error("@op takes an operator between A and B, or before A: @op(A + B), @op(-A)", a.pos);
				continue;
			}
			final problem = found.unary && found.op != "-" ? 'Operator ${found.op} cannot be declared: the only prefix operator that can be is -' : Operators.undeclarable(found.op);
			if (problem != null) {
				report.error(problem, a.pos);
				continue;
			}
			c.operators.push({
				decl: f,
				op: found.op,
				unary: found.unary,
				method: f.name,
				isStatic: f.modifiers.contains(MStatic),
				owner: c
			});
		}
	}

	function addMember(c:ClassInfo, name:String, isStatic:Bool, kind:MemberKind, pos:Position) {
		if (c.members.exists(name)) {
			report.error('Duplicate member \'$name\' in class ${c.name}', pos);
			return; // the first declaration stays
		}
		c.members.set(name, {name: name, isStatic: isStatic, kind: kind, owner: c});
	}

	/** Adds a getter or setter to its property, made by the first of the two. */
	function addProperty(c:ClassInfo, f:FuncDecl, pos:Position) {
		final name = f.property;
		final isGetter = StringTools.startsWith(f.name, "get_");
		final isStatic = f.modifiers.contains(MStatic);
		final existing = c.members.get(name);
		if (existing == null) {
			c.members.set(name, {name: name, isStatic: isStatic, kind: isGetter ? MProperty(f, null) : MProperty(null, f), owner: c});
			return;
		}
		switch existing.kind {
			case MProperty(g, s):
				if ((isGetter ? g : s) != null)
					return; // reported as a duplicate get_x or set_x
				if (existing.isStatic != isStatic)
					report.error('The getter and setter of \'$name\' must both be static, or neither', pos);
				existing.kind = isGetter ? MProperty(f, s) : MProperty(g, f);
			case _:
				report.error('Duplicate member \'$name\' in class ${c.name}', pos);
		}
	}

	function resolveUsings(f:FileInfo) {
		function visit(body:Array<Stmt>) {
			for (s in body) {
				switch s.stmt {
					case SUsing(path):
						if (path[path.length - 1] == "*")
							path = path.slice(0, path.length - 1);
						switch resolvePathFrom(rootNs, path) {
							case null:
								report.warn('Unknown namespace or class \'${path.join(".")}\' in using (is its file #imported?)', s.pos);
							case sym:
								f.usings.push(sym);
						}
					case SNamespace(_, inner, _):
						visit(inner);
					case _:
				}
			}
		}
		visit(f.program.body);
	}

	function resolveSuper(c:ClassInfo) {
		final hint = c.decl.superClass;
		if (hint == null)
			return;
		switch hint {
			case TPath(path, _):
				switch resolvePath(path, c.ctx) {
					case SymVar(_) if (c.isForeign):
						report.error('Foreign class ${c.name} can only extend another foreign class, not the variable \'${path.join(".")}\'', c.decl.pos);
					case SymVar(v):
						// a Lua class, e.g. `var App := require("sunaba.App");`
						if (!isRequireVar(v.decl))
							report.error('Class ${c.name} extends variable \'${path.join(".")}\', which must be initialized with require(...) so it is ready before classes are created', c.decl.pos);
						c.foreignSuper = v;
					case SymClass(sup) if (c.isForeign && !sup.isForeign):
						report.error('Foreign class ${c.name} can only extend another foreign class, not ${sup.name}', c.decl.pos);
					case SymClass(sup):
						if (sup.isSubclassOf(c))
							report.error('Class ${c.name} cannot extend ${sup.name}: inheritance cycle', c.decl.pos);
						else
							c.superClass = sup;
					case null:
						report.error('Unknown superclass \'${path.join(".")}\' for class ${c.name}', c.decl.pos);
					case _:
						report.error('\'${path.join(".")}\' is not a class and cannot be extended', c.decl.pos);
				}
			case TArray(_):
				report.error('Class ${c.name} cannot extend an array type', c.decl.pos);
			case TFunc(_, _):
				report.error('Class ${c.name} cannot extend a function type', c.decl.pos);
		}
	}

	/** `var X := require("...");`: set up before classes, like #import. */
	public static function isRequireVar(v:VarDecl):Bool {
		return v.init != null && switch v.init.expr {
			case ECall({expr: EIdent("require")}, [{expr: EConst(CString(_))}]): true;
			case _: false;
		}
	}

	/** For `new App(...)` and `x is App`: the require variable a type name refers to, or null. */
	public function luaClassVar(type:Null<TypeHint>, ctx:Ctx):Null<VarInfo> {
		return switch type {
			case TPath(path, params) if (params.length == 0):
				switch resolvePath(path, ctx) {
					case SymVar(v) if (isRequireVar(v.decl)): v;
					case _: null;
				}
			case _: null;
		}
	}

	// ------------------------------------------------------------------ lookup

	static function memberOf(sym:Sym, name:String):Null<Sym> {
		return switch sym {
			case SymNamespace(ns): ns.members.get(name);
			case _: null;
		}
	}

	function resolvePathFrom(start:NsInfo, path:Array<String>):Null<Sym> {
		var sym = start.members.get(path[0]);
		for (i in 1...path.length) {
			if (sym == null)
				return null;
			sym = memberOf(sym, path[i]);
		}
		return sym;
	}

	/** Looks up a name visible from `ctx`: enclosing namespaces, then `using`s, then builtins. */
	public function lookup(name:String, ctx:Ctx):Null<Sym> {
		var ns = ctx.ns;
		while (ns != null) {
			final s = ns.members.get(name);
			if (s != null)
				return s;
			ns = ns.parent;
		}
		for (u in ctx.file.usings) {
			switch u {
				case SymNamespace(uns):
					final s = uns.members.get(name);
					if (s != null)
						return s;
				case SymClass(c) if (c.name == name):
					return u;
				case SymBuiltin(n, _) if (n == name):
					return u;
				case _:
			}
		}
		return GLOBAL_BUILTINS.get(name);
	}

	public function resolvePath(path:Array<String>, ctx:Ctx):Null<Sym> {
		var sym = lookup(path[0], ctx);
		for (i in 1...path.length) {
			if (sym == null)
				return null;
			sym = memberOf(sym, path[i]);
		}
		return sym;
	}

	/**
	 * Resolves a type annotation. Any/Object and unknown types give `null`; an unknown type is
	 * reported when `reportPos` is set (as an error when `asError`).
	 */
	public function resolveType(t:Null<TypeHint>, ctx:Ctx, ?reportPos:Position, asError = false):Null<Ty> {
		if (t == null)
			return null;
		switch t {
			case TArray(of):
				return TyArray(resolveType(of, ctx, reportPos, asError));
			case TFunc(args, ret):
				// Any (null) becomes TyAny here: a function type is checker-only, and keeps its parts.
				inline function any(t:Null<Ty>):Ty
					return t == null ? TyAny : t;
				return TyFun([for (a in args) any(resolveType(a, ctx, reportPos, asError))], args.length,
					any(resolveType(ret, ctx, reportPos, asError)), false);
			case TPath([name], []) if (ctx.typeParams != null && ctx.typeParams.exists(name)):
				return TyParam(ctx.typeParams.get(name));
			case TPath(path, params):
				final p = [for (x in params) resolveType(x, ctx, reportPos, asError)];
				var builtinName:Null<String> = null;
				switch resolvePath(path, ctx) {
					case SymClass(c):
						return TyClass(c);
					case SymVar(v) if (path.length > 0 && isRequireVar(v.decl) && p.length == 0):
						return null; // a Lua class: Any
					case SymBuiltin(n, _):
						builtinName = n;
					case null if (path.length == 1):
						builtinName = path[0];
					case _:
				}
				if (builtinName != null) {
					switch builtinName {
						case "String": return TyString;
						case "Int" | "Long": return TyInt;
						case "Float" | "Double" | "Number": return TyFloat;
						case "Bool": return TyBool;
						case "Void": return TyVoid;
						case "Any" | "Object" | "Dynamic": return null;
						case "Array": return TyArray(p[0]);
						case "Dictionary" | "Map": return TyDict(p[0], p[1]);
						case "Class": return TyClassOf(p[0] == null ? TyAny : p[0]);
						case "Func": return anyFunc();
						case _:
					}
				}
				if (reportPos != null) {
					final msg = 'Unknown type \'${path.join(".")}\'';
					asError ? report.error(msg, reportPos) : report.warn(msg, reportPos);
				}
				return null;
		}
	}

	/** `Func`: any function. It takes any arguments and returns Any. */
	public static function anyFunc():Ty
		return TyFun([], 0, TyAny, true);

	public static function isAnyFunc(t:Ty):Bool {
		return switch t {
			case TyFun(ps, 0, TyAny, true): ps.length == 0;
			case _: false;
		}
	}

	/**
	 * The type parameters of generic function `f`, declared in `ctx`. Each declaration has one
	 * set, made the first time it is asked for, so the same `T` is the same TypeParamInfo
	 * wherever it is seen.
	 */
	public function typeParamsOf(f:FuncDecl, ctx:Ctx):Array<TypeParamInfo> {
		return f.typeParams == null || f.typeParams.length == 0 ? [] : genericInfo(f, ctx).infos;
	}

	/** `ctx` with `f`'s type parameters added, for the types in `f`'s signature and body. */
	public function genericCtx(f:FuncDecl, ctx:Ctx):Ctx {
		return f.typeParams == null || f.typeParams.length == 0 ? ctx : genericInfo(f, ctx).ctx;
	}

	function genericInfo(f:FuncDecl, ctx:Ctx):{infos:Array<TypeParamInfo>, ctx:Ctx} {
		final map = ctx.typeParams != null ? ctx.typeParams.copy() : new Map<String, TypeParamInfo>();
		final inner:Ctx = {file: ctx.file, ns: ctx.ns, typeParams: map};
		var infos = typeParamsByDecl.get(f);
		final fresh = infos == null;
		if (fresh) {
			infos = [for (tp in f.typeParams) new TypeParamInfo(tp.name)];
			typeParamsByDecl.set(f, infos);
		}
		for (i in infos)
			map.set(i.name, i);
		if (fresh)
			for (i in 0...infos.length)
				infos[i].constraint = resolveType(f.typeParams[i].constraint, inner);
		return {infos: infos, ctx: inner};
	}

	/** True when a type annotation names something that exists (Any counts). */
	public function isKnownType(t:TypeHint, ctx:Ctx):Bool {
		return switch t {
			case TArray(of): isKnownType(of, ctx);
			case TFunc(args, ret): args.foreach(x -> isKnownType(x, ctx)) && isKnownType(ret, ctx);
			case TPath(path, params):
				if (!params.foreach(x -> isKnownType(x, ctx)))
					false;
				else if (resolveType(TPath(path, []), ctx) != null || luaClassVar(TPath(path, []), ctx) != null)
					true;
				else
					path.length == 1 && ["Any", "Object", "Dynamic"].contains(path[0]);
		}
	}

	static function editDistance(a:String, b:String):Int {
		var prev = [for (j in 0...b.length + 1) j];
		for (i in 1...a.length + 1) {
			final cur = [i];
			for (j in 1...b.length + 1) {
				final cost = a.charAt(i - 1) == b.charAt(j - 1) ? 0 : 1;
				cur.push(Std.int(Math.min(Math.min(cur[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost)));
			}
			prev = cur;
		}
		return prev[b.length];
	}
}
