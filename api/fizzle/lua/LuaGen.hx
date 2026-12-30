package fizzle.lua;

import fizzle.Ast;
import fizzle.Token;
import fizzle.sema.Operators;
import fizzle.sema.Symbols;

using Lambda;

/** A generated Lua expression. */
private typedef R = {
	var code:String;
	/** Lua precedence of `code` (see LuaGen.OR ... PREFIX). */
	var prec:Int;
	var ty:Null<Ty>;
	/** Set when the expression names a namespace, class, function or builtin directly. */
	var ?sym:Sym;
	/** Return type when the expression is a known function. */
	var ?ret:Null<Ty>;
	/** An unqualified instance method of the enclosing class: call it as `self:name(...)`. */
	var ?selfMethod:Bool;
}

private typedef Local = {
	var lua:String;
	var ty:Null<Ty>;
	var ?ret:Null<Ty>;
}

/** Lua 5.1 has no `continue`: loops that use it wrap their body in `repeat ... until true`. */
private typedef Loop = {
	var wrapper:Bool;
	/** Flag set by `break` inside the wrapper, checked after it. */
	var brk:Null<String>;
}

private typedef Item = {
	var stmt:Stmt;
	var ns:NsInfo;
}

/** Generates the Lua module for one fizzle file. Created by LuaTranspiler. */
class LuaGen {
	// Lua operator precedence, low to high.
	static inline final OR = 1;
	static inline final AND = 2;
	static inline final CMP = 3;
	static inline final CONCAT = 4;
	static inline final ADD = 5;
	static inline final MUL = 6;
	static inline final UNARY = 7;
	/** Literals, table constructors, functions: not usable before `.`, `:`, `[` or `(` without parens. */
	static inline final ATOM = 9;
	/** Names, calls, indexing, parenthesized expressions. */
	static inline final PREFIX = 10;

	static inline final TRY_RETURN = 1;
	static inline final TRY_BREAK = 2;
	static inline final TRY_CONTINUE = 3;

	static final DICT_METHODS = ["keys", "values", "count", "containsKey", "remove", "clear"];

	final t:LuaTranspiler;
	final file:FileInfo;
	var lines:Array<String> = [];
	/** Newlines inside entries of `lines` (anonymous functions spanning lines): see `line`. */
	var extraLines = 0;
	/** Source line just before `lines[0]`: 0, or where an anonymous function being generated starts, less one. */
	var lineBase = 0;
	/**
	 * After an anonymous function, until the statement holding it is emitted: the line its code
	 * ends on, where the code of a following one in the same statement continues. -1 otherwise.
	 */
	var lambdaEnd = -1;
	var indent = 0;
	/** Source line the next output belongs on (see `line`). */
	var target = 1;
	/** Nesting depth of generated functions; 0 inside a top-level item's wrapper. */
	var fnDepth = 0;
	/**
	 * After `generate`: how many Lua lines hold the file's own code, each on its source line.
	 * The lines after them run the items (see `generate`) and come from no source line.
	 */
	public var mappedLines(default, null) = 0;

	var ctx:Ctx;
	var cls:Null<ClassInfo> = null;
	var staticCtx = false;
	var scopes:Array<Map<String, Local>> = [];
	var loops:Array<Loop> = [];
	/**
	 * Enclosing try statements of the current function, as the loop depth at each. Their bodies
	 * run inside pcall'd functions, so return/break/continue there become `return code, value`
	 * (see TRY_RETURN etc.) and are carried out after the pcall.
	 */
	var tryFrames:Array<Int> = [];
	var tempId = 0;

	public function new(t:LuaTranspiler, file:FileInfo) {
		this.t = t;
		this.file = file;
		this.ctx = {file: file, ns: t.rootNs};
	}

	// ================================================================== module layout

	/**
	 * Output is line-aligned: every statement starts on the Lua line with the same number as its
	 * fizzle line, so Lua errors and tracebacks point at the right .fz line. Extra Lua code for
	 * a line goes on that same line. Top-level items keep their place by being wrapped in
	 * functions (`__def[k]`); a dispatcher at the end runs them in hoisted order: imports and
	 * `var X := require(...)` declarations, classes
	 * (superclasses first), functions, then variables and statements in source order.
	 */
	public function generate():String {
		scopes.push(new Map());
		final items:Array<Item> = [];
		final namespaces:Array<NsInfo> = [];
		flatten(file.program.body, t.rootNs, items, namespaces);

		target = 1;
		line('local __fz = require("${LuaRuntime.MODULE_NAME}")');
		final madeNs = new Map<String, Bool>();
		function ensureNs(ns:NsInfo) {
			if (ns.parent == null || madeNs.exists(ns.name))
				return;
			ensureNs(ns.parent);
			madeNs.set(ns.name, true);
			line('${LuaNames.ns(ns)} = ${LuaNames.ns(ns)} or {}');
		}
		for (ns in namespaces)
			ensureNs(ns);
		line("local __def = {}");

		// what each item emits; null for items that emit nothing
		final classOf = new Map<Int, ClassInfo>();
		final kindOf:Array<Null<Int>> = []; // 0 import, 1 class, 2 function, 3 other
		for (i in 0...items.length) {
			final it = items[i];
			kindOf.push(switch it.stmt.stmt {
				case SDirective("import", arg) if (arg != null): 0;
				case SDirective(_, _) | SUsing(_): null;
				case SClass(decl):
					final c = t.project.classOf(decl);
					if (c != null && !c.isForeign) classOf.set(i, c);
					c != null && !c.isForeign ? 1 : null; // a foreign class already exists in Lua
				case SFunc(_): 2;
				case SVar(v) if (fizzle.sema.Project.isRequireVar(v)): 0; // `var X := require(...)`: ready before classes
				case SVar(v):
					ctx = {file: file, ns: it.ns};
					(v.init != null || defaultValue(t.resolveType(v.type, ctx)) != null) ? 3 : null;
				case _: 3;
			});
		}

		// execution order
		final order:Array<Int> = [];
		for (i in 0...items.length)
			if (kindOf[i] == 0)
				order.push(i);
		final fileClasses = [for (i in 0...items.length) if (kindOf[i] == 1) i];
		function visit(i:Int) {
			if (order.contains(i))
				return;
			final sup = classOf.get(i).superClass;
			for (j in fileClasses)
				if (classOf.get(j) == sup)
					visit(j);
			order.push(i);
		}
		for (i in fileClasses)
			visit(i);
		for (k in [2, 3])
			for (i in 0...items.length)
				if (kindOf[i] == k)
					order.push(i);

		// items in source order, each in its wrapper
		for (i in 0...items.length) {
			if (kindOf[i] == null)
				continue;
			final it = items[i];
			ctx = {file: file, ns: it.ns};
			at(it.stmt.pos);
			line('__def[${order.indexOf(i) + 1}] = function()');
			indent++;
			switch it.stmt.stmt {
				case SDirective(name, arg):
					directive(name, arg, it.stmt.pos);
				case SClass(_):
					emitClass(classOf.get(i));
				case SFunc(f):
					inGeneric(f, () -> emitFunction(LuaNames.member(it.ns, f.name), false, f.params, f.body, f.ret, f.pos));
				case SVar(v):
					final ty = v.type != null ? t.resolveType(v.type, ctx, v.pos) : null;
					final init = v.init != null ? exprR(v.init) : null;
					line('${LuaNames.member(it.ns, v.name)} = ${init != null ? init.code : defaultValue(ty)}');
				case _:
					statementInBlock(it.stmt, true);
			}
			indent--;
			line("end");
		}

		mappedLines = lines.length + extraLines;
		target = lines.length + extraLines + 1;
		line('for __i = 1, ${order.length} do local __stop, __value = __def[__i]() if __stop then return __value end end');
		target = lines.length + extraLines + 1;
		line('-- Generated by fizzle from ${fizzle.sema.Paths.withoutDirectory(file.path)}. Do not edit.');
		return lines.join("\n") + "\n";
	}

