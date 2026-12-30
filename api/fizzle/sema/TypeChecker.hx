package fizzle.sema;

import haxe.ds.ObjectMap;
import fizzle.Ast;
import fizzle.Token;
import fizzle.sema.Symbols;
import fizzle.sema.Completion;

using Lambda;
using fizzle.sema.Symbols.MemberTools;

private typedef LocalVar = {
	var ty:Ty;
	var isFunc:Bool;
	/** Declared with `const`. */
	var ?isConst:Bool;
	/** Completion only: what an Any local holds, as a Lua class name (see `foreignType`). */
	var ?lua:String;
}

/**
 * Static type checker for fizzle. Reports into the project's Report.
 *
 * The rules, in short:
 * - Types: String, Int (= Long), Float (= Double, Number), Bool, Void, Any, Array<T>,
 *   Dictionary<K, V> and classes. `Any` (also `Object`) is dynamic: it converts to and from
 *   everything and allows any member access. A missing annotation on a parameter means Any.
 * - Int converts to Float, a subclass to its superclass, `null` to anything but Int, Float
 *   and Bool. Array and Dictionary type parameters must match exactly (or be Any).
 * - `var x := e` takes e's type. A function without a return type returns Any when it has
 *   a `return value;`, otherwise Void.
 * - `+` with a String operand gives String; arithmetic needs numbers, or a class that declares
 *   the operator (see Operators); `!`, `&&`, `||` and conditions need Bool.
 * - `private` class members are visible only in their class, `protected` ones also in
 *   subclasses. `private` namespace-level declarations are visible only in their file.
 */
class TypeChecker {
	final p:Project;
	final report:Report;

	var ctx:Ctx;
	var cls:Null<ClassInfo> = null;
	var staticCtx = false;
	var inCtor = false;
	var scopes:Array<Map<String, LocalVar>> = [];
	var loopDepth = 0;
	/** Declared return type of the function being checked; null at the top level of a file. */
	var retTy:Null<Ty> = null;
	var funcLabel = "";
	/**
	 * Set while checking an anonymous function without a return type: the types its `return`
	 * statements give (TyVoid for a bare `return;`), from which its return type is inferred.
	 */
	var inferRet:Null<Array<Ty>> = null;

	/**
	 * Used by `Completion`: called when checking reaches the identifier `Completion.MARKER`,
	 * with what could be written there (the names in scope, or the members after a dot).
	 */
	public var onCompletion:Null<Array<CompletionItem>->Void> = null;

	/**
	 * Used by `Completion`: the members of a Lua class, by the name it is required by
	 * (`require("sunaba.App")` gives "sunaba.App"): its static members, or its instance members.
	 */
	public var foreignMembers:Null<(module:String, statics:Bool) -> Array<CompletionItem>> = null;

	final varTypes = new ObjectMap<VarDecl, Ty>();
	final inferring = new ObjectMap<VarDecl, Bool>();
	final checkedInits = new ObjectMap<VarDecl, Bool>();

	public function new(project:Project) {
		p = project;
		report = project.report;
	}

	/**
	 * If set, only this file's code is checked; the files it imports are used for their
	 * declarations, but their own code is not checked and their errors other than syntax
	 * errors are not reported. Editors set it to check the file being edited quickly when it
	 * imports large files.
	 */
	public var checkOnly:Null<FileInfo> = null;

	public function check() {
		p.analyze();
		for (f in p.files)
			if (checkOnly == null || f == checkOnly)
				checkTopLevel(f.program.body, p.rootNs, f);
		report.sort();
	}

	// ================================================================== declarations

	function checkTopLevel(body:Array<Stmt>, ns:NsInfo, f:FileInfo) {
		ctx = {file: f, ns: ns};
		cls = null;
		staticCtx = false;
		scopes = [new Map()];
		loopDepth = 0;
		retTy = null;
		var dead = false, warned = false;
		for (s in body) {
			ctx = {file: f, ns: ns};
			switch s.stmt {
				case SNamespace(path, inner, _):
					var sub = ns;
					for (part in path)
						switch sub.members.get(part) {
							case SymNamespace(n): sub = n;
							case _:
						}
					checkTopLevel(inner, sub, f);
					ctx = {file: f, ns: ns};
					scopes = [new Map()];
				case SVar(v):
					checkNsVar(v);
				case SFunc(fd):
					inGeneric(fd, () -> {
						final ret = fd.ret != null ? annotation(fd.ret, fd.pos) : implicitReturn(fd.body);
						withScopes(() -> checkFunction(fd.params, fd.body, ret, 'Function \'${fd.name}\'', false, fd.pos));
					});
				case SClass(cd):
					final c = p.classOf(cd);
					if (c != null)
						checkClass(c);
				case SUsing(_) | SDirective(_, _):
				case _:
					if (dead && !warned) {
						report.warn("Unreachable code", s.pos);
						warned = true;
					}
					checkStmt(s);
					if (endsFlow(s))
						dead = true;
			}
		}
	}

	function checkNsVar(v:VarDecl) {
		if (v.type != null) {
			final ty = annotation(v.type, v.pos);
			if (v.init != null)
				withScopes(() -> expect(v.init, ty, 'variable \'${v.name}\''));
		} else if (v.init != null && !checkedInits.exists(v)) {
			varTypeOf(v, ctx, null, true);
		}
	}

	/** The rules for operators (`operator +(other : T) : R`, or a method with `@op(A + B)`). */
	function checkOperators(c:ClassInfo, f:FuncDecl) {
		for (o in c.operators)
			if (o.decl == f && Operators.EVENTS.exists(o.op)) // others were reported by the parser
				checkOperator(c, o);
	}

	function checkOperator(c:ClassInfo, info:OperatorInfo) {
		final f = info.decl;
		final op = info.op;
		final isStatic = info.isStatic;
		final compares = Operators.isComparison(op);
		if (f.modifiers.contains(MPrivate) || f.modifiers.contains(MProtected))
			report.error('Operator $op is always public', f.pos);
		if (f.typeParams != null && f.typeParams.length > 0) {
			report.error('Operator $op cannot have type parameters', f.pos);
			return;
		}
		for (prm in f.params)
			if (prm.defaultValue != null || prm.optional == true)
				report.error('The parameters of operator $op cannot be optional or have a default value', prm.pos);
		final types = Operators.paramTypes(p, info);
		if (info.unary) {
			if (isStatic || types.length != 0) {
				report.error('Prefix operator $op takes no parameters and cannot be static', f.pos);
				return;
			}
		} else if (isStatic) {
			if (compares) {
				report.error('Operator $op cannot be static', f.pos);
				return;
			}
			if (types.length != 2 || !types[1].match(TyClass(_ == c => true))) {
				report.error('A static operator takes two parameters, and the second must be ${c.name}', f.pos);
				return;
			}
			if (types[0].match(TyClass(_.isSubclassOf(c) => true))) {
				report.error('The left operand is ${typeName(types[0])}, so this operator cannot be static', f.pos);
				return;
			}
		} else if (types.length != 1) {
			report.error('Operator $op must take exactly one parameter, the right operand' + (op == "-" ? ", or none for -x" : ""), f.pos);
			return;
		}
		if (op == "+" && types.contains(TyString))
			report.error("Operator + cannot take a String: + with a String always joins strings", f.pos);
		if (compares) {
			if (!types[0].match(TyClass(c.isSubclassOf(_) => true)))
				report.error('Operator $op must take a ${c.name}', f.pos);
			if (f.ret == null || typeOfHint(f.ret, c.ctx) != TyBool)
				report.error('Operator $op must return Bool', f.pos);
		} else if (f.ret != null ? typeOfHint(f.ret, c.ctx) == TyVoid : implicitReturn(f.body) == TyVoid) {
			report.error('Operator $op must return a value', f.pos);
		}

		final name = Operators.signature(p, info);
		for (o in c.operators) {
			if (o == info)
				break;
			if (Operators.signature(p, o) == name) {
				report.error('Operator $op for these types is already declared in class ${c.name}', f.pos);
				break;
			}
		}
		var sup = isStatic ? null : c.superClass;
		var guard = 0;
		while (sup != null && guard++ < 100) {
			for (o in sup.operators)
				if (Operators.signature(p, o) != name)
					continue;
				else if (o.method != info.method)
					report.error('Operator $op for these types is ${o.method != null ? "method '" + o.method + "'" : "an operator member"} in ${sup.name}; override that', f.pos);
				else if (!assignable(operatorType(f, c), operatorType(o.decl, sup)))
					report.error('Operator $op must return ${typeName(operatorType(o.decl, sup))}, as in ${sup.name}', f.pos);
			sup = sup.superClass;
		}
	}

	function operatorType(f:FuncDecl, c:ClassInfo):Ty
		return f.ret != null ? typeOfHint(f.ret, c.ctx) : TyAny;

	/**
	 * The type a declared operator gives for these operands (`rt` is null for a prefix
	 * operator), or null when no class declares one. What was found is kept in
	 * Project.operatorUses under `e`, for the generator.
	 */
	function overloadedType(op:String, lt:Ty, rt:Null<Ty>, e:Expr):Null<Ty> {
		p.operatorUses.remove(e);
		final found = Operators.find(p, op, lt, rt);
		if (found == null)
			return null;
		if (found.ambiguous && rt != TyAny && lt != TyAny) {
			report.error('Operator $op is ambiguous for ${typeName(lt)} and ${typeName(rt)}', e.pos);
			return TyAny;
		}
		p.operatorUses.set(e, found);
		return found.ambiguous ? TyAny : operatorType(found.info.decl, found.info.owner);
	}

