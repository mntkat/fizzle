package fizzle.sema;

import fizzle.Ast;
import fizzle.sema.Symbols;

/** The declared operator an expression uses. */
typedef OperatorUse = {
	/** The operator, or one of them when `ambiguous`. */
	var info:OperatorInfo;
	/** `a > b` and `a >= b` use b's `operator <` and `operator <=`. */
	var swapped:Bool;
	/** Several fit, and an Any operand leaves the choice to run time (or none fits best, an error). */
	var ambiguous:Bool;
}

/**
 * Finds the operator a class declares for an expression's operand types.
 *
 * An operator is an `operator +` member, or a method marked `@op(A + B)`.
 *
 * `a + b` uses an `operator +(right)` of a's class or its superclasses, or else a
 * `static operator +(left, right)` of b's. When several take the operands, the one with the
 * most specific parameter types is used; a subclass's hides its superclass's with the same types.
 */
class Operators {
	/** The operators a class can declare, and the Lua metamethod for each. */
	public static final EVENTS = [
		"+" => "__add",
		"-" => "__sub",
		"*" => "__mul",
		"/" => "__div",
		"%" => "__mod",
		"==" => "__eq",
		"<" => "__lt",
		"<=" => "__le"
	];

	/** Why a class cannot declare `op`, or null when it can. */
	public static function undeclarable(op:String):Null<String> {
		if (EVENTS.exists(op))
			return null;
		final hint = switch op {
			case "!=": "declare operator == instead; a != b is its opposite";
			case ">": "declare operator < instead; a > b is b < a";
			case ">=": "declare operator <= instead; a >= b is b <= a";
			case "+=" | "-=" | "*=" | "/=" | "%=":
				final binary = op.charAt(0);
				'declare operator $binary instead; a $op b is a = a $binary b';
			case _: "only + - * / % == < and <= can be";
		}
		return 'Operator $op cannot be declared: $hint';
	}

	public static function isComparison(op:String):Bool
		return op == "==" || op == "<" || op == "<=";

	/** The Lua metamethod for a declared operator. */
	public static function event(o:OperatorInfo):String
		return o.unary ? "__unm" : EVENTS.get(o.op);

	/** What the operator takes: its right operand, or both when it is static. */
	public static function paramTypes(p:Project, o:OperatorInfo):Array<Ty>
		return [for (prm in o.decl.params) known(p.resolveType(prm.type, o.owner.ctx))];

	/** The method that does an operator's work. */
	public static function methodName(p:Project, o:OperatorInfo):String
		return o.method != null ? o.method : signature(p, o);

	/** The operator and its operand types, as a name: overloads have different ones, overrides the same. */
	public static function signature(p:Project, o:OperatorInfo):String
		return ["__op_" + event(o).substr(2)].concat(paramTypes(p, o).map(typeId)).join("_");

	static function typeId(t:Ty):String {
		return switch t {
			case TyString: "String";
			case TyInt: "Int";
			case TyFloat: "Float";
			case TyBool: "Bool";
			case TyArray(e): "Array_" + typeId(known(e));
			case TyDict(k, v): "Dictionary_" + typeId(known(k)) + "_" + typeId(known(v));
			case TyClass(c): c.qualifiedName.split(".").join("_");
			case TyFun(_, _, _, _): "Func";
			case _: "Any";
		}
	}

	/** The operator for `lt op rt`, or for the prefix operator `op lt` when `rt` is null. */
	public static function find(p:Project, op:String, lt:Ty, rt:Null<Ty>):Null<OperatorUse> {
		lt = bounded(lt);
		if (rt != null)
			rt = bounded(rt);
		final unsure = lt == TyAny || rt == TyAny;
		if (op == "==" || op == "!=")
			// comparing with null never calls an operator
			return lt == TyNull || rt == TyNull ? null : pick(p, instanceOperators(p, "==", lt, rt), false, unsure);
		if (op == ">" || op == ">=")
			return pick(p, instanceOperators(p, op == ">" ? "<" : "<=", rt, lt), true, unsure);
		if (op == "+" && (lt == TyString || rt == TyString))
			return null;
		final found = pick(p, instanceOperators(p, op, lt, rt), false, unsure);
		return found != null || rt == null ? found : pick(p, staticOperators(p, op, lt, rt), false, unsure);
	}

	/** The operators `op` declares in class `c`, those with more specific operand types first. */
	public static function mostSpecificFirst(p:Project, c:ClassInfo):Array<OperatorInfo> {
		final out:Array<OperatorInfo> = [];
		for (o in c.operators) {
			var at = 0;
			while (at < out.length && !moreSpecific(p, o, out[at]))
				at++;
			out.insert(at, o);
		}
		return out;
	}

	static function instanceOperators(p:Project, op:String, left:Ty, right:Null<Ty>):Array<OperatorInfo> {
		return candidates(p, op, left, false, types -> right == null ? types.length == 0 : types.length == 1 && TypeChecker.assignable(right, types[0]));
	}

	static function staticOperators(p:Project, op:String, left:Ty, right:Ty):Array<OperatorInfo> {
		return candidates(p, op, right, true,
			types -> types.length == 2 && TypeChecker.assignable(left, types[0]) && TypeChecker.assignable(right, types[1]));
	}

	static function candidates(p:Project, op:String, of:Ty, isStatic:Bool, fits:Array<Ty>->Bool):Array<OperatorInfo> {
		final out:Array<OperatorInfo> = [];
		final names = new Map<String, Bool>();
		var c = switch of {
			case TyClass(k): k;
			case _: null;
		}
		var guard = 0;
		while (c != null && guard++ < 100) {
			for (o in c.operators) {
				if (o.op != op || o.isStatic != isStatic || !fits(paramTypes(p, o)))
					continue;
				final name = signature(p, o);
				if (!names.exists(name)) {
					names.set(name, true);
					out.push(o);
				}
			}
			c = c.superClass;
		}
		return out;
	}

	static function pick(p:Project, from:Array<OperatorInfo>, swapped:Bool, unsure:Bool):Null<OperatorUse> {
		if (from.length == 0)
			return null;
		if (unsure && from.length > 1)
			return {info: from[0], swapped: swapped, ambiguous: true};
		for (o in from) {
			var best = true;
			for (other in from)
				if (other != o && !moreSpecific(p, o, other))
					best = false;
			if (best)
				return {info: o, swapped: swapped, ambiguous: false};
		}
		return {info: from[0], swapped: swapped, ambiguous: true};
	}

	/** Does `a` only take operands that `b` takes too, and not the other way round? */
	static function moreSpecific(p:Project, a:OperatorInfo, b:OperatorInfo):Bool {
		final at = paramTypes(p, a), bt = paramTypes(p, b);
		if (at.length != bt.length)
			return false;
		var narrower = false;
		for (i in 0...at.length) {
			if (!within(at[i], bt[i]))
				return false;
			if (!within(bt[i], at[i]))
				narrower = true;
		}
		return narrower;
	}

	static function within(a:Ty, b:Ty):Bool
		return b == TyAny || (a != TyAny && TypeChecker.assignable(a, b));

	/** `T : Base` has Base's operators. */
	static function bounded(t:Ty):Ty {
		return switch t {
			case TyParam({constraint: c}) if (c != null): bounded(c);
			case _: t;
		}
	}

	static function known(t:Null<Ty>):Ty
		return t == null ? TyAny : t;
}