	function flatten(body:Array<Stmt>, ns:NsInfo, items:Array<Item>, namespaces:Array<NsInfo>) {
		for (s in body) {
			switch s.stmt {
				case SNamespace(path, inner, _):
					var sub = ns;
					for (part in path) {
						switch sub.members.get(part) {
							case SymNamespace(n): sub = n;
							case _:
						}
					}
					namespaces.push(sub);
					flatten(inner, sub, items, namespaces);
				case _:
					items.push({stmt: s, ns: ns});
			}
		}
	}

	function directive(name:String, arg:Null<String>, pos:Position) {
		if (name == "import" && arg != null) {
			var module = file.imports.get(arg);
			if (module == null)
				module = fizzle.sema.Paths.withoutExtension(fizzle.sema.Paths.withoutDirectory(arg));
			line('require(${LuaNames.quote(module)})');
		}
		// other directives were already reported by Project
	}

	// ================================================================== declarations

	/** Lua expression for the superclass of `c`: a fizzle class, or a variable holding a Lua class. */
	function superExpr(c:ClassInfo):Null<String> {
		if (c.superClass != null)
			return LuaNames.cls(c.superClass);
		if (c.foreignSuper != null)
			return LuaNames.member(c.foreignSuper.ctx.ns, c.foreignSuper.decl.name);
		return null;
	}

	/** Name of the constructor function in classes like `c`: `__init`, or `super` for prototype-style classes. */
	static function ctorName(c:ClassInfo):String
		return c.hasForeignAncestor() ? "super" : "__init";

	/**
	 * Class members are emitted in source order, each on its own line. A class extending a Lua
	 * class (directly or through a superclass) is prototype-style (see __fz.extend): instance
	 * methods go in `Class.prototype` and the constructor is `Class.super`.
	 */
	function emitClass(c:ClassInfo) {
		final prevCls = cls, prevStatic = staticCtx, prevCtx = ctx;
		cls = c;
		ctx = c.ctx;
		final name = LuaNames.cls(c);
		final foreign = c.hasForeignAncestor();
		final base = superExpr(c);
		final init = ctorName(c);
		// owner of instance methods
		final methods = foreign ? "__p" : name;

		at(c.decl.pos);
		if (foreign)
			line('$name = __fz.extend(${LuaNames.quote(c.qualifiedName)}, $base) local __p = $name.prototype');
		else
			line('$name = __fz.class(${LuaNames.quote(c.qualifiedName)}${base != null ? ", " + base : ""})');

		// Instance field initializers run in __init, in declaration order. Each is a small
		// function kept on its field's line.
		final hasFields = c.decl.members.exists(m -> switch m.kind {
			case FVar(v): !v.modifiers.contains(MStatic) && (v.init != null || defaultValue(t.resolveType(v.type, ctx)) != null);
			case _: false;
		});
		final initFields = "for __i = 1, #__fields do __fields[__i](self) end";
		if (hasFields)
			line("local __fields = {}");
		// With a Lua ancestor, fields are set before the base constructor runs, as Haxe does:
		// Sunaba's App constructor calls init(), which must see them.
		if (c.ctor == null && hasFields) {
			staticCtx = false;
			emitFunctionWith(name, init, true, [], true, () -> {
				if (foreign)
					line(initFields);
				if (base != null)
					line('$base.$init(self, ...)');
				if (!foreign)
					line(initFields);
			});
		}

		for (m in c.decl.members) {
			at(m.pos);
			switch m.kind {
				case FVar(v):
					final isStatic = v.modifiers.contains(MStatic);
					staticCtx = isStatic;
					final ty = t.resolveType(v.type, ctx, v.pos);
					final value = v.init != null ? exprR(v.init).code : defaultValue(ty);
					if (value == null)
						continue;
					if (isStatic)
						line('$name${LuaNames.field(v.name)} = $value');
					else
						line('__fields[#__fields + 1] = function(self) self${LuaNames.field(v.name)} = $value end');
				case FConstructor(_, params, body):
					staticCtx = false;
					final callSuper = base != null && !body.exists(stmtHasSuperCall);
					emitFunctionWith(name, init, true, params, false, () -> {
						if (hasFields && foreign)
							line(initFields);
						if (callSuper)
							line('$base.$init(self)');
						if (hasFields && !foreign)
							line(initFields);
						statements(body);
					});
				case FFunc(f) if (f.op != null):
					staticCtx = f.modifiers.contains(MStatic);
					final method = Operators.methodName(t.project, c.operators.find(o -> o.decl == f));
					emitFunctionWith(staticCtx ? name : methods, method, !staticCtx, f.params, false, () -> statements(f.body));
				case FFunc(f):
					staticCtx = f.modifiers.contains(MStatic);
					inGeneric(f, () -> {
						t.resolveType(f.ret, ctx, f.pos);
						emitFunctionWith(staticCtx ? name : methods, f.name, !staticCtx, f.params, false, () -> statements(f.body));
					});
				case FClass(_):
			}
		}
		for (o in Operators.mostSpecificFirst(t.project, c)) {
			final args = [name, LuaNames.quote(Operators.event(o)), LuaNames.quote(Operators.methodName(t.project, o))];
			final types = o.decl.params.map(operandType);
			types.reverse(); // the right operand, then the left one of a static operator
			line('__fz.operator(${args.concat(types).join(", ")})');
		}

		cls = prevCls;
		staticCtx = prevStatic;
		ctx = prevCtx;
	}

	/** An operator's parameter type for __fz.operator. The class may be declared later, so it is a function. */
	function operandType(prm:Param):String {
		if (prm.type == null)
			return '"Any"';
		final ref = typeRef(prm.type, prm.pos);
		return StringTools.startsWith(ref, '"') ? ref : 'function() return $ref end';
	}

	/** Runs `fn` with generic function `f`'s type parameters in scope. */
	function inGeneric(f:FuncDecl, fn:() -> Void) {
		final saved = ctx;
		ctx = t.project.genericCtx(f, ctx);
		fn();
		ctx = saved;
	}

	/** A namespace-level or global function. */
	function emitFunction(target:String, isLocal:Bool, params:Array<Param>, body:Array<Stmt>, ret:Null<TypeHint>, pos:Position) {
		t.resolveType(ret, ctx, pos);
		final names = paramNames(params, false);
		if (isLocal)
			line('local function $target(${names.join(", ")})');
		else if (LuaNames.isNamePath(target))
			line('function $target(${names.join(", ")})');
		else
			line('$target = function(${names.join(", ")})');
		functionBody(params, () -> statements(body));
	}

	/** A class method (`isMethod`: takes `self`) or static function. */
	function emitFunctionWith(owner:String, name:String, isMethod:Bool, params:Array<Param>, varargs:Bool, body:() -> Void) {
		final names = paramNames(params, varargs);
		if (LuaNames.isNamePath(owner) && !LuaNames.isKeyword(name)) {
			line('function $owner${isMethod ? ":" : "."}$name(${names.join(", ")})');
		} else {
			if (isMethod)
				names.unshift("self");
			line('$owner${LuaNames.field(name)} = function(${names.join(", ")})');
		}
		functionBody(params, body);
	}

	function paramNames(params:Array<Param>, varargs:Bool):Array<String> {
		final names = [for (p in params) LuaNames.local(p.name)];
		if (varargs)
			names.push("...");
		return names;
	}

	function functionBody(params:Array<Param>, body:() -> Void) {
		final savedLoops = loops, savedTries = tryFrames;
		loops = [];
		tryFrames = [];
		scopes.push(new Map());
		fnDepth++;
		indent++;
		for (p in params) {
			final lua = declare(p.name, t.resolveType(p.type, ctx, p.pos));
			if (p.defaultValue != null)
				line('if $lua == nil then $lua = ${exprR(p.defaultValue).code} end');
		}
		body();
		indent--;
		fnDepth--;
		scopes.pop();
		loops = savedLoops;
		tryFrames = savedTries;
		line("end");
	}