	/** The rules for a getter (`get x() : T`) or setter (`set x(value : T)`). */
	function checkAccessor(c:ClassInfo, f:FuncDecl) {
		final name = f.property;
		if (StringTools.startsWith(f.name, "get_")) {
			if (f.params.length != 0)
				report.error('Getter \'$name\' cannot take parameters', f.pos);
			if (f.ret != null && annotation(f.ret, f.pos) == TyVoid)
				report.error('Getter \'$name\' must return a value', f.pos);
		} else {
			if (f.params.length != 1)
				report.error('Setter \'$name\' must take exactly one parameter, the new value', f.pos);
			else if (f.params[0].defaultValue != null || f.params[0].optional == true)
				report.error('The parameter of setter \'$name\' cannot be optional or have a default value', f.pos);
			if (f.ret != null && annotation(f.ret, f.pos) != TyVoid)
				report.error('Setter \'$name\' cannot return a value', f.pos);
			// checked once, at the setter: the getter and setter must agree on the type
			switch c.members.get(name) {
				case {kind: MProperty(g, s)} if (g != null && s == f && f.params.length == 1 && f.params[0].type != null):
					final gt = propertyType(g, null, c.ctx), st = typeOfHint(f.params[0].type, c.ctx);
					if (gt != TyAny && !(assignable(gt, st) && assignable(st, gt)))
						report.error('Setter \'$name\' takes ${typeName(st)} but its getter returns ${typeName(gt)}', f.pos);
				case _:
			}
		}
		final sm = c.superClass != null ? c.superClass.findMember(name) : null;
		if (sm != null && !sm.kind.match(MProperty(_, _)))
			report.error('\'$name\' is already declared in superclass ${sm.owner.name}', f.pos);
	}

	/**
	 * A foreign class only declares members, so only their types are checked. It may redeclare
	 * its superclass's members, as Haxe externs do (a static function of the same name, say).
	 */
	function checkForeignClass(c:ClassInfo) {
		final prevCls = cls, prevCtx = ctx, prevStatic = staticCtx;
		cls = c;
		ctx = c.ctx;
		function params(ps:Array<Param>) {
			var sawOptional = false;
			for (prm in ps) {
				annotation(prm.type, prm.pos);
				if (prm.defaultValue != null)
					report.error('Parameter \'${prm.name}\' of a foreign class member cannot have a default value; mark it optional instead: ?${prm.name}', prm.pos);
				if (prm.optional == true || prm.defaultValue != null)
					sawOptional = true;
				else if (sawOptional)
					report.error('Parameter \'${prm.name}\' must be optional (?${prm.name}) because an earlier parameter is', prm.pos);
			}
		}
		for (m in c.decl.members) {
			switch m.kind {
				case FVar(v):
					staticCtx = v.modifiers.contains(MStatic);
					annotation(v.type, v.pos);
				case FFunc(f):
					staticCtx = f.modifiers.contains(MStatic);
					inGeneric(f, () -> {
						params(f.params);
						if (f.ret != null)
							annotation(f.ret, f.pos);
					});
					if (f.property != null)
						checkAccessor(c, f);
					checkOperators(c, f);
				case FConstructor(_, ps, _):
					staticCtx = false;
					params(ps);
				case FClass(_): // reported by Project
			}
		}
		cls = prevCls;
		ctx = prevCtx;
		staticCtx = prevStatic;
	}

	function checkClass(c:ClassInfo) {
		if (c.isForeign) {
			checkForeignClass(c);
			return;
		}
		final prevCls = cls, prevCtx = ctx, prevStatic = staticCtx;
		cls = c;
		ctx = c.ctx;
		final label = c.name;
		for (m in c.decl.members) {
			switch m.kind {
				case FVar(v):
					final isStatic = v.modifiers.contains(MStatic);
					staticCtx = isStatic;
					if (c.superClass != null && c.superClass.findMember(v.name) != null)
						report.error('\'${v.name}\' is already declared in superclass ${c.superClass.findMember(v.name).owner.name}', v.pos);
					if (v.type != null) {
						final ty = annotation(v.type, v.pos);
						if (v.init != null)
							withScopes(() -> expect(v.init, ty, 'field \'${v.name}\''));
					} else if (v.init != null && !checkedInits.exists(v)) {
						varTypeOf(v, c.ctx, c, isStatic);
					}

				case FFunc(f):
					final isStatic = f.modifiers.contains(MStatic);
					staticCtx = isStatic;
					final sm = c.superClass != null ? c.superClass.findMember(f.name) : null;
					if (sm != null) {
						switch sm.kind {
							case MField(_):
								report.error('Method \'${f.name}\' hides field \'${f.name}\' of ${sm.owner.name}', f.pos);
							case MProperty(_, _):
								report.error('Method \'${f.name}\' hides property \'${f.name}\' of ${sm.owner.name}', f.pos);
							case MMethod(sf):
								if (sm.isStatic != isStatic) {
									report.error('\'${f.name}\' is ${sm.isStatic ? "static" : "an instance method"} in ${sm.owner.name} and must be here too', f.pos);
								} else if (!isStatic) {
									final mine = funcType(f, c.ctx), theirs = funcType(sf, sm.owner.ctx);
									if (!overrides(mine, theirs))
										report.error('Method \'${f.name}\' must have the same signature as ${sm.owner.name}.${f.name}: ${typeName(theirs)}', f.pos);
								}
						}
					}
					if (f.property != null)
						checkAccessor(c, f);
					checkOperators(c, f);
					final what = f.op != null ? 'Operator ${f.op} of $label' : f.property == null ? 'Method \'$label.${f.name}\'' : (StringTools.startsWith(f.name, "get_") ? 'Getter' : 'Setter')
						+ ' \'$label.${f.property}\'';
					inGeneric(f, () -> {
						final ret = f.ret != null ? annotation(f.ret, f.pos) : implicitReturn(f.body);
						withScopes(() -> checkFunction(f.params, f.body, ret, what, false, f.pos));
					});

				case FConstructor(_, params, body):
					staticCtx = false;
					withScopes(() -> checkFunction(params, body, TyVoid, 'Constructor of $label', true, m.pos));
					if (c.superClass != null && !body.exists(stmtHasSuperCall)) {
						switch ctorType(c.superClass) {
							case TyFun(_, min, _, _) if (min > 0):
								report.error('Constructor of $label must call super(...): ${c.superClass.name}\'s constructor needs $min argument(s)', m.pos);
							case _:
						}
					}

				case FClass(_): // reported by Project
			}
		}
		cls = prevCls;
		ctx = prevCtx;
		staticCtx = prevStatic;
	}

	/**
	 * Runs `fn` with `f`'s type parameters in scope, so `T` in its signature and body is the
	 * type parameter; checks their declarations first.
	 */
	function inGeneric(f:FuncDecl, fn:() -> Void) {
		if (f.typeParams == null || f.typeParams.length == 0) {
			fn();
			return;
		}
		final saved = ctx;
		ctx = p.genericCtx(f, ctx);
		final seen = new Map<String, Bool>();
		for (tp in f.typeParams) {
			if (seen.exists(tp.name))
				report.error('Type parameter \'${tp.name}\' is declared twice', tp.pos);
			seen.set(tp.name, true);
			if (tp.constraint != null)
				annotation(tp.constraint, tp.pos);
		}
		if (f.property != null)
			report.error('A getter or setter cannot have type parameters', f.pos);
		fn();
		ctx = saved;
	}

	/**
	 * `paramTys`, when given, are the parameter types (an anonymous function's untyped parameters
	 * take them from the function type expected there). `infer` collects the `return` types into
	 * `inferRet` instead of checking them against `ret`.
	 */
	function checkFunction(params:Array<Param>, body:Array<Stmt>, ret:Ty, label:String, isCtor:Bool, pos:Position, ?paramTys:Array<Ty>,
			infer = false) {
		final saved = {scopes: scopes, loopDepth: loopDepth, retTy: retTy, funcLabel: funcLabel, inCtor: inCtor, inferRet: inferRet};
		scopes = scopes.copy();
		scopes.push(new Map());
		loopDepth = 0;
		retTy = ret;
		funcLabel = label;
		inCtor = isCtor;
		inferRet = infer ? [] : null;
		var sawDefault = false, sawOptional = false;
		for (i in 0...params.length) {
			final prm = params[i];
			final pty = paramTys != null ? paramTys[i] : annotation(prm.type, prm.pos);
			if (prm.defaultValue != null) {
				sawDefault = true;
				expect(prm.defaultValue, pty, 'default value of \'${prm.name}\'');
			} else if (prm.optional == true) {
				sawOptional = true;
			} else if (sawDefault) {
				report.error('Parameter \'${prm.name}\' needs a default value because an earlier parameter has one', prm.pos);
			} else if (sawOptional) {
				report.error('Parameter \'${prm.name}\' must be optional (?${prm.name}) because an earlier parameter is', prm.pos);
			}
			declare(prm.name, pty, false, prm.pos);
			if (foreignMembers != null) {
				final v = p.luaClassVar(prm.type, ctx);
				if (v != null)
					noteForeign(prm.name, requireModule(v));
			}
		}
		checkBlock(body);
		if (!infer && ret != TyVoid && ret != TyAny && !returns(body))
			report.error('$label must return a value of type ${typeName(ret)} on every path', pos);
		final collected = inferRet;
		scopes = saved.scopes;
		loopDepth = saved.loopDepth;
		retTy = saved.retTy;
		funcLabel = saved.funcLabel;
		inCtor = saved.inCtor;
		inferRet = saved.inferRet;
		return collected;
	}

	/**
	 * An anonymous function. Untyped parameters, and a missing return type, come from the function
	 * type expected where it is used (`expected`), as in `list.sort((a, b) => a - b)`; otherwise
	 * parameters are Any and the return type is inferred from the `return` statements.
	 */
	function lambdaType(f:LambdaDecl, expected:Null<Ty>, pos:Position):Ty {
		var expParams:Array<Ty> = [], expRet:Null<Ty> = null;
		switch expected {
			case TyFun(ps, _, r, _):
				expParams = ps;
				expRet = r;
			case _:
		}
		final ptys = [
			for (i in 0...f.params.length)
				f.params[i].type != null ? annotation(f.params[i].type, f.params[i].pos) : (i < expParams.length ? expParams[i] : TyAny)
		];
		final label = "Anonymous function";
		var ret:Null<Ty> = f.ret != null ? annotation(f.ret, pos) : (expRet != null && expRet != TyAny ? expRet : null);
		var body = f.body;
		if (f.exprBody && ret == TyVoid) {
			// `x => print(x)` where nothing is returned: the expression is just run
			switch body[0].stmt {
				case SReturn(x) if (x != null): body = [{stmt: SExpr(x), pos: body[0].pos}];
				case _:
			}
		}
		if (ret != null) {
			checkFunction(f.params, body, ret, label, false, pos, ptys);
		} else {
			final returned = checkFunction(f.params, body, TyAny, label, false, pos, ptys, true);
			ret = if (returned.length == 0 || returned.foreach(t -> t == TyVoid)) TyVoid; else if (returned.exists(t -> t == TyVoid)) TyAny; else unifyAll(returned);
		}
		return TyFun(ptys, minArgs(f.params), ret, false);
	}


