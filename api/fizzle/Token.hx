package fizzle;

/** A location in a source file. `min`/`max` are character offsets (max exclusive). */
typedef Position = {
	var file:String;
	var line:Int;
	var col:Int;
	var min:Int;
	var max:Int;
}

enum Keyword {
	KUsing;
	KNamespace;
	KVar;
	KConst;
	KFunc;
	KClass;
	KExtends;
	KConstructor;
	KPublic;
	KPrivate;
	KProtected;
	KStatic;
	KReturn;
	KIf;
	KElse;
	KFor;
	KForeach;
	KIn;
	KWhile;
	KBreak;
	KContinue;
	KNew;
	KThis;
	KSuper;
	KTrue;
	KFalse;
	KNull;
	KIs;
	KTry;
	KCatch;
	KFinally;
	KThrow;
}

enum TokenDef {
	TIdent(name:String);
	TKeyword(k:Keyword);
	/** Integer literal; `suffix` is e.g. "L" or "". */
	TInt(raw:String, suffix:String);
	/** Float literal; `suffix` is e.g. "f", "d" or "". */
	TFloat(raw:String, suffix:String);
	TString(value:String);
	/** `#name`, e.g. `#import`. */
	TDirective(name:String);
	/** Operators and punctuation: `+`, `:=`, `{`, `;` ... */
	TOp(op:String);
	TEof;
}

typedef Token = {
	var def:TokenDef;
	var pos:Position;
}

class ParseError {
	public final message:String;
	public final pos:Position;

	public function new(message:String, pos:Position) {
		this.message = message;
		this.pos = pos;
	}

	public function toString():String {
		return '${pos.file}:${pos.line}:${pos.col}: $message';
	}
}

class TokenTools {
	public static function keywordName(k:Keyword):String {
		return switch k {
			case KUsing: "using";
			case KNamespace: "namespace";
			case KVar: "var";
			case KConst: "const";
			case KFunc: "func";
			case KClass: "class";
			case KExtends: "extends";
			case KConstructor: "constructor";
			case KPublic: "public";
			case KPrivate: "private";
			case KProtected: "protected";
			case KStatic: "static";
			case KReturn: "return";
			case KIf: "if";
			case KElse: "else";
			case KFor: "for";
			case KForeach: "foreach";
			case KIn: "in";
			case KWhile: "while";
			case KBreak: "break";
			case KContinue: "continue";
			case KNew: "new";
			case KThis: "this";
			case KSuper: "super";
			case KTrue: "true";
			case KFalse: "false";
			case KNull: "null";
			case KIs: "is";
			case KTry: "try";
			case KCatch: "catch";
			case KFinally: "finally";
			case KThrow: "throw";
		}
	}

	public static function describe(t:TokenDef):String {
		return switch t {
			case TIdent(n): 'identifier \'$n\'';
			case TKeyword(k): 'keyword \'${keywordName(k)}\'';
			case TInt(r, s) | TFloat(r, s): 'number \'$r$s\'';
			case TString(_): "string literal";
			case TDirective(n): 'directive \'#$n\'';
			case TOp(op): '\'$op\'';
			case TEof: "end of file";
		}
	}
}