	// ================================================================== statements

	function statements(stmts:Array<Stmt>) {
		for (i in 0...stmts.length)
			statementInBlock(stmts[i], i == stmts.length - 1);
	}

	/** Lua only allows `return` and `break` as the last statement of a block. */
	function statementInBlock(s:Stmt, isLast:Bool) {
		at(s.pos);
		final terminator = switch s.stmt {
			case SReturn(_) | SBreak | SContinue: true;
			case _: false;
		}
		if (terminator && !isLast) {
			line("do");
			indent++;
			statement(s);
			indent--;
			line("end");
		} else {
			statement(s);
		}
	}

	function statement(s:Stmt) {
		at(s.pos);
		switch s.stmt {
			case SVar(v):
				final declared = v.type != null ? t.resolveType(v.type, ctx, v.pos) : null;
				final init = v.init != null ? exprR(v.init) : null;
				final ty = declared != null ? declared : (init != null ? init.ty : null);
				final lua = declare(v.name, ty);
				final value = init != null ? init.code : defaultValue(ty);
				line('local $lua' + (value != null ? ' = $value' : ""));

			case SFunc(f):
				final lua = declare(f.name, null, t.resolveType(f.ret, t.project.genericCtx(f, ctx)));
				inGeneric(f, () -> emitFunction(lua, true, f.params, f.body, f.ret, f.pos));

			case SClass(c):
				t.error('Class ${c.name} must be declared at the top level or directly in a namespace', s.pos);

			case SNamespace(_, _, _):
				t.error("A namespace cannot be declared inside a block", s.pos);

			case SUsing(_):
				t.warn("'using' inside a block is ignored; put it at the top of the file", s.pos);

			case SDirective(name, arg):
				directive(name, arg, s.pos);

			case SExpr(e):
				exprStatement(e);

			case SBlock(body):
				line("do");
				block(body);
				line("end");

			case SIf(cond, then, otherwise):
				line('if ${exprR(cond).code} then');
				body(then);
				var o = otherwise;
				while (o != null) {
					switch o.stmt {
						case SIf(c2, t2, o2):
							at(o.pos);
							line('elseif ${exprR(c2).code} then');
							body(t2);
							o = o2;
						case _:
							at(o.pos);
							line("else");
							body(o);
							o = null;
					}
				}
				line("end");

			case SWhile(cond, b):
				line('while ${exprR(cond).code} do');
				loopBody(b, null);
				line("end");

			case SFor(init, cond, update, b):
				if (init != null) {
					line("do");
					indent++;
				}
				scopes.push(new Map());
				if (init != null)
					statement(init);
				line('while ${cond != null ? exprR(cond).code : "true"} do');
				loopBody(b, update);
				line("end");
				scopes.pop();
				if (init != null) {
					indent--;
					line("end");
				}

			case SForeach(v, iterable, b):
				final it = exprR(iterable);
				final elemTy = v.type != null ? t.resolveType(v.type, ctx, v.pos) : switch it.ty {
					case TyArray(e): e;
					case TyDict(k, _): k;
					case TyString: TyString;
					case _: null;
				}
				scopes.push(new Map());
				final lua = declare(v.name, elemTy);
				line('for _, $lua in __fz.iter(${it.code}) do');
				loopBody(b, null);
				line("end");
				scopes.pop();

			case SReturn(e) if (tryFrames.length > 0):
				line(e == null ? 'return $TRY_RETURN' : 'return $TRY_RETURN, ${exprR(e).code}');

			case SReturn(e) if (fnDepth == 0):
				// top level: tell the dispatcher to stop and return this value from the module
				line(e == null ? "return true" : 'return true, ${exprR(e).code}');

			case SReturn({expr: ETernary(cond, a, b)}) if (!alwaysTruthy(a)):
				// avoids the closure an expression-level ternary needs
				line('if ${exprR(cond).code} then return ${exprR(a).code} else return ${exprR(b).code} end');

			case SReturn(e):
				line(e == null ? "return" : 'return ${exprR(e).code}');

			case SBreak:
				if (loops.length == 0)
					t.error("'break' outside of a loop", s.pos);
				else
					jump(false);

			case SContinue:
				if (loops.length == 0)
					t.error("'continue' outside of a loop", s.pos);
				else
					jump(true);

			case SThrow(e):
				line('__fz.throw(${exprR(e).code})');

			case STry(body, catches, fin):
				tryStatement(body, catches, fin);
		}
	}

	/** break or continue of the innermost loop. */
	function jump(isContinue:Bool) {
		if (tryFrames.length > 0 && tryFrames[tryFrames.length - 1] == loops.length) {
			// the loop is outside the enclosing try: let the code after its pcall do it
			line('return ${isContinue ? TRY_CONTINUE : TRY_BREAK}');
			return;
		}
		final l = loops[loops.length - 1];
		if (isContinue) {
			line("break"); // leaves the `repeat ... until true` wrapper
		} else {
			if (l.brk != null)
				line('${l.brk} = true');
			line("break");
		}
	}

	/**
	 * try/catch/finally:
	 *
	 *   do local __s, __k, __v = pcall(function() <body> end)
	 *   if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw)
	 *     if <__e matches clause 1> then local e = __e <clause 1> elseif ... else error(__raw, 0) end
	 *   end, __k) end
	 *   <finally>
	 *   if not __s then error(__k, 0) end
	 *   if __k == 1 then return __v elseif __k == 2 then break ... end end
	 *
	 * The pcall'd functions return (code, value) to ask for a return/break/continue.
	 * __fz.caught turns Lua's own errors into RuntimeError; an unmatched error is rethrown as it was.
	 */
	function tryStatement(body:Array<Stmt>, catches:Array<CatchClause>, fin:Null<Array<Stmt>>) {
		final all = body.concat([for (c in catches) for (x in c.body) x]);
		final usesReturn = all.exists(hasReturn);
		final usesBreak = all.exists(x -> hasJump(x, false));
		final usesContinue = all.exists(x -> hasJump(x, true));

		line("do local __s, __k, __v = pcall(function()");
		tryFrames.push(loops.length);
		block(body);
		line("end)");

		if (catches.length > 0) {
			at(catches[0].pos);
			line("if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw)");
			indent++;
			var catchAll = false;
			for (i in 0...catches.length) {
				final c = catches[i];
				if (catchAll)
					break; // unreachable; the checker warns
				at(c.pos);
				final ty = c.type != null ? t.resolveType(c.type, ctx, c.pos) : null;
				catchAll = (ty == null || ty == TyAny) && t.project.luaClassVar(c.type, ctx) == null;
				final head = catchAll ? (i == 0 ? "do" : "else") : '${i == 0 ? "if" : "elseif"} __fz.is(__e, ${typeRef(c.type, c.pos)}) then';
				scopes.push(new Map());
				final lua = declare(c.name, ty);
				line('$head local $lua = __e');
				indent++;
				statements(c.body);
				indent--;
				scopes.pop();
			}
			if (!catchAll)
				line("else error(__raw, 0)");
			line("end");
			indent--;
			line("end, __k) end");
		}
		tryFrames.pop();

		if (fin != null)
			block(fin);

		line("if not __s then error(__k, 0) end");
		final actions = [];
		if (usesReturn)
			actions.push({code: TRY_RETURN, kind: 0});
		if (usesBreak)
			actions.push({code: TRY_BREAK, kind: 1});
		if (usesContinue)
			actions.push({code: TRY_CONTINUE, kind: 2});
		for (i in 0...actions.length) {
			line('${i == 0 ? "if" : "elseif"} __k == ${actions[i].code} then');
			switch actions[i].kind {
				case 0:
					if (tryFrames.length > 0)
						line('return $TRY_RETURN, __v');
					else if (fnDepth == 0)
						line("return true, __v");
					else
						line("return __v");
				case 1: jump(false);
				case _: jump(true);
			}
		}
		if (actions.length > 0)
			line("end");
		line("end");
	}