	// ================================================================== statements

	function checkBlock(stmts:Array<Stmt>) {
		var dead = false, warned = false;
		for (s in stmts) {
			if (dead && !warned) {
				report.warn("Unreachable code", s.pos);
				warned = true;
			}
			checkStmt(s);
			if (endsFlow(s))
				dead = true;
		}
	}

	function scoped(s:Stmt) {
		scopes.push(new Map());
		switch s.stmt {
			case SBlock(b): checkBlock(b);
			case _: checkStmt(s);
		}
		scopes.pop();
	}

	function loop(s:Stmt) {
		loopDepth++;
		scoped(s);
		loopDepth--;
	}

	function checkStmt(s:Stmt) {
		switch s.stmt {
			case SVar(v):
				var ty:Ty;
				if (v.type != null) {
					ty = annotation(v.type, v.pos);
					if (v.init != null)
						expect(v.init, ty, 'variable \'${v.name}\'');
				} else if (v.init != null) {
					ty = inferred(value(typeOf(v.init), v.init.pos), v);
				} else {
					ty = TyAny;
				}
				declare(v.name, ty, false, v.pos, v.isConst == true);
				if (foreignMembers != null && ty == TyAny)
					noteForeign(v.name, v.type != null ? requireModule(p.luaClassVar(v.type, ctx)) : (v.init != null ? foreignType(v.init) : null));

			case SFunc(f):
				declare(f.name, funcType(f, ctx), true, f.pos);
				inGeneric(f, () -> {
					final ret = f.ret != null ? annotation(f.ret, f.pos) : implicitReturn(f.body);
					checkFunction(f.params, f.body, ret, 'Function \'${f.name}\'', false, f.pos);
				});

			case SClass(c):
				report.error('Class ${c.name} must be declared at the top level or directly in a namespace', s.pos);

			case SNamespace(_, _, _):
				report.error("A namespace cannot be declared inside a block", s.pos);

			case SUsing(_):
				report.warn("'using' inside a block is ignored; put it at the top of the file", s.pos);

			case SDirective(_, _):

			case SExpr(e):
				typeOf(e);
				if (!e.expr.match(ECall(_, _) | ENew(_, _) | EAssign(_, _, _) | EUnop("++" | "--", _, _)))
					report.warn("This expression has no effect", e.pos);

			case SBlock(_):
				scoped(s);

			case SIf(c, t, o):
				expect(c, TyBool, "condition");
				scoped(t);
				if (o != null)
					scoped(o);

			case SWhile(c, b):
				expect(c, TyBool, "condition");
				loop(b);

			case SFor(init, c, update, b):
				scopes.push(new Map());
				if (init != null)
					checkStmt(init);
				if (c != null)
					expect(c, TyBool, "condition");
				if (update != null)
					typeOf(update);
				loop(b);
				scopes.pop();

			case SForeach(v, iterable, b):
				final t = value(typeOf(iterable), iterable.pos);
				final elem = switch t {
					case TyArray(e): fix(e);
					case TyDict(k, _): fix(k);
					case TyString: TyString;
					case TyAny: TyAny;
					case _:
						report.error('Cannot iterate over ${typeName(t)}', iterable.pos);
						TyAny;
				}
				scopes.push(new Map());
				var ty = elem;
				if (v.type != null) {
					ty = annotation(v.type, v.pos);
					if (!assignable(elem, ty))
						report.error('The items of ${typeName(t)} are ${typeName(elem)}, not ${typeName(ty)}', v.pos);
				}
				declare(v.name, ty, false, v.pos);
				loop(b);
				scopes.pop();

			case SReturn(e):
				if (inferRet != null) {
					inferRet.push(e == null ? TyVoid : typeOf(e));
				} else if (retTy == null) {
					if (e != null)
						typeOf(e);
				} else if (retTy == TyVoid) {
					if (e != null) {
						report.error('$funcLabel returns Void and cannot return a value', e.pos);
						typeOf(e);
					}
				} else if (e == null) {
					report.error('$funcLabel must return a value of type ${typeName(retTy)}', s.pos);
				} else {
					expect(e, retTy, "return value");
				}

			case SBreak:
				if (loopDepth == 0)
					report.error("'break' outside of a loop", s.pos);

			case SContinue:
				if (loopDepth == 0)
					report.error("'continue' outside of a loop", s.pos);

			case SThrow(e):
				value(typeOf(e), e.pos);

			case STry(body, catches, fin):
				scopes.push(new Map());
				checkBlock(body);
				scopes.pop();
				var caughtAll = false;
				for (c in catches) {
					if (caughtAll)
						report.warn("This catch clause is never reached; an earlier clause catches everything", c.pos);
					final ty = c.type != null ? annotation(c.type, c.pos) : TyAny;
					switch ty {
						case TyAny if (p.luaClassVar(c.type, ctx) != null): // a Lua class: tested with `is`
						case TyAny: caughtAll = true;
						case TyClass(_) | TyString | TyInt | TyFloat | TyBool:
						case _: report.error('Cannot catch ${typeName(ty)}; use a class, String or Any', c.pos);
					}
					scopes.push(new Map());
					declare(c.name, ty, false, c.pos);
					checkBlock(c.body);
					scopes.pop();
				}
				if (fin != null) {
					scopes.push(new Map());
					checkBlock(fin);
					scopes.pop();
				}
		}
	}

	// ================================================================== expressions

	/** Type of `e`. `expected` guides array/dictionary literals and `?:`. */
	function typeOf(e:Expr, ?expected:Ty):Ty {
		switch e.expr {
			case EConst(c):
				return switch c {
					case CInt(_, _): TyInt;
					case CFloat(_, _): TyFloat;
					case CString(_): TyString;
					case CBool(_): TyBool;
					case CNull: TyNull;
				}

			case EIdent(name) if (name == Completion.MARKER && onCompletion != null):
				onCompletion(scopeCompletions());
				return TyAny;

			case EField(o, name) if (name == Completion.MARKER && onCompletion != null):
				switch o.expr {
					case ESuper:
						onCompletion(cls == null || staticCtx ? [] : (cls.superClass != null ? classCompletions(cls.superClass,
							false) : (cls.foreignSuper != null ? foreignCompletions(cls.foreignSuper, false) : [])));
					case _:
						final s = staticTarget(o);
						final lua = s == null ? requireVarNamed(o) : null;
						if (s != null)
							onCompletion(staticCompletions(s));
						else if (lua != null)
							onCompletion(foreignCompletions(lua, true));
						else {
							final t = value(typeOf(o), o.pos);
							final ft = t == TyAny && foreignMembers != null ? foreignType(o) : null;
							onCompletion(ft != null ? namedTypeCompletions(ft) : typeCompletions(t));
						}
				}
				return TyAny;

			case EIdent(name):
				return identType(name, e.pos);

			case EThis:
				if (cls == null || staticCtx) {
					report.error("'this' can only be used in instance methods and constructors", e.pos);
					return TyAny;
				}
				return TyClass(cls);

			case ESuper:
				report.error("'super' must be called, as in super(...), or used as super.member", e.pos);
				return TyAny;

			case EField({expr: ESuper}, name):
				return superMember(name, e.pos);

			case EField(o, name):
				final s = staticTarget(o);
				if (s != null)
					return staticMember(s, name, e.pos);
				return memberType(value(typeOf(o), o.pos), name, e.pos);

			case EIndex(o, i):
				final t = value(typeOf(o), o.pos);
				return switch t {
					case TyArray(el):
						expect(i, TyInt, "index");
						fix(el);
					case TyDict(k, v):
						expect(i, fix(k), "key");
						fix(v);
					case TyString:
						expect(i, TyInt, "index");
						TyString;
					case TyAny:
						typeOf(i);
						TyAny;
					case _:
						typeOf(i);
						report.error('${typeName(t)} cannot be indexed', e.pos);
						TyAny;
				}

			case ECall(callee, args):
				return callType(callee, args, e.pos);

			case ENew(type, _) if (p.luaClassVar(type, ctx) != null):
				// an instance of a Lua class: constructor arguments are not checked
				switch e.expr {
					case ENew(_, args): for (a in args) typeOf(a);
					case _:
				}
				return TyAny;

			case ENew(type, args):
				final resolved = p.resolveType(type, ctx, e.pos, true);
				switch resolved {
					case TyClass(c):
						applyCall(ctorType(c), args, e.pos, 'new ${c.name}');
						return resolved;
					case TyArray(_) | TyDict(_, _) | TyString:
						if (args.length > 0)
							report.error('new ${typeName(fix(resolved))}() takes no arguments', e.pos);
						for (a in args)
							typeOf(a);
						return fix(resolved);
					case _:
						for (a in args)
							typeOf(a);
						if (resolved != null || p.isKnownType(type, ctx))
							report.error('Cannot create an instance of ${Printer.type(type)}', e.pos);
						return TyAny;
				}

			case EUnop("!", false, x):
				final t = value(typeOf(x), x.pos);
				if (t != TyBool && t != TyAny)
					report.error('Operator ! needs a Bool but found ${typeName(t)}', e.pos);
				return TyBool;

			case EUnop(op = "-" | "+", false, x):
				final t = value(typeOf(x), x.pos);
				final declared = op == "-" ? overloadedType(op, t, null, e) : null;
				if (declared != null)
					return declared;
				if (!isNumeric(t) && t != TyAny) {
					report.error('Operator $op needs a number but found ${typeName(t)}', e.pos);
					return TyAny;
				}
				return t;

			case EUnop(op = "++" | "--", _, x):
				final t = lvalueType(x);
				if (!isNumeric(t) && t != TyAny)
					report.error('Operator $op needs a number but found ${typeName(t)}', e.pos);
				return t;

			case EUnop(op, _, _):
				report.error('Unsupported operator $op', e.pos);
				return TyAny;

			case EBinop(op, l, r):
				final lt = value(typeOf(l), l.pos);
				final rt = value(typeOf(r), r.pos);
				return binopType(op, lt, rt, e);

			case EAssign(op, target, v):
				final tt = lvalueType(target);
				if (op == "=") {
					expect(v, tt, "assignment");
				} else {
					final bop = op.substr(0, op.length - 1);
					final res = binopType(bop, tt, value(typeOf(v), v.pos), e);
					if (!assignable(res, tt))
						report.error('$op produces ${typeName(res)}, which cannot be stored in ${typeName(tt)}', e.pos);
				}
				return tt;

			case EIs(x, type) if (p.luaClassVar(type, ctx) != null):
				typeOf(x);
				return TyBool;

			case EIs(x, type):
				final xt = value(typeOf(x), x.pos);
				final tt = fix(p.resolveType(type, ctx, e.pos, true));
				switch tt {
					case TyParam(tp):
						report.error('Cannot test against type parameter ${tp.name}: it is not known at run time', e.pos);
						return TyBool;
					case TyClassOf(_):
						report.error('Cannot test against a Class type', e.pos);
						return TyBool;
					case _:
				}
				if (xt != TyAny && xt != TyNull && tt != TyAny && !assignable(xt, tt) && !assignable(tt, xt))
					report.warn('This is always false: a ${typeName(xt)} is never a ${typeName(tt)}', e.pos);
				return TyBool;

			case ETernary(c, a, b):
				expect(c, TyBool, "condition");
				final at = value(typeOf(a, expected), a.pos);
				final bt = value(typeOf(b, expected), b.pos);
				if (expected != null && expected != TyAny && assignable(at, expected) && assignable(bt, expected))
					return expected;
				final u = unify(at, bt);
				if (u == null) {
					report.error('The branches of ?: have incompatible types ${typeName(at)} and ${typeName(bt)}', e.pos);
					return TyAny;
				}
				return u;

			case EArrayLit(values):
				switch expected {
					case TyArray(el) if (el != null && el != TyAny):
						for (v in values)
							expect(v, el, "array item");
						return expected;
					case _:
				}
				return TyArray(unifyAll(values.map(v -> value(typeOf(v), v.pos))));

			case ELambda(f):
				return lambdaType(f, expected, e.pos);

			case EDictLit(entries):
				switch expected {
					case TyDict(k, v) if (k != null && v != null):
						for (en in entries) {
							expect(en.key, k, "dictionary key");
							expect(en.value, v, "dictionary value");
						}
						return expected;
					case _:
				}
				final keys = [], vals = [];
				for (en in entries) {
					keys.push(value(typeOf(en.key), en.key.pos));
					vals.push(value(typeOf(en.value), en.value.pos));
				}
				return TyDict(unifyAll(keys), unifyAll(vals));
		}
	}

