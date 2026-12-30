package fizzle;

import fizzle.Token.Position;

typedef Program = {
	var file:String;
	var body:Array<Stmt>;
}

/** A type annotation: `Int`, `Std.Collections.List`, `Dictionary<String, Any>`, `Any[]`. */
enum TypeHint {
	TPath(path:Array<String>, params:Array<TypeHint>);
	TArray(of:TypeHint);
	/** A function type: `(Int, String) -> Bool`, `() -> Void`, or `Int -> Int`. */
	TFunc(args:Array<TypeHint>, ret:TypeHint);
}

enum Modifier {
	MPublic;
	MPrivate;
	MProtected;
	MStatic;
}

enum Constant {
	CInt(raw:String, suffix:String);
	CFloat(raw:String, suffix:String);
	CString(value:String);
	CBool(value:Bool);
	CNull;
}

typedef Expr = {
	var expr:ExprDef;
	var pos:Position;
}

typedef DictEntry = {
	var key:Expr;
	var value:Expr;
}

enum ExprDef {
	EConst(c:Constant);
	EIdent(name:String);
	EThis;
	ESuper;
	EField(e:Expr, name:String);
	EIndex(e:Expr, index:Expr);
	ECall(e:Expr, args:Array<Expr>);
	ENew(type:TypeHint, args:Array<Expr>);
	/** Prefix (`!x`, `-x`, `++x`) or postfix (`x++`) unary operator. */
	EUnop(op:String, postfix:Bool, e:Expr);
	EBinop(op:String, left:Expr, right:Expr);
	/** `=`, `+=`, `-=`, `*=`, `/=`, `%=`. */
	EAssign(op:String, target:Expr, value:Expr);
	/** `e is Type` */
	EIs(e:Expr, type:TypeHint);
	ETernary(cond:Expr, then:Expr, otherwise:Expr);
	EArrayLit(values:Array<Expr>);
	EDictLit(entries:Array<DictEntry>);
	/**
	 * An anonymous function, which closes over the variables around it:
	 * `func(x : Int) : Int { return x * 2; }`, `(x, y) => x + y`, `x => { ... }`.
	 */
	ELambda(f:LambdaDecl);
}

typedef LambdaDecl = {
	var params:Array<Param>;
	var ret:Null<TypeHint>;
	/** An expression body (`x => x * 2`) is a single `return` statement here. */
	var body:Array<Stmt>;
	var exprBody:Bool;
	/** Written with `=>` rather than `func`. */
	var arrow:Bool;
}

typedef Param = {
	var name:String;
	var type:Null<TypeHint>;
	var defaultValue:Null<Expr>;
	/** `?name : T`: may be left out of a call, and is then null. */
	var ?optional:Bool;
	var pos:Position;
}

/** A type parameter of a generic function: `T`, or `T : Base`, which only takes Base and its subclasses. */
typedef TypeParamDecl = {
	var name:String;
	var constraint:Null<TypeHint>;
	var pos:Position;
}

typedef VarDecl = {
	var modifiers:Array<Modifier>;
	var name:String;
	/** null when inferred (`var x := 5`) or omitted. */
	var type:Null<TypeHint>;
	var init:Null<Expr>;
	var pos:Position;
	/** Declared with `const`: it needs a value and cannot be assigned again. */
	var ?isConst:Bool;
}

typedef FuncDecl = {
	var modifiers:Array<Modifier>;
	/** For a getter or setter, its method name: `get_x` or `set_x`. */
	var name:String;
	/**
	 * Set for a getter (`get x() : T { }`) or setter (`set x(value : T) { }`) in a class: the
	 * property's name, "x". The method is named `get_x` or `set_x`, as Haxe names them.
	 */
	var ?property:String;
	/**
	 * Set for an operator (`operator +(other : V) : V { }`) in a class: the operator's symbol,
	 * "+". Its name is then "operator +". One without parameters is a prefix operator.
	 */
	var ?op:String;
	/** Annotations before a method: `@op(A + B)`. */
	var ?meta:Array<Annotation>;
	/** `func first<T>(items : Array<T>) : T`: the function's type parameters, if it has any. */
	var ?typeParams:Array<TypeParamDecl>;
	var params:Array<Param>;
	var ret:Null<TypeHint>;
	var body:Array<Stmt>;
	var pos:Position;
}

typedef ClassDecl = {
	var modifiers:Array<Modifier>;
	var name:String;
	var superClass:Null<TypeHint>;
	var members:Array<ClassMember>;
	var pos:Position;
	/**
	 * `foreign class`: declares the members of a class that already exists in Lua (one
	 * compiled from Haxe, for example). Its members have no bodies, and no code is generated.
	 */
	var ?foreign:Bool;
	/** Annotations before the class, such as `@require("sunaba.core.BaseClass")`. */
	var ?meta:Array<Annotation>;
}

/** `@name` or `@name(args)`. */
typedef Annotation = {
	var name:String;
	var args:Array<Expr>;
	var pos:Position;
}

typedef ClassMember = {
	var kind:ClassMemberKind;
	var pos:Position;
}

enum ClassMemberKind {
	FVar(v:VarDecl);
	FFunc(f:FuncDecl);
	FConstructor(modifiers:Array<Modifier>, params:Array<Param>, body:Array<Stmt>);
	FClass(c:ClassDecl);
}

typedef Stmt = {
	var stmt:StmtDef;
	var pos:Position;
}

enum StmtDef {
	/** `using A.B.C;` (a trailing `.*` is kept as a "*" path element). */
	SUsing(path:Array<String>);
	/**
	 * `namespace A.B { ... }` or file-scoped `namespace A.B;`.
	 * For the file-scoped form, `body` holds every statement after it.
	 */
	SNamespace(path:Array<String>, body:Array<Stmt>, fileScoped:Bool);
	/** `#import "./file.fz"`. The name is not validated by the parser. */
	SDirective(name:String, arg:Null<String>);
	SVar(v:VarDecl);
	SFunc(f:FuncDecl);
	SClass(c:ClassDecl);
	SExpr(e:Expr);
	SBlock(body:Array<Stmt>);
	SIf(cond:Expr, then:Stmt, otherwise:Null<Stmt>);
	SFor(init:Null<Stmt>, cond:Null<Expr>, update:Null<Expr>, body:Stmt);
	SForeach(v:VarDecl, iterable:Expr, body:Stmt);
	SWhile(cond:Expr, body:Stmt);
	SReturn(e:Null<Expr>);
	SBreak;
	SContinue;
	/** `try { } catch (e : T) { } ... finally { }`: at least one catch or a finally. */
	STry(body:Array<Stmt>, catches:Array<CatchClause>, finally_:Null<Array<Stmt>>);
	/** `throw value;` */
	SThrow(e:Expr);
}

/** `catch (name : Type) { body }`. Without a type (or with Any) the clause catches everything. */
typedef CatchClause = {
	var name:String;
	var type:Null<TypeHint>;
	var body:Array<Stmt>;
	var pos:Position;
}