	function block(stmts:Array<Stmt>) {
		scopes.push(new Map());
		indent++;
		statements(stmts);
		indent--;
		scopes.pop();
	}

	/** Body of if/else/loops: a block's statements, or a single statement, in a new scope. */
	function body(s:Stmt) {
		switch s.stmt {
			case SBlock(stmts): block(stmts);
			case _: block([s]);
		}
	}

	function loopBody(b:Stmt, update:Null<Expr>) {
		final hasContinue = hasJump(b, true);
		final info:Loop = {wrapper: hasContinue, brk: hasContinue && hasJump(b, false) ? temp("brk") : null};
		// The body gets its own block when it must not see/shadow the loop's update expression.
		final isolate = info.wrapper || (update != null && declaresLocals(b));
		loops.push(info);
		indent++;
		if (info.brk != null)
			line('local ${info.brk} = false');
		if (isolate) {
			line(info.wrapper ? "repeat" : "do");
			body(b);
			line(info.wrapper ? "until true" : "end");
		} else {
			indent--;
			body(b);
			indent++;
		}
		if (info.brk != null)
			line('if ${info.brk} then break end');
		loops.pop();
		if (update != null)
			exprStatement(update);
		indent--;
	}

	function exprStatement(e:Expr) {
		switch e.expr {
			case EAssign(op, target, value):
				assignStatement(op, target, value, t.project.operatorUses.get(e));
			case EUnop(op = "++" | "--", _, target):
				assignStatement(op == "++" ? "+=" : "-=", target, one(e.pos));
			case ECall(_, _) | ENew(_, _):
				final code = exprR(e).code;
				// A statement starting with '(' could be read as a call on the previous line.
				line(StringTools.startsWith(code, "(") ? ";" + code : code);
			case _:
				line('local _ = ${exprR(e).code}');
		}
	}

	function assignStatement(op:String, target:Expr, value:Expr, ?use:OperatorUse) {
		final lv = prepareTarget(target, op != "=");
		final v = exprR(value);
		final rhs = op == "=" ? v : binop(op.substr(0, op.length - 1), {code: lv.code, prec: PREFIX, ty: lv.ty}, v, use);
		final write = lv.write != null ? lv.write(rhs.code) : '${lv.code} = ${rhs.code}';
		if (lv.pre.length == 0) {
			line(write);
		} else {
			line("do");
			indent++;
			for (p in lv.pre)
				line(p);
			line(write);
			indent--;
			line("end");
		}
	}

	/**
	 * An assignable Lua expression for `target`. With `useTemps`, object and key subexpressions
	 * that may have side effects are first stored in locals (listed in `pre`), so the result can be
	 * both read and written without evaluating them twice.
	 */
	/**
	 * `write`, when set, makes the statement that assigns a value (a setter call); `code` then
	 * reads the current value (a getter call).
	 */
	function prepareTarget(target:Expr, useTemps:Bool):{code:String, ty:Null<Ty>, pre:Array<String>, ?write:String->String} {
		final pre:Array<String> = [];
		function hold(e:Expr, r:R, asPrefix:Bool):String {
			if (!useTemps || isSimple(e))
				return asPrefix ? prefix(r) : r.code;
			final tmp = temp("t");
			pre.push('local $tmp = ${r.code}');
			return tmp;
		}
		switch target.expr {
			case EIdent(name) if (findLocal(name) == null && cls != null && isProperty(cls.findMember(name))):
				final m = cls.findMember(name);
				final r = resolveIdent(name, target.pos);
				final owner = m.isStatic ? LuaNames.cls(m.owner) + "." : "self:";
				final write:String->String = v -> '${owner}set_$name($v)';
				return {code: r.code, ty: r.ty, pre: pre, write: write};
			case EIdent(name):
				final r = resolveIdent(name, target.pos);
				if (r.sym != null && !r.sym.match(SymVar(_)))
					t.error('Cannot assign to \'$name\'', target.pos);
				return {code: r.code, ty: r.ty, pre: pre};
			case EField({expr: ESuper}, name):
				final sm = cls != null && cls.superClass != null ? cls.superClass.findMember(name) : null;
				if (isProperty(sm)) {
					final owner = superOwner();
					final write:String->String = v -> '$owner.set_$name(self, $v)';
					return {code: '$owner.get_$name(self)', ty: memberType(sm), pre: pre, write: write};
				}
				return {code: "self" + LuaNames.field(name), ty: null, pre: pre};
			case EField(o, name):
				final oR = exprR(o);
				if (isStaticSym(oR.sym)) {
					final m = staticMember(oR, name, target.pos);
					switch oR.sym {
						case SymClass(c) if (isProperty(c.findMember(name)) && c.findMember(name).isStatic):
							final owner = LuaNames.cls(c.findMember(name).owner);
							final write:String->String = v -> '$owner.set_$name($v)';
							return {code: m.code, ty: m.ty, pre: pre, write: write};
						case _:
					}
					return {code: m.code, ty: m.ty, pre: pre};
				}
				if (isDynamicMember(oR, name)) {
					final h = hold(o, oR, false);
					final q = LuaNames.quote(name), sq = LuaNames.quote("set_" + name);
					final write:String->String = v -> '__fz.set($h, $q, $sq, $v)';
					return {code: '__fz.get($h, $q, ${LuaNames.quote("get_" + name)})', ty: null, pre: pre, write: write};
				}
				final ty = memberTypeOf(oR.ty, name, target.pos);
				switch oR.ty {
					case TyClass(c) if (isProperty(c.findMember(name))):
						final h = hold(o, oR, true);
						final write:String->String = v -> '$h:set_$name($v)';
						return {code: '$h:get_$name()', ty: ty, pre: pre, write: write};
					case _:
				}
				return {code: hold(o, oR, true) + LuaNames.field(name), ty: ty, pre: pre};
			case EIndex(o, i):
				final oR = exprR(o);
				final iR = exprR(i);
				final code = hold(o, oR, true) + "[" + hold(i, iR, false) + "]";
				return {code: code, ty: elementType(oR.ty), pre: pre};
			case _:
				// already reported by the parser
				return {code: "_", ty: null, pre: pre};
		}
	}

	// ================================================================== expressions