	/** Checks that `e` fits `to`. */
	function expect(e:Expr, to:Ty, ?context:String):Ty {
		final t = typeOf(e, to);
		if (t == TyVoid)
			report.error('Expected ${typeName(to)} but this has no value' + (context != null ? ' ($context)' : ""), e.pos);
		else if (!assignable(t, to))
			report.error('Expected ${typeName(to)} but found ${typeName(t)}' + (context != null ? ' ($context)' : ""), e.pos);
		return t;
	}

	/** A value is needed: Void is an error. */
	function value(t:Ty, pos:Position):Ty {
		if (t == TyVoid) {
			report.error("This expression has no value (it is Void)", pos);
			return TyAny;
		}
		return t;
	}

	function inferred(t:Ty, v:VarDecl):Ty {
		if (t == TyNull) {
			report.error('Cannot infer the type of \'${v.name}\' from null; add a type annotation', v.pos);
			return TyAny;
		}
		return t;
	}

	/** The type of `lt op rt` in `e`, which is a binary operator or a compound assignment. */
	function binopType(op:String, lt:Ty, rt:Ty, e:Expr):Ty {
		final pos = e.pos;
		final declared = overloadedType(op, lt, rt, e);
		if (declared != null)
			return declared;
		// the Any may be an object whose class declares the operator
		if (lt == TyAny && rt.match(TyClass(_)) && Operators.EVENTS.exists(op) && op != "==")
			return Operators.isComparison(op) ? TyBool : TyAny;
		final anyInvolved = lt == TyAny || rt == TyAny;
		final numeric = isNumeric(lt) && isNumeric(rt);
		inline function numOrAny(t:Ty)
			return isNumeric(t) || t == TyAny;
		function bad():Ty {
			report.error('Operator $op cannot be applied to ${typeName(lt)} and ${typeName(rt)}', pos);
			return TyAny;
		}
		return switch op {
			case "+":
				if (lt == TyString || rt == TyString) TyString
				else if (numeric) (lt == TyInt && rt == TyInt ? TyInt : TyFloat)
				else if (anyInvolved) TyAny
				else bad();
			case "-" | "*" | "%":
				if (numeric) (lt == TyInt && rt == TyInt ? TyInt : TyFloat)
				else if (anyInvolved && numOrAny(lt) && numOrAny(rt)) TyAny
				else bad();
			case "/":
				if (numeric) (lt == TyInt && rt == TyInt ? TyInt : TyFloat)
				else if (anyInvolved && numOrAny(lt) && numOrAny(rt)) TyAny
				else bad();
			case "<" | ">" | "<=" | ">=":
				if (numeric || (lt == TyString && rt == TyString)
					|| (anyInvolved && (numOrAny(lt) || lt == TyString) && (numOrAny(rt) || rt == TyString)))
					TyBool
				else {
					bad();
					TyBool;
				}
			case "==" | "!=":
				if (!anyInvolved && lt != TyNull && rt != TyNull && !assignable(lt, rt) && !assignable(rt, lt))
					report.warn('Comparing ${typeName(lt)} with ${typeName(rt)} is always ${op == "==" ? "false" : "true"}', pos);
				TyBool;
			case "&&" | "||":
				if ((lt != TyBool && lt != TyAny) || (rt != TyBool && rt != TyAny))
					report.error('Operator $op needs Bool operands but found ${typeName(lt)} and ${typeName(rt)}', pos);
				TyBool;
			case _:
				bad();
		}
	}

	function callType(callee:Expr, args:Array<Expr>, pos:Position):Ty {
		switch callee.expr {
			case ESuper:
				if (!inCtor) {
					report.error("super(...) can only be called in a constructor", pos);
				} else if (cls != null && cls.superClass == null && cls.foreignSuper != null) {
					// a Lua class's constructor: arguments are not checked
				} else if (cls == null || cls.superClass == null) {
					report.error('Class ${cls != null ? cls.name : ""} has no superclass to call', pos);
				} else {
					applyCall(ctorType(cls.superClass), args, pos, "super");
					return TyVoid;
				}
				for (a in args)
					typeOf(a);
				return TyVoid;

			case EIdent(_) | EField(_, _) if (staticTarget(callee) != null):
				switch staticTarget(callee) {
					case SymClass(c):
						report.error('Use \'new ${c.name}(...)\' to create an instance', pos);
						applyCall(ctorType(c), args, pos, 'new ${c.name}');
						return TyClass(c);
					case SymNamespace(ns):
						report.error('Namespace ${ns.name} cannot be called', pos);
					case SymBuiltin(n, _):
						final bt = builtinType(n);
						if (bt != null)
							return applyCall(bt, args, pos, n);
						report.error('$n is a type and cannot be called', pos);
					case _:
				}
				for (a in args)
					typeOf(a);
				return TyAny;

			case _:
				return applyCall(typeOf(callee), args, pos, calleeName(callee));
		}
	}

	function applyCall(ft:Ty, args:Array<Expr>, pos:Position, name:String):Ty {
		switch ft {
			case TyGeneric(tps, TyFun(params, min, ret, variadic)):
				return applyGenericCall(tps, params, min, ret, variadic, args, pos, name);
			case TyFun(params, min, ret, variadic):
				if (args.length < min || (!variadic && args.length > params.length)) {
					final want = variadic ? '$min or more' : (min == params.length ? '$min' : '$min to ${params.length}');
					report.error('\'$name\' expects $want argument(s) but got ${args.length}', pos);
				}
				for (i in 0...args.length) {
					if (i < params.length)
						expect(args[i], params[i], 'argument ${i + 1} of \'$name\'');
					else
						value(typeOf(args[i]), args[i].pos);
				}
				return ret;
			case TyAny:
				for (a in args)
					typeOf(a);
				return TyAny;
			case _:
				for (a in args)
					typeOf(a);
				report.error('\'$name\' is not a function (it is ${typeName(ft)})', pos);
				return TyAny;
		}
	}

