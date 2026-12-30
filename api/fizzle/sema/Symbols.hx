package fizzle.sema;

import fizzle.Ast;
import fizzle.Token;

/**
 * A static type. Code that only infers types loosely (the Lua generator) uses `null` for
 * "unknown"; the type checker uses `TyAny` and the checker-only `TyNull` and `TyFun`.
 */
enum Ty {
	TyString;
	TyInt;
	TyFloat;
	TyBool;
	TyVoid;
	TyArray(elem:Null<Ty>);
	TyDict(key:Null<Ty>, value:Null<Ty>);
	TyClass(c:ClassInfo);
	/** Dynamic: assignable to and from everything, any member access allowed. */
	TyAny;
	/** The type of the `null` literal. */
	TyNull;
	/** A function or method. Arguments past `minArgs` are optional; `variadic` takes any number. */
	TyFun(params:Array<Ty>, minArgs:Int, ret:Ty, variadic:Bool);
	/**
	 * `Class<T>`: a class itself, used as a value, as in `entity.getComponent(Sprite)`. At run
	 * time it is the class's table, which Haxe code takes where it wants a `Class<T>`.
	 */
	TyClassOf(of:Ty);
	/** A type parameter of a generic function, inside that function: `T` in `func f<T>(x : T)`. */
	TyParam(p:TypeParamInfo);
	/**
	 * A generic function: `fn` (a TyFun) mentions `params`, which each call works out from
	 * its arguments.
	 */
	TyGeneric(params:Array<TypeParamInfo>, fn:Ty);
}

/** A generic function's type parameter. Compared by identity: each declaration has its own. */
class TypeParamInfo {
	public final name:String;
	/** `T : Base`: only Base (or a subclass) can stand for T; inside the function, T has Base's members. */
	public var constraint:Null<Ty> = null;

	public function new(name:String) {
		this.name = name;
	}
}

enum Sym {
	SymNamespace(ns:NsInfo);
	SymClass(c:ClassInfo);
	SymVar(v:VarInfo);
	SymFunc(f:FuncInfo);
	/** Provided by the runtime: `print`, `String`, `Array`... `ret` is the call result type. */
	SymBuiltin(name:String, ret:Null<Ty>);
}

/** Where a declaration lives: its file (for `using`) and namespace. */
typedef Ctx = {
	var file:FileInfo;
	var ns:NsInfo;
	/** Inside a generic function: its type parameters (and those of generic functions around it), by name. */
	var ?typeParams:Map<String, TypeParamInfo>;
}

class FileInfo {
	public final path:String;
	public final module:String;
	public final program:Program;
	public final usings:Array<Sym> = [];
	/** `#import` argument -> module name. */
	public final imports = new Map<String, String>();

	public function new(path:String, module:String, program:Program) {
		this.path = path;
		this.module = module;
		this.program = program;
	}
}

class NsInfo {
	/** Dotted fizzle name, "" for the root namespace. */
	public final name:String;
	/** The last part of the name. */
	public final shortName:String;
	public final parent:Null<NsInfo>;
	public final members = new Map<String, Sym>();

	public function new(name:String, shortName:String, parent:Null<NsInfo>) {
		this.name = name;
		this.shortName = shortName;
		this.parent = parent;
	}
}

typedef VarInfo = {
	var decl:VarDecl;
	var ctx:Ctx;
}

typedef FuncInfo = {
	var decl:FuncDecl;
	var ctx:Ctx;
}

enum MemberKind {
	MField(v:VarDecl);
	MMethod(f:FuncDecl);
	/**
	 * A property: reading it calls the getter, assigning it calls the setter. Either may be
	 * missing. The getter and setter are members too, as methods named get_x and set_x.
	 */
	MProperty(getter:Null<FuncDecl>, setter:Null<FuncDecl>);
}

typedef MemberInfo = {
	var name:String;
	var isStatic:Bool;
	var kind:MemberKind;
	var owner:ClassInfo;
}

/** An operator declared in a class. */
typedef OperatorInfo = {
	var decl:FuncDecl;
	/** The symbol, "+". */
	var op:String;
	/** A prefix operator: `-x`. */
	var unary:Bool;
	/** The method marked `@op(A + B)`, or null for an `operator +` member. */
	var method:Null<String>;
	/** Static operators take both operands; the right one is of the class: `2 * v`. */
	var isStatic:Bool;
	var owner:ClassInfo;
}

class ClassInfo {
	public final name:String;
	public final qualifiedName:String;
	public final decl:ClassDecl;
	public final ctx:Ctx;
	public final members = new Map<String, MemberInfo>();
	/** In source order. They have no names to look up, so they are not in `members`. */
	public final operators:Array<OperatorInfo> = [];
	public var superClass:Null<ClassInfo> = null;
	public var ctor:Null<{params:Array<Param>, body:Array<Stmt>, pos:Position}> = null;
	/** Declared in Project.PRELUDE and implemented by the runtime (e.g. Error). */
	public var isBuiltin = false;
	/**
	 * Set when the superclass is a variable holding a Lua class (`class Main extends App`,
	 * with `var App := require("sunaba.App");`). Its members are unknown, so they are Any.
	 */
	public var foreignSuper:Null<VarInfo> = null;
	/**
	 * A `foreign class`: its members are declared here, and the class itself already exists
	 * in Lua. It is `require(requirePath)` with `@require`, otherwise the global of its name.
	 */
	public var isForeign = false;
	public var requirePath:Null<String> = null;

	/**
	 * Is this class, or a superclass, a Lua class (a foreign class, or a variable holding
	 * one)? Then it is laid out as Haxe lays out classes: see __fz.extend.
	 */
	public function hasForeignAncestor():Bool {
		var c = this;
		var guard = 0;
		while (c != null && guard++ < 100) {
			if (c.foreignSuper != null || c.isForeign)
				return true;
			c = c.superClass;
		}
		return false;
	}

	/**
	 * Does this class, or a superclass, extend a variable holding a Lua class? Then some of its
	 * members are unknown, and are Any. (A foreign class declares its members.)
	 */
	public function hasUntypedAncestor():Bool {
		var c = this;
		var guard = 0;
		while (c != null && guard++ < 100) {
			if (c.foreignSuper != null)
				return true;
			c = c.superClass;
		}
		return false;
	}

	public function new(decl:ClassDecl, ns:NsInfo, file:FileInfo) {
		this.decl = decl;
		this.name = decl.name;
		this.qualifiedName = ns.name == "" ? decl.name : ns.name + "." + decl.name;
		this.ctx = {file: file, ns: ns};
	}

	/** Finds a member here or in a superclass. */
	public function findMember(name:String):Null<MemberInfo> {
		var c = this;
		var guard = 0;
		while (c != null && guard++ < 100) {
			final m = c.members.get(name);
			if (m != null)
				return m;
			c = c.superClass;
		}
		return null;
	}

	public function isSubclassOf(other:ClassInfo):Bool {
		var c = this;
		var guard = 0;
		while (c != null && guard++ < 100) {
			if (c == other)
				return true;
			c = c.superClass;
		}
		return false;
	}
}

class MemberTools {
	public static function modifiers(m:MemberInfo):Array<Modifier> {
		return switch m.kind {
			case MField(v): v.modifiers;
			case MMethod(f): f.modifiers;
			case MProperty(g, s): g != null ? g.modifiers : s.modifiers;
		}
	}

	public static function pos(m:MemberInfo):Position {
		return switch m.kind {
			case MField(v): v.pos;
			case MMethod(f): f.pos;
			case MProperty(g, s): g != null ? g.pos : s.pos;
		}
	}
}