	function exprR(e:Expr):R {
		switch e.expr {
			case EConst(c):
				return switch c {
					case CInt(raw, _): {code: raw, prec: ATOM, ty: TyInt};
					case CFloat(raw, _): {code: raw, prec: ATOM, ty: TyFloat};
					case CString(s): {code: LuaNames.quote(s), prec: ATOM, ty: TyString};
					case CBool(b): {code: b ? "true" : "false", prec: ATOM, ty: TyBool};
					case CNull: {code: "nil", prec: ATOM, ty: null};
				}

			case EIdent(name):
				final r = resolveIdent(name, e.pos);
				if (r.selfMethod == true)
					return bound("self", name);
				return r;

			case ELambda(f):
				return lambda(f, e.pos);

			case EThis:
				if (cls == null || staticCtx)
					t.error("'this' can only be used in instance methods and constructors", e.pos);
				return {code: "self", prec: PREFIX, ty: cls != null ? TyClass(cls) : null};

			case ESuper:
				t.error("'super' must be called, as in super(...), or used as super.member", e.pos);
				return {code: "self", prec: PREFIX, ty: null};

			case EField({expr: ESuper}, name):
				final m = cls != null && cls.superClass != null ? cls.superClass.findMember(name) : null;
				if (isProperty(m))
					return {code: '${superOwner()}.get_$name(self)', prec: PREFIX, ty: memberType(m)};
				return {code: "self" + LuaNames.field(name), prec: PREFIX, ty: m != null ? memberType(m) : null};

			case EField(o, name):
				final oR = exprR(o);
				if (isStaticSym(oR.sym))
					return staticMember(oR, name, e.pos);
				if (name == "length")
					return {code: '__fz.len(${oR.code})', prec: PREFIX, ty: TyInt};
				if (isDynamicMember(oR, name))
					return {code: '__fz.get(${oR.code}, ${LuaNames.quote(name)}, ${LuaNames.quote("get_" + name)})', prec: PREFIX, ty: null};
				final ty = memberTypeOf(oR.ty, name, e.pos);
				switch oR.ty {
					case TyClass(c) if (isProperty(c.findMember(name))):
						return {code: '${prefix(oR)}:get_$name()', prec: PREFIX, ty: ty};
					case TyClass(c):
						final m = c.findMember(name);
						if (m != null && !m.isStatic && m.kind.match(MMethod(_)))
							return bound(oR.code, name);
					case _:
				}
				return {code: prefix(oR) + LuaNames.field(name), prec: PREFIX, ty: ty};

			case EIndex(o, i):
				final oR = exprR(o);
				final iR = exprR(i);
				if (oR.ty == TyString)
					return {code: '__fz.charAt(${oR.code}, ${iR.code})', prec: PREFIX, ty: TyString};
				return {code: '${prefix(oR)}[${iR.code}]', prec: PREFIX, ty: elementType(oR.ty)};

			case ECall(callee, args):
				return call(callee, args, e.pos);

			case ENew(type, args) if (t.project.luaClassVar(type, ctx) != null):
				final v = t.project.luaClassVar(type, ctx);
				return {code: '${LuaNames.member(v.ctx.ns, v.decl.name)}.new(${argList(args)})', prec: PREFIX, ty: null};

			case ENew(type, args):
				final ty = t.resolveType(type, ctx, e.pos);
				final a = argList(args);
				return switch ty {
					case TyClass(c): {code: '${LuaNames.cls(c)}.new($a)', prec: PREFIX, ty: ty};
					case TyArray(_): {code: "__fz.Array.new()", prec: PREFIX, ty: ty};
					case TyDict(_, _): {code: "__fz.Dictionary.new()", prec: PREFIX, ty: ty};
					case TyString: {code: '""', prec: ATOM, ty: ty};
					case _:
						if (ty != null)
							t.error('Cannot use \'new\' with ${Printer.type(type)}', e.pos);
						{code: '${typeName(type)}.new($a)', prec: PREFIX, ty: null};
				}

			case EUnop("!", false, x):
				return {code: "not " + wrap(exprR(x), UNARY), prec: UNARY, ty: TyBool};
			case EUnop("-", false, x):
				final r = exprR(x);
				final use = t.project.operatorUses.get(e);
				if (use != null && !isLuaOperator(use))
					return {code: callMethod(r, Operators.methodName(t.project, use.info), []), prec: PREFIX, ty: operatorResult(use)};
				final inner = wrap(r, UNARY);
				// "--" would start a Lua comment
				return {code: "-" + (StringTools.startsWith(inner, "-") ? " " : "") + inner, prec: UNARY, ty: use != null ? operatorResult(use) : r.ty};
			case EUnop("+", false, x):
				return exprR(x);
			case EUnop(op = "++" | "--", postfix, target):
				final lv = prepareTarget(target, true);
				final sign = op == "++" ? "+" : "-";
				final pre = lv.pre.map(p -> p + " ").join("");
				if (lv.write != null) {
					final code = postfix
						? '(function() ${pre}local __old = ${lv.code} ${lv.write('__old $sign 1')} return __old end)()'
						: '(function() ${pre}local __new = ${lv.code} $sign 1 ${lv.write("__new")} return __new end)()';
					return {code: code, prec: PREFIX, ty: lv.ty};
				}
				final code = postfix
					? '(function() ${pre}local __old = ${lv.code} ${lv.code} = __old $sign 1 return __old end)()'
					: '(function() ${pre}${lv.code} = ${lv.code} $sign 1 return ${lv.code} end)()';
				return {code: code, prec: PREFIX, ty: lv.ty};
			case EUnop(op, _, _):
				t.error('Unsupported operator $op', e.pos);
				return {code: "nil", prec: ATOM, ty: null};

			case EBinop(op, l, r):
				return binop(op, exprR(l), exprR(r), t.project.operatorUses.get(e));

			case EAssign(op, target, value):
				// Assignment used as a value: run it in a function so it can be an expression.
				final lv = prepareTarget(target, true);
				final v = exprR(value);
				final rhs = op == "=" ? v : binop(op.substr(0, op.length - 1), {code: lv.code, prec: PREFIX, ty: lv.ty}, v, t.project.operatorUses.get(e));
				final pre = lv.pre.map(p -> p + " ").join("");
				if (lv.write != null)
					return {code: '(function() ${pre}local __v = ${rhs.code} ${lv.write("__v")} return __v end)()', prec: PREFIX, ty: rhs.ty};
				return {code: '(function() ${pre}${lv.code} = ${rhs.code} return ${lv.code} end)()', prec: PREFIX, ty: rhs.ty};

			case EIs(x, type):
				final r = exprR(x);
				return {code: '__fz.is(${r.code}, ${typeRef(type, e.pos)})', prec: PREFIX, ty: TyBool};

			case ETernary(cond, a, b):
				final c = exprR(cond);
				final ar = exprR(a);
				final br = exprR(b);
				final ty = sameType(ar.ty, br.ty) ? ar.ty : null;
				if (alwaysTruthy(a))
					return {code: '${wrap(c, AND)} and ${wrap(ar, AND + 1)} or ${wrap(br, OR + 1)}', prec: OR, ty: ty};
				return {code: '(function() if ${c.code} then return ${ar.code} else return ${br.code} end end)()', prec: PREFIX, ty: ty};

			case EArrayLit(values):
				final rs = values.map(exprR);
				final ty = TyArray(rs.length > 0 && rs.foreach(r -> sameType(r.ty, rs[0].ty)) ? rs[0].ty : null);
				if (rs.length == 0)
					return {code: "__fz.array({}, 0)", prec: PREFIX, ty: ty};
				final items = [for (i in 0...rs.length) i == 0 ? '[0] = ${rs[0].code}' : rs[i].code];
				return {code: '__fz.array({${items.join(", ")}}, ${rs.length})', prec: PREFIX, ty: ty};

			case EDictLit(entries):
				final parts = [];
				var kty:Null<Ty> = null, vty:Null<Ty> = null;
				for (i in 0...entries.length) {
					final k = exprR(entries[i].key);
					final v = exprR(entries[i].value);
					if (i == 0) {
						kty = k.ty;
						vty = v.ty;
					} else {
						if (!sameType(kty, k.ty)) kty = null;
						if (!sameType(vty, v.ty)) vty = null;
					}
					final key = switch entries[i].key.expr {
						case EConst(CString(s)) if (fizzle.sema.Paths.isIdentifier(s) && !LuaNames.isKeyword(s)): s;
						case _: '[${k.code}]';
					}
					parts.push('$key = ${v.code}');
				}
				return {code: '__fz.dict({${parts.join(", ")}})', prec: PREFIX, ty: TyDict(kty, vty)};
		}
	}