	/**
	 * A call to a generic function. Its type parameters are worked out from the arguments: first
	 * from those that are not anonymous functions, then from anonymous functions, whose untyped
	 * parameters take the types found so far (`registerHandler(Ping, m => ...)` makes `m` a Ping).
	 * A type parameter no argument decides is its constraint, or Any.
	 */
	function applyGenericCall(tps:Array<TypeParamInfo>, params:Array<Ty>, min:Int, ret:Ty, variadic:Bool, args:Array<Expr>, pos:Position,
			name:String):Ty {
		if (args.length < min || (!variadic && args.length > params.length)) {
			final want = variadic ? '$min or more' : (min == params.length ? '$min' : '$min to ${params.length}');
			report.error('\'$name\' expects $want argument(s) but got ${args.length}', pos);
		}
		final found = new Map<TypeParamInfo, Ty>();
		final types:Array<Null<Ty>> = [for (_ in args) null];
		for (lambdas in [false, true])
			for (i in 0...args.length) {
				if (i >= params.length || args[i].expr.match(ELambda(_)) != lambdas)
					continue;
				// what is known so far guides literals and anonymous functions
				final guide = substitute(params[i], found, tps, !lambdas);
				types[i] = typeOf(args[i], guide);
				infer(params[i], types[i], tps, found);
			}
		final resolved = new Map<TypeParamInfo, Ty>();
		for (tp in tps) {
			final t = found.get(tp);
			if (t == null) {
				resolved.set(tp, tp.constraint != null ? tp.constraint : TyAny);
			} else {
				if (tp.constraint != null && !assignable(t, tp.constraint))
					report.error('\'$name\' needs ${tp.name} to be ${typeName(tp.constraint)}, but it is ${typeName(t)} here', pos);
				resolved.set(tp, t);
			}
		}
		for (i in 0...args.length) {
			if (i >= params.length) {
				value(typeOf(args[i]), args[i].pos);
				continue;
			}
			final want = substitute(params[i], resolved, tps, false);
			final context = 'argument ${i + 1} of \'$name\'';
			if (types[i] == TyVoid)
				report.error('Expected ${typeName(want)} but this has no value ($context)', args[i].pos);
			else if (!assignable(types[i], want))
				report.error('Expected ${typeName(want)} but found ${typeName(types[i])} ($context)', args[i].pos);
		}
		return substitute(ret, resolved, tps, false);
	}

	/**
	 * `t` with the type parameters in `tps` replaced by what `found` has for them. One it has
	 * nothing for becomes Any when `toAny`, otherwise its constraint (or Any).
	 */
	static function substitute(t:Ty, found:Map<TypeParamInfo, Ty>, tps:Array<TypeParamInfo>, toAny:Bool):Ty {
		final sub = (x:Ty) -> substitute(x, found, tps, toAny);
		return switch t {
			case TyParam(tp) if (tps.contains(tp)):
				final f = found.get(tp);
				f != null ? f : (toAny || tp.constraint == null ? TyAny : tp.constraint);
			case TyArray(e): TyArray(sub(fix(e)));
			case TyDict(k, v): TyDict(sub(fix(k)), sub(fix(v)));
			case TyClassOf(c): TyClassOf(sub(c));
			case TyFun(ps, m, r, v): TyFun(ps.map(sub), m, sub(r), v);
			case TyGeneric(inner, fn): TyGeneric(inner, sub(fn));
			case _: t;
		}
	}

	/** Matches parameter type `param` against argument type `arg`, noting what the type parameters in `tps` must be. */
	static function infer(param:Ty, arg:Ty, tps:Array<TypeParamInfo>, found:Map<TypeParamInfo, Ty>) {
		switch [param, arg] {
			case [TyParam(tp), _] if (tps.contains(tp)):
				if (arg == TyNull || arg == TyVoid)
					return;
				final had = found.get(tp);
				if (had == null) {
					found.set(tp, arg);
				} else {
					final u = unify(had, arg);
					if (u != null)
						found.set(tp, u);
				}
			case [TyArray(a), TyArray(b)]:
				infer(fix(a), fix(b), tps, found);
			case [TyDict(k1, v1), TyDict(k2, v2)]:
				infer(fix(k1), fix(k2), tps, found);
				infer(fix(v1), fix(v2), tps, found);
			case [TyClassOf(a), TyClassOf(b)]:
				infer(a, b, tps, found);
			case [TyFun(p1, _, r1, _), TyFun(p2, _, r2, _)]:
				for (i in 0...Std.int(Math.min(p1.length, p2.length)))
					infer(p1[i], p2[i], tps, found);
				infer(r1, r2, tps, found);
			case _:
		}
	}

	static function calleeName(e:Expr):String {
		return switch e.expr {
			case EIdent(n) | EField(_, n): n;
			case _: "expression";
		}
	}

	// ================================================================== names and members

	function identType(name:String, pos:Position):Ty {
		final l = findLocal(name);
		if (l != null)
			return l.ty;
		if (cls != null) {
			final m = cls.findMember(name);
			if (m != null) {
				checkAccess(m, pos);
				if (!m.isStatic && staticCtx)
					report.error('Instance member \'$name\' cannot be used in a static context', pos);
				return memberRead(m, pos);
			}
		}
		return switch p.lookup(name, ctx) {
			case null:
				report.error('Unknown identifier \'$name\'', pos);
				TyAny;
			case sym:
				symValueType(sym, name, pos);
		}
	}

	function symValueType(sym:Sym, name:String, pos:Position):Ty {
		return switch sym {
			case SymVar(v):
				checkFileAccess(v.decl.modifiers, v.ctx, name, pos);
				varTypeOf(v.decl, v.ctx, null, true);
			case SymFunc(f):
				checkFileAccess(f.decl.modifiers, f.ctx, name, pos);
				funcType(f.decl, f.ctx);
			case SymBuiltin(n, _):
				final bt = builtinType(n);
				if (bt == null) {
					report.error('$n is a type, not a value', pos);
					TyAny;
				} else bt;
			case SymClass(c):
				// the class itself, as in getComponent(Sprite): Class<Sprite>
				checkFileAccess(c.decl.modifiers, c.ctx, name, pos);
				TyClassOf(TyClass(c));
			case SymNamespace(ns):
				report.error('Namespace ${ns.name} is not a value', pos);
				TyAny;
		}
	}

	/** The namespace, class or builtin type that `e` names, if it names one. */
	function staticTarget(e:Expr):Null<Sym> {
		switch e.expr {
			case EIdent(name):
				if (findLocal(name) != null || (cls != null && cls.findMember(name) != null))
					return null;
				final sym = p.lookup(name, ctx);
				if (sym != null && sym.match(SymNamespace(_) | SymClass(_) | SymBuiltin(_, _)))
					return sym;
				return null;
			case EField(o, name):
				switch staticTarget(o) {
					case SymNamespace(ns):
						final m = ns.members.get(name);
						if (m != null && m.match(SymNamespace(_) | SymClass(_) | SymBuiltin(_, _))) {
							switch m {
								case SymClass(c): checkFileAccess(c.decl.modifiers, c.ctx, name, e.pos);
								case _:
							}
							return m;
						}
					case _:
				}
				return null;
			case _:
				return null;
		}
	}

	/** `Namespace.member` or `Class.staticMember`. */
	function staticMember(s:Sym, name:String, pos:Position):Ty {
		switch s {
			case SymNamespace(ns):
				final m = ns.members.get(name);
				if (m == null) {
					report.error('Namespace ${ns.name} has no member \'$name\'', pos);
					return TyAny;
				}
				return symValueType(m, name, pos);
			case SymClass(c):
				final m = c.findMember(name);
				if (m == null) {
					report.error('Class ${c.name} has no member \'$name\'', pos);
					return TyAny;
				}
				if (!m.isStatic) {
					report.error('\'$name\' is an instance member of ${c.name}; use it on an instance', pos);
					return TyAny;
				}
				checkAccess(m, pos);
				return memberRead(m, pos);
			case SymBuiltin(n, _):
				report.error('$n has no static member \'$name\'', pos);
				return TyAny;
			case _:
				return TyAny;
		}
	}

	function memberType(t:Ty, name:String, pos:Position):Ty {
		switch t {
			case TyAny:
				return TyAny;
			case TyParam(tp) if (tp.constraint != null && name != "toString"):
				// T : Base has Base's members
				return memberType(tp.constraint, name, pos);
			case TyNull:
				report.error('null has no member \'$name\'', pos);
				return TyAny;
			case TyClass(c):
				final m = c.findMember(name);
				if (m == null) {
					if (name == "toString")
						return TyFun([], 0, TyString, false);
					if (c.hasUntypedAncestor())
						return TyAny; // inherited from a Lua class
					report.error('${c.name} has no member \'$name\'', pos);
					return TyAny;
				}
				if (m.isStatic)
					report.error('\'$name\' is static; use ${m.owner.name}.$name', pos);
				checkAccess(m, pos);
				return memberRead(m, pos);
			case _:
				final b = builtinMember(t, name);
				if (b == null) {
					report.error('${typeName(t)} has no member \'$name\'', pos);
					return TyAny;
				}
				return b;
		}
	}

	function superMember(name:String, pos:Position):Ty {
		if (cls == null || staticCtx) {
			report.error("'super' can only be used in instance methods and constructors", pos);
			return TyAny;
		}
		final m = cls.superClass != null ? cls.superClass.findMember(name) : null;
		if (m == null) {
			if (name == "toString")
				return TyFun([], 0, TyString, false);
			if (cls.hasUntypedAncestor())
				return TyAny;
			report.error(cls.superClass == null ? 'Class ${cls.name} has no superclass' : 'Superclass ${cls.superClass.name} has no member \'$name\'', pos);
			return TyAny;
		}
		checkAccess(m, pos);
		return memberRead(m, pos);
	}

	/** The value of member `m` where it is read; a property without a getter cannot be. */
	function memberRead(m:MemberInfo, pos:Position):Ty {
		switch m.kind {
			case MProperty(null, _):
				report.error('\'${m.name}\' has a setter but no getter, so it cannot be read', pos);
				return TyAny;
			case _:
				return memberValueType(m);
		}
	}