	function call(callee:Expr, args:Array<Expr>, pos:Position):R {
		switch callee.expr {
			case ESuper:
				if (cls == null || staticCtx)
					t.error("super(...) can only be called in a constructor", pos);
				final sup = cls != null ? superExpr(cls) : null;
				final owner = sup != null ? sup : "__fz.Object";
				final initName = cls != null ? ctorName(cls) : "__init";
				return {code: '$owner.$initName(${["self"].concat(args.map(a -> exprR(a).code)).join(", ")})', prec: PREFIX, ty: TyVoid};

			case EField({expr: ESuper}, name):
				final sup = cls != null ? cls.superClass : null;
				if (cls == null || staticCtx)
					t.error("super.method(...) can only be used in instance methods", pos);
				final m = sup != null ? sup.findMember(name) : null;
				if (sup != null && m == null && name != "toString" && !sup.hasUntypedAncestor())
					t.warn('Superclass ${sup.name} has no member \'$name\'', pos);
				final supCode = cls != null ? superExpr(cls) : null;
				final owner = supCode == null ? "__fz.Object" : (cls.hasForeignAncestor() ? '$supCode.prototype' : supCode);
				return {
					code: '$owner${LuaNames.field(name)}(${["self"].concat(args.map(a -> exprR(a).code)).join(", ")})',
					prec: PREFIX,
					ty: m != null ? memberReturn(m) : null
				};

			case EField(o, name):
				final oR = exprR(o);
				if (isStaticSym(oR.sym)) {
					final f = staticMember(oR, name, callee.pos);
					return {code: '${prefix(f)}(${argList(args)})', prec: PREFIX, ty: f.ret};
				}
				if (name == "toString" && args.length == 0)
					return {code: '__fz.str(${oR.code})', prec: PREFIX, ty: TyString};
				return methodCall(oR, name, args, callee.pos);

			case EIdent(name):
				final f = resolveIdent(name, callee.pos);
				if (f.selfMethod == true) {
					final a = argList(args);
					if (LuaNames.isKeyword(name))
						return {code: 'self${LuaNames.field(name)}(self${a == "" ? "" : ", " + a})', prec: PREFIX, ty: f.ret};
					return {code: 'self:$name($a)', prec: PREFIX, ty: f.ret};
				}
				switch f.sym {
					case SymClass(c):
						t.warn('Use \'new ${c.name}(...)\' to create an instance', callee.pos);
						return {code: '${LuaNames.cls(c)}.new(${argList(args)})', prec: PREFIX, ty: TyClass(c)};
					case SymNamespace(ns):
						t.error('Namespace ${ns.name} cannot be called', callee.pos);
					case _:
				}
				return {code: '${prefix(f)}(${argList(args)})', prec: PREFIX, ty: f.ret};

			case _:
				final f = exprR(callee);
				return {code: '${prefix(f)}(${argList(args)})', prec: PREFIX, ty: f.ret};
		}
	}

	function methodCall(oR:R, name:String, args:Array<Expr>, pos:Position):R {
		switch oR.sym {
			case SymVar(v) if (fizzle.sema.Project.isRequireVar(v.decl)):
				// a Lua class (e.g. one of Sunaba's): its functions are static, called without self
				return {code: '${prefix(oR)}${LuaNames.field(name)}(${argList(args)})', prec: PREFIX, ty: null};
			case _:
		}
		var ret:Null<Ty> = null;
		switch oR.ty {
			case TyDict(k, v):
				if (DICT_METHODS.contains(name)) {
					ret = switch name {
						case "keys": TyArray(k);
						case "values": TyArray(v);
						case "count": TyInt;
						case "containsKey" | "remove": TyBool;
						case _: TyVoid;
					}
					final a = [oR.code].concat(args.map(x -> exprR(x).code));
					return {code: '__fz.Dictionary.$name(${a.join(", ")})', prec: PREFIX, ty: ret};
				}
				t.warn('Dictionary has no method \'$name\'', pos);
			case TyString:
				ret = switch name {
					case "indexOf": TyInt;
					case "contains" | "startsWith" | "endsWith": TyBool;
					case "split": TyArray(TyString);
					case _: TyString;
				}
			case TyArray(e):
				ret = switch name {
					case "pop" | "removeAt": e;
					case "indexOf": TyInt;
					case "contains": TyBool;
					case "join": TyString;
					case _: TyVoid;
				}
			case TyClass(c):
				final m = c.findMember(name);
				if (m == null)
					t.warn('${c.name} has no method \'$name\'', pos);
				else
					ret = memberReturn(m);
			case null if (DICT_METHODS.contains(name)):
				// Might be a dictionary, whose methods are not reachable with ':'.
				final a = [oR.code, LuaNames.quote(name)].concat(args.map(x -> exprR(x).code));
				return {code: '__fz.invoke(${a.join(", ")})', prec: PREFIX, ty: null};
			case _:
		}
		final a = argList(args);
		if (LuaNames.isKeyword(name)) {
			final all = [oR.code, LuaNames.quote(name)].concat(args.map(x -> exprR(x).code));
			return {code: '__fz.invoke(${all.join(", ")})', prec: PREFIX, ty: ret};
		}
		return {code: '${prefix(oR)}:$name($a)', prec: PREFIX, ty: ret};
	}

	function operatorResult(use:OperatorUse):Null<Ty>
		return use.ambiguous ? null : t.resolveType(use.info.decl.ret, use.info.owner.ctx);

	/** A foreign class's `operator` members are Lua's own operators; its `@op` methods are called. */
	static function isLuaOperator(use:OperatorUse):Bool
		return use.info.owner.isForeign && (use.info.method == null || use.ambiguous);

	static function callMethod(o:R, method:String, args:Array<String>):String {
		if (LuaNames.isKeyword(method))
			return '__fz.invoke(${[o.code, LuaNames.quote(method)].concat(args).join(", ")})';
		return '${prefix(o)}:$method(${args.join(", ")})';
	}

	/** `l op r` where a class declares the operator. */
	function declaredBinop(op:String, l:R, r:R, use:OperatorUse):R {
		final info = use.info;
		final ty = operatorResult(use);
		if (isLuaOperator(use)) {
			final prec = Operators.isComparison(info.op) ? CMP : (op == "+" || op == "-" ? ADD : MUL);
			return {code: '${wrap(l, prec)} ${op == "!=" ? "~=" : op} ${wrap(r, prec + 1)}', prec: prec, ty: ty};
		}
		if (use.ambiguous)
			return {code: '__fz.operate(${LuaNames.quote(Operators.event(info))}, ${l.code}, ${r.code})', prec: PREFIX, ty: ty};
		final method = Operators.methodName(t.project, info);
		if (info.op == "==") {
			final eq = '__fz.eq(${l.code}, ${r.code}, ${LuaNames.quote(method)})';
			return op == "!=" ? {code: 'not $eq', prec: UNARY, ty: TyBool} : {code: eq, prec: PREFIX, ty: TyBool};
		}
		if (use.swapped)
			return {code: '__fz.swapped(${l.code}, ${r.code}, ${LuaNames.quote(method)})', prec: PREFIX, ty: ty};
		if (info.isStatic)
			return {code: '${LuaNames.cls(info.owner)}${LuaNames.field(method)}(${l.code}, ${r.code})', prec: PREFIX, ty: ty};
		return {code: callMethod(l, method, [r.code]), prec: PREFIX, ty: ty};
	}

	function binop(op:String, l:R, r:R, ?use:OperatorUse):R {
		if (use != null)
			return declaredBinop(op, l, r, use);
		inline function arith(luaOp:String, p:Int, ty:Null<Ty>):R
			return {code: '${wrap(l, p)} $luaOp ${wrap(r, p + 1)}', prec: p, ty: ty};
		final numeric = isNumeric(l.ty) && isNumeric(r.ty);
		final numTy = numeric ? (l.ty == TyInt && r.ty == TyInt ? TyInt : TyFloat) : null;
		return switch op {
			case "+":
				if (l.ty == TyString || r.ty == TyString) {
					// '..' is associative for strings, so chains need no parentheses
					{code: '${concatOperand(l)} .. ${concatOperand(r)}', prec: CONCAT, ty: TyString};
				} else if (numeric) {
					arith("+", ADD, numTy);
				} else {
					{code: '__fz.add(${l.code}, ${r.code})', prec: PREFIX, ty: null};
				}
			case "-": arith("-", ADD, numTy);
			case "*": arith("*", MUL, numTy);
			case "/":
				if (l.ty == TyInt && r.ty == TyInt)
					{code: '__fz.idiv(${l.code}, ${r.code})', prec: PREFIX, ty: TyInt};
				else
					arith("/", MUL, numeric ? TyFloat : null);
			case "%": {code: '__fz.mod(${l.code}, ${r.code})', prec: PREFIX, ty: numTy};
			case "==": arith("==", CMP, TyBool);
			case "!=": arith("~=", CMP, TyBool);
			case "<" | ">" | "<=" | ">=": arith(op, CMP, TyBool);
			case "&&": arith("and", AND, l.ty == TyBool && r.ty == TyBool ? TyBool : null);
			case "||": arith("or", OR, l.ty == TyBool && r.ty == TyBool ? TyBool : null);
			case _: {code: "nil", prec: ATOM, ty: null};
		}
	}

	function concatOperand(r:R):String {
		return (r.ty == TyString || isNumeric(r.ty)) ? wrap(r, CONCAT) : '__fz.str(${r.code})';
	}

	// ================================================================== names

	function findLocal(name:String):Dynamic {
		var i = scopes.length;
		while (i-- > 0) {
			final l = scopes[i].get(name);
			if (l != null)
				return l;
		}
		return null;
	}

	function resolveIdent(name:String, pos:Position):R {
		var i = scopes.length;
		while (i-- > 0) {
			final l = scopes[i].get(name);
			if (l != null)
				return {code: l.lua, prec: PREFIX, ty: l.ty, ret: l.ret};
		}
		if (cls != null) {
			final m = cls.findMember(name);
			if (m != null && isProperty(m)) {
				if (!m.isStatic && staticCtx)
					t.error('Instance member \'$name\' cannot be used in a static context', pos);
				return {code: m.isStatic ? '${LuaNames.cls(m.owner)}.get_$name()' : 'self:get_$name()', prec: PREFIX, ty: memberType(m)};
			}
			if (m != null) {
				if (m.isStatic)
					return {code: LuaNames.cls(m.owner) + LuaNames.field(name), prec: PREFIX, ty: memberType(m), ret: memberReturn(m)};
				if (staticCtx)
					t.error('Instance member \'$name\' cannot be used in a static context', pos);
				return {
					code: "self" + LuaNames.field(name),
					prec: PREFIX,
					ty: memberType(m),
					ret: memberReturn(m),
					selfMethod: m.kind.match(MMethod(_))
				};
			}
		}
		final sym = t.lookup(name, ctx);
		if (sym != null)
			return symR(sym);
		t.warn('Unknown identifier \'$name\'', pos);
		return {code: LuaNames.isKeyword(name) ? '_G["$name"]' : name, prec: PREFIX, ty: null};
	}

	function symR(sym:Sym):R {
		return switch sym {
			case SymNamespace(ns): {code: LuaNames.ns(ns), prec: PREFIX, ty: null, sym: sym};
			case SymClass(c): {code: LuaNames.cls(c), prec: PREFIX, ty: null, sym: sym};
			case SymVar(v): {code: LuaNames.member(v.ctx.ns, v.decl.name), prec: PREFIX, ty: varType(v.decl, v.ctx), sym: sym};
			case SymFunc(f): {code: LuaNames.member(f.ctx.ns, f.decl.name), prec: PREFIX, ty: null, sym: sym, ret: t.resolveType(f.decl.ret, f.ctx)};
			case SymBuiltin(name, ret): {code: LuaNames.builtin(name), prec: PREFIX, ty: null, sym: sym, ret: ret};
		}
	}

	static function isStaticSym(sym:Null<Sym>):Bool {
		return sym != null && sym.match(SymNamespace(_) | SymClass(_) | SymBuiltin(_, _));
	}

	/** `Namespace.member` or `Class.staticMember`. */
	function staticMember(owner:R, name:String, pos:Position):R {
		switch owner.sym {
			case SymNamespace(ns):
				final m = ns.members.get(name);
				if (m != null)
					return symR(m);
				t.warn('Namespace ${ns.name} has no member \'$name\'', pos);
				return {code: LuaNames.ns(ns) + LuaNames.field(name), prec: PREFIX, ty: null};
			case SymClass(c):
				final m = c.findMember(name);
				if (m == null)
					t.warn('Class ${c.name} has no member \'$name\'', pos);
				else if (!m.isStatic)
					t.warn('\'$name\' is an instance member of ${c.name}, not a static one', pos);
				else if (isProperty(m))
					return {code: '${LuaNames.cls(m.owner)}.get_$name()', prec: PREFIX, ty: memberType(m)};
				else
					return {code: LuaNames.cls(m.owner) + LuaNames.field(name), prec: PREFIX, ty: memberType(m), ret: memberReturn(m)};
				return {code: LuaNames.cls(c) + LuaNames.field(name), prec: PREFIX, ty: null};
			case _:
				return {code: owner.code + LuaNames.field(name), prec: PREFIX, ty: null};
		}
	}

	function memberTypeOf(ty:Null<Ty>, name:String, pos:Position):Null<Ty> {
		switch ty {
			case TyClass(c):
				final m = c.findMember(name);
				if (m == null) {
					t.warn('${c.name} has no member \'$name\'', pos);
					return null;
				}
				return memberType(m);
			case _:
				return null;
		}
	}

	function memberType(m:MemberInfo):Null<Ty> {
		return switch m.kind {
			case MField(v): varType(v, m.owner.ctx);
			case MMethod(_): null;
			case MProperty(g, s):
				if (g != null) t.resolveType(g.ret, m.owner.ctx); else if (s != null && s.params.length == 1) t.resolveType(s.params[0].type, m.owner.ctx); else null;
		}
	}

	function memberReturn(m:MemberInfo):Null<Ty> {
		return switch m.kind {
			case MMethod(f): t.resolveType(f.ret, m.owner.ctx);
			case MField(_) | MProperty(_, _): null;
		}
	}

	static function isProperty(m:Null<MemberInfo>):Bool
		return m != null && m.kind.match(MProperty(_, _));

	/**
	 * A member whose owner is not known to be a fizzle class: a Lua class or object, or a
	 * value of unknown type. It may be a Haxe property, so it is read and written with
	 * __fz.get/__fz.set, which call get_x/set_x when there are such methods.
	 */
	function isDynamicMember(oR:R, name:String):Bool {
		switch oR.sym {
			case SymVar(v) if (fizzle.sema.Project.isRequireVar(v.decl)):
				return true; // a Lua class: its statics
			case _:
		}
		return switch oR.ty {
			case null | TyAny: true;
			case TyClass(c): c.findMember(name) == null && c.hasForeignAncestor() && name != "toString";
			case _: false;
		}
	}

	/** The table super.get_x/set_x are found in. */
	function superOwner():String {
		final sup = cls != null ? superExpr(cls) : null;
		if (sup == null)
			return "__fz.Object";
		return cls.hasForeignAncestor() ? '$sup.prototype' : sup;
	}

	function varType(v:VarDecl, declCtx:Ctx):Null<Ty> {
		if (v.type != null)
			return t.resolveType(v.type, declCtx);
		if (v.init == null)
			return null;
		// Cheap inference for `var x := ...` declared elsewhere.
		return switch v.init.expr {
			case EConst(CInt(_, _)): TyInt;
			case EConst(CFloat(_, _)): TyFloat;
			case EConst(CString(_)): TyString;
			case EConst(CBool(_)): TyBool;
			case ENew(type, _): t.resolveType(type, declCtx);
			case EArrayLit(_): TyArray(null);
			case EDictLit(_): TyDict(null, null);
			case ECall({expr: EIdent(n)}, _):
				switch t.lookup(n, declCtx) {
					case SymBuiltin(_, ret): ret;
					case SymFunc(f): t.resolveType(f.decl.ret, f.ctx);
					case _: null;
				}
			case _: null;
		}
	}

	function typeRef(type:TypeHint, pos:Position):String {
		final luaClass = t.project.luaClassVar(type, ctx);
		if (luaClass != null)
			return LuaNames.member(luaClass.ctx.ns, luaClass.decl.name);
		return switch t.resolveType(type, ctx, pos) {
			case TyString: '"String"';
			case TyInt: '"Int"';
			case TyFloat: '"Float"';
			case TyBool: '"Bool"';
			case TyArray(_): "__fz.Array";
			case TyDict(_, _): "__fz.Dictionary";
			case TyClass(c): LuaNames.cls(c);
			case TyFun(_, _, _, _): '"Func"';
			case _:
				switch type {
					case TPath(["Object"], _): "__fz.Object";
					case _: '"Any"';
				}
		}
	}