	/** Type of an assignment target; reports targets that cannot be assigned. */
	function lvalueType(e:Expr):Ty {
		if (onCompletion != null)
			switch e.expr {
				case EIdent(name) | EField(_, name) if (name == Completion.MARKER):
					return typeOf(e);
				case _:
			}
		switch e.expr {
			case EIdent(name):
				final l = findLocal(name);
				if (l != null) {
					if (l.isFunc)
						report.error('Cannot assign to function \'$name\'', e.pos);
					else if (l.isConst == true)
						constAssigned(name, e.pos);
					return l.ty;
				}
				if (cls != null && cls.findMember(name) != null)
					return memberLvalue(cls.findMember(name), e.pos, !staticCtx);
				return switch p.lookup(name, ctx) {
					case SymVar(v):
						checkFileAccess(v.decl.modifiers, v.ctx, name, e.pos);
						if (v.decl.isConst == true)
							constAssigned(name, e.pos);
						varTypeOf(v.decl, v.ctx, null, true);
					case null:
						report.error('Unknown identifier \'$name\'', e.pos);
						TyAny;
					case _:
						report.error('Cannot assign to \'$name\'', e.pos);
						TyAny;
				}
			case EField({expr: ESuper}, name):
				final m = cls != null && cls.superClass != null ? cls.superClass.findMember(name) : null;
				return m != null ? memberLvalue(m, e.pos, true) : superMember(name, e.pos);
			case EField(o, name):
				switch staticTarget(o) {
					case SymNamespace(ns):
						return switch ns.members.get(name) {
							case SymVar(v):
								checkFileAccess(v.decl.modifiers, v.ctx, name, e.pos);
								if (v.decl.isConst == true)
									constAssigned(name, e.pos);
								varTypeOf(v.decl, v.ctx, null, true);
							case null:
								report.error('Namespace ${ns.name} has no member \'$name\'', e.pos);
								TyAny;
							case _:
								report.error('Cannot assign to ${ns.name}.$name', e.pos);
								TyAny;
						}
					case SymClass(c):
						final m = c.findMember(name);
						if (m == null || !m.isStatic)
							return staticMember(SymClass(c), name, e.pos);
						return memberLvalue(m, e.pos, false);
					case SymBuiltin(n, _):
						report.error('Cannot assign to $n.$name', e.pos);
						return TyAny;
					case _:
				}
				var t = value(typeOf(o), o.pos);
				switch t {
					case TyParam({constraint: c}) if (c != null): t = c; // T : Base has Base's members
					case _:
				}
				switch t {
					case TyClass(c):
						final m = c.findMember(name);
						if (m != null)
							return memberLvalue(m, e.pos, true);
						return memberType(t, name, e.pos);
					case TyAny:
						return TyAny;
					case _:
						if (builtinMember(t, name) != null)
							report.error('\'$name\' of ${typeName(t)} cannot be assigned', e.pos);
						else
							memberType(t, name, e.pos);
						return TyAny;
				}
			case EIndex(o, _):
				final t = value(typeOf(o), o.pos);
				if (t == TyString) {
					report.error("Strings cannot be changed; a character cannot be assigned", e.pos);
					return TyAny;
				}
				return typeOf(e);
			case _:
				return TyAny; // reported by the parser
		}
	}

	function memberLvalue(m:MemberInfo, pos:Position, viaInstance:Bool):Ty {
		switch m.kind {
			case MProperty(_, null):
				report.error('\'${m.name}\' has a getter but no setter, so it cannot be assigned', pos);
				return TyAny;
			case MProperty(_, setter):
				checkAccess({name: m.name, isStatic: m.isStatic, kind: MMethod(setter), owner: m.owner}, pos);
				if (!m.isStatic && staticCtx && !viaInstance)
					report.error('Instance member \'${m.name}\' cannot be used in a static context', pos);
				return setter.params.length == 1 ? typeOfHint(setter.params[0].type, m.owner.ctx) : TyAny;
			case _:
		}
		checkAccess(m, pos);
		if (!m.isStatic && staticCtx && !viaInstance)
			report.error('Instance member \'${m.name}\' cannot be used in a static context', pos);
		switch m.kind {
			case MMethod(_):
				report.error('Cannot assign to method \'${m.name}\'', pos);
				return TyAny;
			case MField(v):
				if (v.isConst == true)
					constAssigned(m.name, pos);
				return memberValueType(m);
			case MProperty(_, _):
				return memberValueType(m);
		}
	}

	function constAssigned(name:String, pos:Position)
		report.error('Cannot assign to constant \'$name\'', pos);

	function checkAccess(m:MemberInfo, pos:Position) {
		final mods = m.modifiers();
		if (mods.contains(MPrivate) && cls != m.owner)
			report.error('\'${m.name}\' is private to ${m.owner.name}', pos);
		else if (mods.contains(MProtected) && (cls == null || !cls.isSubclassOf(m.owner)))
			report.error('\'${m.name}\' is protected in ${m.owner.name}', pos);
	}

	function checkFileAccess(mods:Array<Modifier>, declCtx:Ctx, name:String, pos:Position) {
		if (mods.contains(MPrivate) && declCtx.file != ctx.file)
			report.error('\'$name\' is private to ${Paths.withoutDirectory(declCtx.file.path)}', pos);
	}

	// ================================================================== declared types

	/** Resolves a type annotation, reporting unknown types. */
	function annotation(t:Null<TypeHint>, pos:Position):Ty {
		if (t == null)
			return TyAny;
		return fix(p.resolveType(t, ctx, pos, true));
	}

	function typeOfHint(t:Null<TypeHint>, declCtx:Ctx):Ty
		return t == null ? TyAny : fix(p.resolveType(t, declCtx));

	/** Type of a namespace variable or field; infers (and checks) `:=` initializers once. */
	function varTypeOf(v:VarDecl, declCtx:Ctx, declCls:Null<ClassInfo>, isStatic:Bool):Ty {
		final cached = varTypes.get(v);
		if (cached != null)
			return cached;
		var ty:Ty;
		if (v.type != null) {
			ty = typeOfHint(v.type, declCtx);
		} else if (v.init != null) {
			if (inferring.exists(v)) {
				report.error('Cannot infer the type of \'${v.name}\': its value refers to itself', v.pos);
				return TyAny;
			}
			inferring.set(v, true);
			final saved = {ctx: ctx, cls: cls, staticCtx: staticCtx};
			ctx = declCtx;
			cls = declCls;
			staticCtx = isStatic;
			ty = TyAny;
			withScopes(() -> ty = inferred(value(typeOf(v.init), v.init.pos), v));
			ctx = saved.ctx;
			cls = saved.cls;
			staticCtx = saved.staticCtx;
			inferring.remove(v);
			checkedInits.set(v, true);
		} else {
			ty = TyAny;
		}
		varTypes.set(v, ty);
		return ty;
	}

	function memberValueType(m:MemberInfo):Ty {
		return switch m.kind {
			case MField(v): varTypeOf(v, m.owner.ctx, m.owner, m.isStatic);
			case MMethod(f): funcType(f, m.owner.ctx);
			case MProperty(g, s): propertyType(g, s, m.owner.ctx);
		}
	}

	/** A property's type: what its getter returns, or what its setter takes. */
	function propertyType(getter:Null<FuncDecl>, setter:Null<FuncDecl>, declCtx:Ctx):Ty {
		if (getter != null)
			return getter.ret != null ? typeOfHint(getter.ret, declCtx) : implicitReturn(getter.body);
		if (setter != null && setter.params.length == 1)
			return typeOfHint(setter.params[0].type, declCtx);
		return TyAny;
	}

	function funcType(f:FuncDecl, declCtx:Ctx):Ty {
		final inner = p.genericCtx(f, declCtx);
		final fn = TyFun([for (prm in f.params) typeOfHint(prm.type, inner)], minArgs(f.params),
			f.ret != null ? typeOfHint(f.ret, inner) : implicitReturn(f.body), false);
		final tps = p.typeParamsOf(f, declCtx);
		return tps.length > 0 ? TyGeneric(tps, fn) : fn;
	}

	/** Signature of `new C(...)`: C's constructor, or the nearest superclass's. */
	function ctorType(c:ClassInfo):Ty {
		var k = c;
		var guard = 0;
		while (k != null && guard++ < 100) {
			if (k.ctor != null)
				return TyFun([for (prm in k.ctor.params) typeOfHint(prm.type, k.ctx)], minArgs(k.ctor.params), TyVoid, false);
			if (k.foreignSuper != null)
				return TyFun([], 0, TyVoid, true); // a Lua class's constructor: anything goes
			k = k.superClass;
		}
		return TyFun([], 0, TyVoid, false);
	}

	static function minArgs(params:Array<Param>):Int {
		var n = 0;
		for (prm in params) {
			if (prm.defaultValue != null || prm.optional == true)
				break;
			n++;
		}
		return n;
	}

	static function implicitReturn(body:Array<Stmt>):Ty
		return body.exists(returnsValue) ? TyAny : TyVoid;

	static function builtinType(name:String):Null<Ty> {
		return switch name {
			case "print": TyFun([], 0, TyVoid, true);
			case "args": TyFun([], 0, TyArray(TyString), false);
			case "require": TyFun([TyString], 1, TyAny, false);
			case "String": TyFun([TyAny], 1, TyString, false);
			case "Int" | "Long": TyFun([TyAny], 1, TyInt, false);
			case "Float" | "Double" | "Number": TyFun([TyAny], 1, TyFloat, false);
			case "Bool": TyFun([TyAny], 1, TyBool, false);
			case _: null;
		}
	}

	/** Members of String, Array and Dictionary (implemented by the runtime). */
	static function builtinMember(t:Ty, name:String):Null<Ty> {
		inline function fn(params:Array<Ty>, ret:Ty, ?min:Int):Ty
			return TyFun(params, min != null ? min : params.length, ret, false);
		if (name == "toString" && t != TyVoid)
			return fn([], TyString);
		return switch t {
			case TyArray(el):
				final e = fix(el);
				switch name {
					case "length": TyInt;
					case "append" | "push": fn([e], TyVoid);
					case "pop": fn([], e);
					case "insert": fn([TyInt, e], TyVoid);
					case "removeAt": fn([TyInt], e);
					case "indexOf": fn([e], TyInt);
					case "contains": fn([e], TyBool);
					case "clear": fn([], TyVoid);
					case "join": fn([TyString], TyString, 0);
					case _: null;
				}
			case TyDict(k0, v0):
				final k = fix(k0), v = fix(v0);
				switch name {
					case "length": TyInt;
					case "keys": fn([], TyArray(k));
					case "values": fn([], TyArray(v));
					case "count": fn([], TyInt);
					case "containsKey": fn([k], TyBool);
					case "remove": fn([k], TyBool);
					case "clear": fn([], TyVoid);
					case _: null;
				}
			case TyString:
				switch name {
					case "length": TyInt;
					case "toUpper" | "toLower" | "trim": fn([], TyString);
					case "charAt": fn([TyInt], TyString);
					case "contains" | "startsWith" | "endsWith": fn([TyString], TyBool);
					case "indexOf": fn([TyString, TyInt], TyInt, 1);
					case "substring": fn([TyInt, TyInt], TyString, 1);
					case "split": fn([TyString], TyArray(TyString));
					case "replace": fn([TyString, TyString], TyString);
					case _: null;
				}
			case _: null;
		}
	}