	static function typeName(type:TypeHint):String {
		return switch type {
			case TPath(path, _): path.join(".");
			case TArray(_): "__fz.Array";
			case TFunc(_, _): '"Any"';
		}
	}

	function declare(name:String, ty:Null<Ty>, ?ret:Null<Ty>):String {
		final lua = LuaNames.local(name);
		scopes[scopes.length - 1].set(name, {lua: lua, ty: ty, ret: ret});
		return lua;
	}

	function temp(kind:String):String
		return '__$kind${++tempId}';

	// ================================================================== helpers

	/** The next output belongs to this source position's line. */
	inline function at(pos:Position)
		target = pos.line;

	/**
	 * Emits `s` on Lua line `target`, padding with blank lines to get there. When output has
	 * already reached that line, `s` is appended to the last line instead.
	 */
	function line(s:String) {
		if (s == "")
			return;
		final rel = target - lineBase;
		if (rel > lines.length + extraLines || lines.length == 0) {
			while (lines.length + extraLines < rel - 1)
				lines.push("");
			lines.push(StringTools.rpad("", "\t", indent) + s);
		} else {
			lines[lines.length - 1] += " " + s;
		}
		extraLines += s.split("\n").length - 1;
		lambdaEnd = -1;
	}

	/**
	 * An anonymous function: a Lua closure, generated into a buffer of its own whose lines follow
	 * the source's, so a multi-line body keeps its line numbers in Lua's errors.
	 */
	function lambda(f:LambdaDecl, pos:Position):R {
		final saved = {lines: lines, extraLines: extraLines, lineBase: lineBase, target: target, indent: indent};
		// The code goes on the line the enclosing statement is emitted on (`target`), or where an
		// earlier anonymous function in that statement ended. Lines before this one's start are
		// padded with newlines, which Lua ignores inside an expression.
		final start = lambdaEnd > 0 ? lambdaEnd : target;
		lines = [];
		extraLines = 0;
		lineBase = start - 1;
		target = pos.line;
		line('function(${paramNames(f.params, false).join(", ")})');
		functionBody(f.params, () -> statements(f.body));
		if (lines[0] != "")
			lines[0] = StringTools.ltrim(lines[0]);
		final code = lines.join("\n");
		final end = start + lines.length + extraLines - 1;
		lines = saved.lines;
		extraLines = saved.extraLines;
		lineBase = saved.lineBase;
		target = saved.target;
		indent = saved.indent;
		lambdaEnd = end;
		return {code: code, prec: ATOM, ty: null, ret: t.resolveType(f.ret, ctx)};
	}

	/** A method used as a value, not called: a closure that calls it on `obj`. */
	static function bound(obj:String, name:String):R
		return {code: '__fz.bind($obj, ${LuaNames.quote(name)})', prec: PREFIX, ty: null};

	static function wrap(r:R, minPrec:Int):String
		return r.prec < minPrec ? '(${r.code})' : r.code;

	/** `r` usable before `.`, `:`, `[` or `(`. */
	static function prefix(r:R):String
		return wrap(r, PREFIX);

	function argList(args:Array<Expr>):String
		return args.map(a -> exprR(a).code).join(", ");

	function one(pos:Position):Expr
		return {expr: EConst(CInt("1", "")), pos: pos};

	static function defaultValue(ty:Null<Ty>):Null<String> {
		return switch ty {
			case TyInt | TyFloat: "0";
			case TyBool: "false";
			case _: null;
		}
	}

	static function isNumeric(ty:Null<Ty>):Bool
		return ty == TyInt || ty == TyFloat;

	static function sameType(a:Null<Ty>, b:Null<Ty>):Bool {
		if (a == null || b == null)
			return a == b;
		return Type.enumEq(a, b);
	}

	static function elementType(ty:Null<Ty>):Null<Ty> {
		return switch ty {
			case TyArray(e): e;
			case TyDict(_, v): v;
			case TyString: TyString;
			case _: null;
		}
	}

	static function isSimple(e:Expr):Bool {
		return switch e.expr {
			case EIdent(_) | EThis | EConst(_): true;
			case _: false;
		}
	}

	/** Values Lua treats as true, so `c and a or b` is a safe ternary. */
	static function alwaysTruthy(e:Expr):Bool {
		return switch e.expr {
			case EConst(CInt(_, _) | CFloat(_, _) | CString(_) | CBool(true)): true;
			case ENew(_, _) | EArrayLit(_) | EDictLit(_): true;
			case _: false;
		}
	}

	/** Does `s` contain a `continue` (or `break`) belonging to the enclosing loop? */
	static function hasJump(s:Stmt, isContinue:Bool):Bool {
		return switch s.stmt {
			case SContinue: isContinue;
			case SBreak: !isContinue;
			case SBlock(b): b.exists(x -> hasJump(x, isContinue));
			case SIf(_, a, b): hasJump(a, isContinue) || (b != null && hasJump(b, isContinue));
			case STry(b, cs, fin):
				final f = x -> hasJump(x, isContinue);
				b.exists(f) || cs.exists(c -> c.body.exists(f)) || (fin != null && fin.exists(f));
			case _: false; // nested loops and functions have their own
		}
	}

	/** Does `s` contain a return (not counting nested functions)? */
	static function hasReturn(s:Stmt):Bool {
		return switch s.stmt {
			case SReturn(_): true;
			case SBlock(b): b.exists(hasReturn);
			case SIf(_, a, b): hasReturn(a) || (b != null && hasReturn(b));
			case SFor(_, _, _, b) | SForeach(_, _, b) | SWhile(_, b): hasReturn(b);
			case STry(b, cs, fin): b.exists(hasReturn) || cs.exists(c -> c.body.exists(hasReturn)) || (fin != null && fin.exists(hasReturn));
			case _: false;
		}
	}

	static function declaresLocals(s:Stmt):Bool {
		return switch s.stmt {
			case SVar(_) | SFunc(_): true;
			case SBlock(b): b.exists(x -> x.stmt.match(SVar(_) | SFunc(_)));
			case _: false;
		}
	}

	static function stmtHasSuperCall(s:Stmt):Bool {
		final e = exprHasSuperCall;
		return switch s.stmt {
			case SExpr(x): e(x);
			case SVar(v): v.init != null && e(v.init);
			case SBlock(b): b.exists(stmtHasSuperCall);
			case SIf(c, a, b): e(c) || stmtHasSuperCall(a) || (b != null && stmtHasSuperCall(b));
			case SFor(i, c, u, b): (i != null && stmtHasSuperCall(i)) || (c != null && e(c)) || (u != null && e(u)) || stmtHasSuperCall(b);
			case SForeach(_, it, b): e(it) || stmtHasSuperCall(b);
			case SWhile(c, b): e(c) || stmtHasSuperCall(b);
			case SReturn(x): x != null && e(x);
			case SThrow(x): e(x);
			case STry(b, cs, fin): b.exists(stmtHasSuperCall) || cs.exists(c -> c.body.exists(stmtHasSuperCall)) || (fin != null && fin.exists(stmtHasSuperCall));
			case _: false;
		}
	}

	static function exprHasSuperCall(x:Expr):Bool {
		final e = exprHasSuperCall;
		return switch x.expr {
			case ECall({expr: ESuper}, _): true;
			case ECall(f, args): e(f) || args.exists(e);
			case EField(o, _): e(o);
			case EIndex(a, b) | EBinop(_, a, b) | EAssign(_, a, b): e(a) || e(b);
			case ENew(_, args) | EArrayLit(args): args.exists(e);
			case EUnop(_, _, a) | EIs(a, _): e(a);
			case ETernary(a, b, c): e(a) || e(b) || e(c);
			case EDictLit(entries): entries.exists(en -> e(en.key) || e(en.value));
			case _: false;
		}
	}
}