	// ================================================================== type relations

	/** Unknown/Any becomes TyAny, recursively. */
	static function fix(t:Null<Ty>):Ty {
		return switch t {
			case null: TyAny;
			case TyArray(e): TyArray(fix(e));
			case TyDict(k, v): TyDict(fix(k), fix(v));
			case _: t;
		}
	}

	static function isNumeric(t:Ty):Bool
		return t == TyInt || t == TyFloat;

	static function same(a:Ty, b:Ty):Bool {
		return switch [a, b] {
			case [TyArray(x), TyArray(y)]: same(fix(x), fix(y));
			case [TyDict(k1, v1), TyDict(k2, v2)]: same(fix(k1), fix(k2)) && same(fix(v1), fix(v2));
			case [TyClass(x), TyClass(y)]: x == y;
			case [TyParam(x), TyParam(y)]: x == y;
			case [TyClassOf(x), TyClassOf(y)]: same(x, y);
			case [TyGeneric(p1, f1), TyGeneric(p2, f2)]: p1.length == p2.length && same(f1, renamed(f2, p2, p1));
			case [TyFun(p1, m1, r1, v1), TyFun(p2, m2, r2, v2)]:
				p1.length == p2.length && m1 == m2 && v1 == v2 && same(r1, r2) && [for (i in 0...p1.length) same(p1[i], p2[i])].foreach(x -> x);
			case _: Type.enumIndex(a) == Type.enumIndex(b) && Type.enumParameters(a).length == 0;
		}
	}

	static function sameOrAny(a:Ty, b:Ty):Bool
		return a == TyAny || b == TyAny || same(a, b);

	/** Can a value of type `from` be stored where `to` is expected? */
	public static function assignable(from:Ty, to:Ty):Bool {
		if (from == TyAny || to == TyAny)
			return true;
		return switch [from, to] {
			case [TyNull, TyInt | TyFloat | TyBool | TyVoid]: false;
			case [TyNull, _]: true;
			case [TyInt, TyFloat]: true;
			case [TyClass(a), TyClass(b)]: a.isSubclassOf(b);
			case [TyClassOf(a), TyClassOf(b)]: assignable(a, b);
			case [TyFun(_, _, _, _) | TyGeneric(_, _), _] if (Project.isAnyFunc(to)): true; // any function fits Func
			case [TyParam(a), _]: same(from, to) || (a.constraint != null && assignable(a.constraint, to));
			// a generic function used as a value works as one taking its constraints (or Any)
			case [TyGeneric(ps, f), _]: assignable(erase(f, ps), to);
			case [_, TyGeneric(ps, f)]: assignable(from, erase(f, ps));
			case [TyArray(a), TyArray(b)]: sameOrAny(fix(a), fix(b));
			case [TyDict(k1, v1), TyDict(k2, v2)]: sameOrAny(fix(k1), fix(k2)) && sameOrAny(fix(v1), fix(v2));
			case [TyFun(p1, m1, r1, _), TyFun(p2, m2, r2, _)]:
				// A function fits where it can be called the way the expected type is: it needs no
				// more arguments than callers must pass, takes what they pass (it may ignore some),
				// and returns what they expect (anything, when they expect Void).
				m1 <= m2 && [for (i in 0...Std.int(Math.min(p1.length, p2.length))) assignable(p2[i], p1[i])].foreach(x -> x)
					&& (r2 == TyVoid || (r1 != TyVoid && assignable(r1, r2)));
			case _: same(from, to);
		}
	}

	/** An override keeps the parameters and may narrow the return type. */
	static function overrides(mine:Ty, theirs:Ty):Bool {
		return switch [mine, theirs] {
			case [TyGeneric(p1, f1), TyGeneric(p2, f2)]:
				p1.length == p2.length && overrides(f1, renamed(f2, p2, p1));
			case [TyGeneric(_, _), _] | [_, TyGeneric(_, _)]:
				false;
			case [TyFun(p1, m1, r1, _), TyFun(p2, m2, r2, _)]:
				p1.length == p2.length && m1 == m2 && [for (i in 0...p1.length) same(p1[i], p2[i])].foreach(x -> x) && assignable(r1, r2);
			case _: false;
		}
	}

	/** `t` with type parameters `from` replaced by `to` (two generic functions' own, compared side by side). */
	static function renamed(t:Ty, from:Array<TypeParamInfo>, to:Array<TypeParamInfo>):Ty {
		final m = new Map<TypeParamInfo, Ty>();
		for (i in 0...from.length)
			m.set(from[i], TyParam(to[i]));
		return substitute(t, m, from, true);
	}

	/** Generic function type `fn` with its type parameters `tps` replaced by their constraints, or Any. */
	static function erase(fn:Ty, tps:Array<TypeParamInfo>):Ty
		return substitute(fn, new Map(), tps, false);

	/** The common type of two values, or null when they have none. */
	static function unify(a:Ty, b:Ty):Null<Ty> {
		if (same(a, b))
			return a;
		if (a == TyAny || b == TyAny)
			return TyAny;
		if (isNumeric(a) && isNumeric(b))
			return TyFloat;
		if (a == TyNull && assignable(TyNull, b))
			return b;
		if (b == TyNull && assignable(TyNull, a))
			return a;
		switch [a, b] {
			case [TyClass(x), TyClass(y)]:
				var c = x;
				while (c != null) {
					if (y.isSubclassOf(c))
						return TyClass(c);
					c = c.superClass;
				}
			case _:
		}
		return null;
	}

	/** Element type for a literal: the common type, or Any when the items differ. */
	static function unifyAll(types:Array<Ty>):Ty {
		if (types.length == 0)
			return TyAny;
		var u:Null<Ty> = types[0];
		for (t in types) {
			u = unify(u, t);
			if (u == null)
				return TyAny;
		}
		return u == TyNull ? TyAny : u;
	}

	public static function typeName(t:Ty):String {
		return switch t {
			case TyString: "String";
			case TyInt: "Int";
			case TyFloat: "Float";
			case TyBool: "Bool";
			case TyVoid: "Void";
			case TyAny: "Any";
			case TyNull: "null";
			case TyArray(e): 'Array<${typeName(fix(e))}>';
			case TyDict(k, v): 'Dictionary<${typeName(fix(k))}, ${typeName(fix(v))}>';
			case TyClass(c): c.qualifiedName;
			case _ if (Project.isAnyFunc(t)): "Func";
			case TyFun(ps, _, r, variadic): "(" + ps.map(typeName).join(", ") + (variadic ? "..." : "") + ") -> " + typeName(r);
			case TyClassOf(c): 'Class<${typeName(c)}>';
			case TyParam(tp): tp.name;
			case TyGeneric(tps, fn):
				"<" + [for (tp in tps) tp.name + (tp.constraint != null ? ' : ${typeName(tp.constraint)}' : "")].join(", ") + ">" + typeName(fn);
		}
	}

	// ================================================================== completion

	static final ARRAY_MEMBERS = ["length", "append", "push", "pop", "insert", "removeAt", "indexOf", "contains", "clear", "join", "toString"];
	static final DICT_MEMBERS = ["length", "count", "keys", "values", "containsKey", "remove", "clear", "toString"];
	static final STRING_MEMBERS = [
		"length", "toUpper", "toLower", "trim", "charAt", "contains", "startsWith", "endsWith", "indexOf", "substring", "split", "replace", "toString"
	];

	/** Everything a name could refer to here: locals, members, namespaces, builtins, keywords. */
	function scopeCompletions():Array<CompletionItem> {
		final out = new CompletionList();
		var i = scopes.length;
		while (i-- > 0)
			for (name => l in scopes[i])
				out.add(name, l.isFunc ? CompletionKind.FunctionKind : CompletionKind.VariableKind, typeName(l.ty));
		if (cls != null) {
			for (item in classCompletions(cls, staticCtx))
				out.push(item);
			if (!staticCtx) {
				out.add("this", CompletionKind.KeywordKind, cls.qualifiedName);
				if (cls.superClass != null || cls.foreignSuper != null)
					out.add("super", CompletionKind.KeywordKind, cls.superClass != null ? cls.superClass.qualifiedName : "");
			}
		}
		for (item in globalCompletions(ctx))
			out.push(item);
		return out.items;
	}

	/** Names visible anywhere in `ctx` (no locals or members), and the keywords. */
	public function globalCompletions(ctx:Ctx):Array<CompletionItem> {
		final out = new CompletionList();
		var ns = ctx.ns;
		while (ns != null) {
			for (name => s in ns.members)
				out.add(name, symKind(s), symDetail(s));
			ns = ns.parent;
		}
		for (u in ctx.file.usings)
			switch u {
				case SymNamespace(uns):
					for (name => s in uns.members)
						out.add(name, symKind(s), symDetail(s));
				case SymClass(c):
					out.add(c.name, CompletionKind.ClassKind, c.qualifiedName);
				case SymBuiltin(n, _):
					out.add(n, symKind(u), symDetail(u));
				case _:
			}
		for (name => s in Project.GLOBAL_BUILTINS)
			out.add(name, symKind(s), symDetail(s));
		for (k in Type.allEnums(Keyword))
			if (!k.match(KThis | KSuper)) // added by scopeCompletions where they can be used
				out.add(TokenTools.keywordName(k), CompletionKind.KeywordKind, "");
		return out.items;
	}

	/** Members of `c` and its superclasses: the static ones, or the instance ones. */
	function classCompletions(c:ClassInfo, statics:Bool):Array<CompletionItem> {
		final out = new CompletionList();
		var k = c;
		var guard = 0;
		while (k != null && guard++ < 100) {
			for (m in k.members)
				if (m.isStatic == statics && !isAccessorMethod(m))
					out.add(m.name, m.kind.match(MMethod(_)) ? CompletionKind.MethodKind : CompletionKind.FieldKind, typeName(memberValueType(m)));
			if (k.superClass == null && k.foreignSuper != null)
				for (item in foreignCompletions(k.foreignSuper, statics))
					out.push(item);
			k = k.superClass;
		}
		if (!statics)
			out.add("toString", CompletionKind.MethodKind, "() -> String");
		return out.items;
	}

	/** The get_x/set_x method of a property: completion lists the property instead. */
	static function isAccessorMethod(m:MemberInfo):Bool {
		return switch m.kind {
			case MMethod(f): f.property != null;
			case _: false;
		}
	}

	/** Members of the Lua class a `var X := require("...")` holds, from `foreignMembers`. */
	function foreignCompletions(v:VarInfo, statics:Bool):Array<CompletionItem> {
		if (foreignMembers == null)
			return [];
		return switch v.decl.init {
			case {expr: ECall(_, [{expr: EConst(CString(module))}])}: foreignMembers(module, statics);
			case _: [];
		}
	}

	static function requireModule(v:Null<VarInfo>):Null<String> {
		if (v == null)
			return null;
		return switch v.decl.init {
			case {expr: ECall(_, [{expr: EConst(CString(module))}])}: module;
			case _: null;
		}
	}

	function noteForeign(name:String, module:Null<String>) {
		if (module == null)
			return;
		final l = scopes[scopes.length - 1].get(name);
		if (l != null)
			l.lua = module;
	}

	/** The first Lua class among `c` and its superclasses' superclasses. */
	static function foreignBase(c:ClassInfo):Null<String> {
		var k = c;
		var guard = 0;
		while (k != null && guard++ < 100) {
			if (k.foreignSuper != null)
				return requireModule(k.foreignSuper);
			k = k.superClass;
		}
		return null;
	}

	/** The type `foreignMembers` gives `name` in Lua class `module` (and its superclasses, which the host includes). */
	function foreignMemberType(module:Null<String>, name:String, statics:Bool):Null<String> {
		if (module == null || foreignMembers == null)
			return null;
		for (item in foreignMembers(module, statics))
			if (item.label == name)
				return item.type;
		return null;
	}

	/**
	 * Completion only: what `e` holds when fizzle types it as Any but the host knows,
	 * because it comes from a Lua class (`this.rootNode`, `App.global`, `node.getParent()`).
	 * A Lua class name such as "sunaba.core.Node", a builtin type name such as "String", or null.
	 */
	function foreignType(e:Expr):Null<String> {
		switch e.expr {
			case EIdent(name):
				final l = findLocal(name);
				if (l != null)
					return l.lua;
				if (cls != null && cls.findMember(name) == null && !staticCtx)
					return foreignMemberType(foreignBase(cls), name, false);
				return null;
			case EField(o, name):
				switch o.expr {
					case EThis | ESuper:
						return cls == null || cls.findMember(name) != null ? null : foreignMemberType(foreignBase(cls), name, false);
					case _:
				}
				final lua = requireVarNamed(o);
				if (lua != null)
					return foreignMemberType(requireModule(lua), name, true);
				final t = value(typeOf(o), o.pos);
				switch t {
					case TyClass(c) if (c.findMember(name) == null):
						return foreignMemberType(foreignBase(c), name, false);
					case TyAny:
						final ft = foreignType(o);
						return ft != null ? foreignMemberType(ft, name, false) : null;
					case _:
						return null;
				}
			case ECall(callee, _):
				return switch callee.expr {
					case EField(_, _) | EIdent(_): foreignType(callee);
					case _: null;
				}
			case ENew(type, _):
				return requireModule(p.luaClassVar(type, ctx));
			case _:
				return null;
		}
	}

	/** Completions for a type the host named: a builtin type, or a Lua class. */
	function namedTypeCompletions(name:String):Array<CompletionItem> {
		return switch name {
			case "String": typeCompletions(TyString);
			case "Int": typeCompletions(TyInt);
			case "Float": typeCompletions(TyFloat);
			case "Bool": typeCompletions(TyBool);
			case "Array": typeCompletions(TyArray(null));
			case "Any" | "Void" | "Dynamic": [];
			case _: foreignMembers != null ? foreignMembers(name, false) : [];
		}
	}

	/** The `var X := require("...")` that `e` names, if it is a plain name for one. */
	function requireVarNamed(e:Expr):Null<VarInfo> {
		switch e.expr {
			case EIdent(name):
				if (findLocal(name) != null || (cls != null && cls.findMember(name) != null))
					return null;
				switch p.lookup(name, ctx) {
					case SymVar(v) if (Project.isRequireVar(v.decl)):
						return v;
					case _:
				}
			case _:
		}
		return null;
	}

	/** What can follow `x.` when `x` has type `t`. */
	function typeCompletions(t:Ty):Array<CompletionItem> {
		final names = switch t {
			case TyClass(c): return classCompletions(c, false);
			case TyParam({constraint: c}) if (c != null): return typeCompletions(c);
			case TyArray(_): ARRAY_MEMBERS;
			case TyDict(_, _): DICT_MEMBERS;
			case TyString: STRING_MEMBERS;
			case TyInt | TyFloat | TyBool: ["toString"];
			case _: [];
		}
		final out = new CompletionList();
		for (n in names) {
			final mt = builtinMember(t, n);
			out.add(n, mt != null && mt.match(TyFun(_, _, _, _)) ? CompletionKind.MethodKind : CompletionKind.FieldKind, mt != null ? typeName(mt) : "");
		}
		return out.items;
	}

	/** What can follow `Namespace.` or `Class.` */
	function staticCompletions(s:Sym):Array<CompletionItem> {
		return switch s {
			case SymNamespace(ns):
				final out = new CompletionList();
				for (name => m in ns.members)
					out.add(name, symKind(m), symDetail(m));
				out.items;
			case SymClass(c): classCompletions(c, true);
			case _: [];
		}
	}

	static function symKind(s:Sym):CompletionKind {
		return switch s {
			case SymNamespace(_): CompletionKind.NamespaceKind;
			case SymClass(_): CompletionKind.ClassKind;
			case SymVar(_): CompletionKind.VariableKind;
			case SymFunc(_): CompletionKind.FunctionKind;
			case SymBuiltin(n, _):
				switch n {
					case "print" | "require": CompletionKind.FunctionKind;
					case _: CompletionKind.TypeKind;
				}
		}
	}

	function symDetail(s:Sym):String {
		return switch s {
			case SymNamespace(ns): "namespace " + ns.name;
			case SymClass(c): "class " + c.qualifiedName;
			case SymVar(v): typeName(varTypeOf(v.decl, v.ctx, null, true));
			case SymFunc(f): typeName(funcType(f.decl, f.ctx));
			case SymBuiltin(n, _):
				final bt = builtinType(n);
				bt != null ? typeName(bt) : "type";
		}
	}

	// ================================================================== scopes and flow

	function withScopes(fn:() -> Void) {
		final saved = {scopes: scopes, loopDepth: loopDepth, retTy: retTy, inCtor: inCtor};
		scopes = [new Map()];
		loopDepth = 0;
		inCtor = false;
		fn();
		scopes = saved.scopes;
		loopDepth = saved.loopDepth;
		retTy = saved.retTy;
		inCtor = saved.inCtor;
	}

	function declare(name:String, ty:Ty, isFunc:Bool, pos:Position, isConst = false) {
		final scope = scopes[scopes.length - 1];
		if (scope.exists(name))
			report.error('\'$name\' is already declared in this scope', pos);
		scope.set(name, {ty: ty, isFunc: isFunc, isConst: isConst});
	}

	function findLocal(name:String):Null<LocalVar> {
		var i = scopes.length;
		while (i-- > 0) {
			final l = scopes[i].get(name);
			if (l != null)
				return l;
		}
		return null;
	}

	/** Does every path through `stmts` end in a return? */
	static function returns(stmts:Array<Stmt>):Bool
		return stmts.exists(stmtReturns);

	static function stmtReturns(s:Stmt):Bool {
		return switch s.stmt {
			case SReturn(_) | SThrow(_): true;
			case SBlock(b): returns(b);
			case STry(b, cs, fin): (fin != null && returns(fin)) || (returns(b) && cs.foreach(c -> returns(c.body)));
			case SIf(_, t, o): o != null && stmtReturns(t) && stmtReturns(o);
			case SWhile({expr: EConst(CBool(true))}, b): !hasBreak(b);
			case SFor(_, null, _, b): !hasBreak(b);
			case _: false;
		}
	}

	/** Does control never continue past `s`? */
	static function endsFlow(s:Stmt):Bool {
		return switch s.stmt {
			case SReturn(_) | SBreak | SContinue | SThrow(_): true;
			case SBlock(b): b.exists(endsFlow);
			case STry(b, cs, fin): (fin != null && fin.exists(endsFlow)) || (b.exists(endsFlow) && cs.foreach(c -> c.body.exists(endsFlow)));
			case SIf(_, t, o): o != null && endsFlow(t) && endsFlow(o);
			case _: stmtReturns(s);
		}
	}

	static function hasBreak(s:Stmt):Bool {
		return switch s.stmt {
			case SBreak: true;
			case SBlock(b): b.exists(hasBreak);
			case STry(b, cs, fin): b.exists(hasBreak) || cs.exists(c -> c.body.exists(hasBreak)) || (fin != null && fin.exists(hasBreak));
			case SIf(_, t, o): hasBreak(t) || (o != null && hasBreak(o));
			case _: false;
		}
	}

	static function returnsValue(s:Stmt):Bool {
		return switch s.stmt {
			case SReturn(e): e != null;
			case SBlock(b): b.exists(returnsValue);
			case STry(b, cs, fin): b.exists(returnsValue) || cs.exists(c -> c.body.exists(returnsValue)) || (fin != null && fin.exists(returnsValue));
			case SIf(_, t, o): returnsValue(t) || (o != null && returnsValue(o));
			case SFor(_, _, _, b) | SForeach(_, _, b) | SWhile(_, b): returnsValue(b);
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
