package fizzle;

import fizzle.Ast;
import fizzle.Token;

using fizzle.Token.TokenTools;

typedef ParseResult = {
	var program:Program;
	/** Lexer and parser errors, in source order. Empty when the file parsed cleanly. */
	var errors:Array<ParseError>;
}

/**
 * Recursive-descent parser for fizzle.
 *
 * Errors don't stop parsing: each failing statement is reported and the parser skips
 * ahead to the next `;`, closing `}` or statement keyword, then carries on.
 */
class Parser {
	final tokens:Array<Token>;
	final file:String;
	var pos = 0;

	public final errors:Array<ParseError> = [];

	public static function parseString(src:String, file = "<input>"):ParseResult {
		final lexer = new Lexer(src, file);
		final tokens = lexer.tokenize();
		final parser = new Parser(tokens, file);
		final program = parser.parseProgram();
		final errors = lexer.errors.concat(parser.errors);
		errors.sort((a, b) -> a.pos.min - b.pos.min);
		return {program: program, errors: errors};
	}

	public function new(tokens:Array<Token>, file = "<input>") {
		this.tokens = tokens;
		this.file = file;
	}

	public function parseProgram():Program {
		final body = parseList(null, parseStatement);
		return {file: file, body: body};
	}

	// ---------------------------------------------------------------- token helpers

	inline function peek(offset = 0):Token
		return tokens[Std.int(Math.min(pos + offset, tokens.length - 1))];

	inline function prev():Token
		return tokens[pos - 1];

	function next():Token {
		final t = peek();
		if (t.def != TEof)
			pos++;
		return t;
	}

	inline function isEof():Bool
		return peek().def == TEof;

	function checkOp(op:String, offset = 0):Bool {
		return switch peek(offset).def {
			case TOp(o): o == op;
			case _: false;
		}
	}

	function acceptOp(op:String):Bool {
		if (checkOp(op)) {
			pos++;
			return true;
		}
		return false;
	}

	function expectOp(op:String, ?context:String):Token {
		if (checkOp(op))
			return next();
		throw unexpected('\'$op\'' + (context != null ? ' $context' : ""));
	}

	function checkKw(k:Keyword, offset = 0):Bool {
		return switch peek(offset).def {
			case TKeyword(x): x == k;
			case _: false;
		}
	}

	function acceptKw(k:Keyword):Bool {
		if (checkKw(k)) {
			pos++;
			return true;
		}
		return false;
	}

	function expectKw(k:Keyword):Token {
		if (checkKw(k))
			return next();
		throw unexpected('\'${k.keywordName()}\'');
	}

	function expectIdent(what = "identifier"):String {
		return switch peek().def {
			case TIdent(n):
				pos++;
				n;
			case _:
				throw unexpected(what);
		}
	}

	function unexpected(expected:String):ParseError {
		final t = peek();
		return new ParseError('Expected $expected but found ${t.def.describe()}', t.pos);
	}

	/** Position spanning from `start` to the last consumed token. */
	function span(start:Position):Position {
		final end = pos > 0 ? prev().pos : start;
		return {
			file: start.file,
			line: start.line,
			col: start.col,
			min: start.min,
			max: end.max > start.min ? end.max : start.max
		};
	}

	// ---------------------------------------------------------------- error recovery

	/**
	 * Parses items until `end` (an operator such as "}") or end of file.
	 * The closing token is not consumed. A failing item is reported and skipped.
	 */
	function parseList<T>(end:Null<String>, item:() -> T):Array<T> {
		final out:Array<T> = [];
		while (!isEof() && !(end != null && checkOp(end))) {
			if (acceptOp(";"))
				continue; // empty statement / stray semicolon
			final start = pos;
			try {
				out.push(item());
			} catch (e:ParseError) {
				errors.push(e);
				synchronize(start);
			}
		}
		return out;
	}

	function synchronize(start:Int) {
		if (pos == start)
			pos++;
		var depth = 0;
		while (!isEof()) {
			switch peek().def {
				case TOp(";") if (depth == 0):
					pos++;
					return;
				case TOp("{"):
					depth++;
				case TOp("}"):
					if (depth == 0)
						return;
					depth--;
					if (depth == 0) {
						pos++;
						return;
					}
				case TDirective(_) if (depth == 0):
					return;
				case TKeyword(KUsing | KNamespace | KVar | KConst | KFunc | KClass | KPublic | KPrivate | KProtected | KStatic | KIf | KFor | KForeach | KWhile |
					KReturn | KBreak | KContinue | KConstructor | KTry | KThrow) if (depth == 0):
					return;
				case _:
			}
			pos++;
		}
	}

	// ---------------------------------------------------------------- statements

	function parseStatement():Stmt {
		final start = peek();
		inline function mk(s:StmtDef):Stmt
			return {stmt: s, pos: span(start.pos)};

		switch start.def {
			case TDirective(name):
				pos++;
				var arg:Null<String> = null;
				switch peek().def {
					case TString(s):
						pos++;
						arg = s;
					case _:
				}
				acceptOp(";");
				return mk(SDirective(name, arg));

			case TKeyword(KUsing):
				pos++;
				final path = parseDottedPath(true);
				expectOp(";", "after using declaration");
				return mk(SUsing(path));

			case TKeyword(KNamespace):
				pos++;
				final path = parseDottedPath(false);
				if (acceptOp(";")) {
					final body = parseList("}", parseStatement);
					return mk(SNamespace(path, body, true));
				}
				expectOp("{", "or ';' after namespace name");
				final body = parseList("}", parseStatement);
				expectOp("}", "to close namespace");
				return mk(SNamespace(path, body, false));

			case TOp("@"):
				final meta = parseAnnotations();
				final mods = parseModifiers();
				final foreign = acceptForeign();
				if (!checkKw(KClass))
					throw unexpected("a class declaration after the annotation");
				return mk(SClass(parseClass(mods, start.pos, foreign, meta)));

			case TIdent("foreign") if (checkKw(KClass, 1)):
				pos++;
				return mk(SClass(parseClass([], start.pos, true)));

			case TKeyword(KFunc) if (checkOp("(", 1)):
				// an anonymous function used as a statement, as in `func() { ... }();`
				final e = parseExpr();
				expectOp(";", "after expression");
				return mk(SExpr(e));

			case TKeyword(KPublic | KPrivate | KProtected | KStatic | KVar | KConst | KFunc | KClass):
				final mods = parseModifiers();
				if (acceptForeign())
					return mk(SClass(parseClass(mods, start.pos, true)));
				return switch peek().def {
					case TKeyword(KVar | KConst): mk(SVar(parseVar(mods, start.pos)));
					case TKeyword(KFunc): mk(SFunc(parseFunc(mods, start.pos)));
					case TKeyword(KClass): mk(SClass(parseClass(mods, start.pos)));
					case _: throw unexpected("'var', 'const', 'func' or 'class'");
				}

			case TKeyword(KIf):
				pos++;
				expectOp("(", "after 'if'");
				final cond = parseExpr();
				expectOp(")", "after if condition");
				final then = parseStatement();
				final otherwise = acceptKw(KElse) ? parseStatement() : null;
				return mk(SIf(cond, then, otherwise));

			case TKeyword(KWhile):
				pos++;
				expectOp("(", "after 'while'");
				final cond = parseExpr();
				expectOp(")", "after while condition");
				return mk(SWhile(cond, parseStatement()));

			case TKeyword(KFor):
				pos++;
				expectOp("(", "after 'for'");
				var init:Null<Stmt> = null;
				if (!acceptOp(";")) {
					final initStart = peek().pos;
					if (checkKw(KVar) || checkKw(KConst)) {
						init = {stmt: SVar(parseVar([], initStart)), pos: span(initStart)}; // consumes ';'
					} else {
						final e = parseExpr();
						init = {stmt: SExpr(e), pos: e.pos};
						expectOp(";", "after for initializer");
					}
				}
				final cond = checkOp(";") ? null : parseExpr();
				expectOp(";", "after for condition");
				final update = checkOp(")") ? null : parseExpr();
				expectOp(")", "to close for header");
				return mk(SFor(init, cond, update, parseStatement()));

			case TKeyword(KForeach):
				pos++;
				expectOp("(", "after 'foreach'");
				final vStart = peek().pos;
				acceptKw(KVar);
				final name = expectIdent("loop variable name");
				final type = acceptOp(":") ? parseType() : null;
				final v:VarDecl = {modifiers: [], name: name, type: type, init: null, pos: span(vStart)};
				expectKw(KIn);
				final iterable = parseExpr();
				expectOp(")", "to close foreach header");
				return mk(SForeach(v, iterable, parseStatement()));

			case TKeyword(KReturn):
				pos++;
				final e = checkOp(";") ? null : parseExpr();
				expectOp(";", "after return");
				return mk(SReturn(e));

			case TKeyword(KBreak):
				pos++;
				expectOp(";", "after 'break'");
				return mk(SBreak);

			case TKeyword(KContinue):
				pos++;
				expectOp(";", "after 'continue'");
				return mk(SContinue);

			case TKeyword(KThrow):
				pos++;
				final e = parseExpr();
				expectOp(";", "after throw");
				return mk(SThrow(e));

			case TKeyword(KTry):
				pos++;
				final body = parseBlock();
				final catches:Array<CatchClause> = [];
				while (checkKw(KCatch)) {
					final cStart = peek().pos;
					pos++;
					expectOp("(", "after 'catch'");
					final name = expectIdent("exception variable name");
					final type = acceptOp(":") ? parseType() : null;
					expectOp(")", "to close catch");
					final cbody = parseBlock();
					catches.push({name: name, type: type, body: cbody, pos: span(cStart)});
				}
				final fin = acceptKw(KFinally) ? parseBlock() : null;
				if (catches.length == 0 && fin == null)
					throw unexpected("'catch' or 'finally' after try block");
				return mk(STry(body, catches, fin));

			case TOp("{"):
				return mk(SBlock(parseBlock()));

			case _:
				final e = parseExpr();
				expectOp(";", "after expression");
				return mk(SExpr(e));
		}
	}

	function parseBlock():Array<Stmt> {
		expectOp("{");
		final body = parseList("}", parseStatement);
		expectOp("}", "to close block");
		return body;
	}

	/** `A.B.C`, optionally ending in `.*` when `allowWildcard`. */
	function parseDottedPath(allowWildcard:Bool):Array<String> {
		final path = [expectIdent()];
		while (acceptOp(".")) {
			if (allowWildcard && acceptOp("*")) {
				path.push("*");
				break;
			}
			path.push(expectIdent());
		}
		return path;
	}

	function parseModifiers():Array<Modifier> {
		final mods:Array<Modifier> = [];
		while (true) {
			final t = peek();
			final m = switch t.def {
				case TKeyword(KPublic): MPublic;
				case TKeyword(KPrivate): MPrivate;
				case TKeyword(KProtected): MProtected;
				case TKeyword(KStatic): MStatic;
				case _: return mods;
			}
			pos++;
			if (mods.contains(m))
				errors.push(new ParseError('Duplicate modifier ${t.def.describe()}', t.pos));
			else if (isAccess(m) && Lambda.exists(mods, isAccess))
				errors.push(new ParseError('Conflicting access modifier ${t.def.describe()}', t.pos));
			mods.push(m);
		}
	}

	static function isAccess(m:Modifier):Bool
		return m != MStatic;

	/** `var name [: Type] [= expr | := expr];`, or `const name [: Type] (= expr | := expr);` */
	function parseVar(mods:Array<Modifier>, start:Position, foreign = false):VarDecl {
		final isConst = acceptKw(KConst);
		if (!isConst)
			expectKw(KVar);
		final name = expectIdent("variable name");
		var type:Null<TypeHint> = null;
		var init:Null<Expr> = null;
		if (acceptOp(":"))
			type = parseType();
		if (checkOp(":=")) {
			if (type != null)
				errors.push(new ParseError("':=' infers the type; use '=' when a type is given", peek().pos));
			pos++;
			init = parseExpr();
		} else if (acceptOp("=")) {
			init = parseExpr();
		}
		if (isConst && init == null && !foreign)
			errors.push(new ParseError('Constant \'$name\' needs a value', span(start)));
		expectOp(";", isConst ? "after constant declaration" : "after variable declaration");
		final v:VarDecl = {modifiers: mods, name: name, type: type, init: init, pos: span(start)};
		if (isConst)
			v.isConst = true;
		return v;
	}

	function parseFunc(mods:Array<Modifier>, start:Position, foreign = false):FuncDecl {
		expectKw(KFunc);
		final name = expectIdent("function name");
		final typeParams = checkOp("<") ? parseTypeParams() : null;
		final params = parseParams();
		final ret = acceptOp(":") ? parseType() : null;
		final body = parseMemberBody(foreign);
		final f:FuncDecl = {modifiers: mods, name: name, params: params, ret: ret, body: body, pos: span(start)};
		if (typeParams != null)
			f.typeParams = typeParams;
		return f;
	}

	/** `<T, U : Base>` after a function's name. */
	function parseTypeParams():Array<TypeParamDecl> {
		expectOp("<");
		final out:Array<TypeParamDecl> = [];
		do {
			final start = peek().pos;
			final name = expectIdent("type parameter name");
			final constraint = acceptOp(":") ? parseType() : null;
			out.push({name: name, constraint: constraint, pos: span(start)});
		} while (acceptOp(","));
		expectOp(">", "to close type parameters");
		return out;
	}

	/**
	 * The body of a class member. A member of a foreign class has none: it ends with `;`, and
	 * its body is empty. Only foreign class members can leave it out.
	 */
	function parseMemberBody(foreign:Bool):Array<Stmt> {
		if (foreign) {
			if (checkOp("{")) {
				errors.push(new ParseError("Members of a foreign class have no body; end the declaration with ';'", peek().pos));
				parseBlock();
				return [];
			}
			expectOp(";", "after a foreign class member, which has no body");
			return [];
		}
		if (checkOp(";")) {
			errors.push(new ParseError("Only members of a foreign class can leave out their body", peek().pos));
			pos++;
			return [];
		}
		return parseBlock();
	}

	/** `foreign` before `class`; it is not a reserved word. */
	function acceptForeign():Bool {
		if (peek().def.match(TIdent("foreign")) && checkKw(KClass, 1)) {
			pos++;
			return true;
		}
		return false;
	}

	/** `@name` or `@name(args)`, any number of them. */
	function parseAnnotations():Array<Annotation> {
		final out:Array<Annotation> = [];
		while (checkOp("@")) {
			final start = next().pos;
			final name = expectIdent("annotation name");
			final args = checkOp("(") ? parseArgs() : [];
			out.push({name: name, args: args, pos: span(start)});
		}
		return out;
	}

	/** `get name() : T { }` or `set name(value : T) { }`; `get` and `set` are not reserved words. */
	function parseAccessor(accessor:String, mods:Array<Modifier>, start:Position, foreign = false):FuncDecl {
		pos++;
		final name = expectIdent("property name");
		final params = parseParams();
		final ret = acceptOp(":") ? parseType() : null;
		final body = parseMemberBody(foreign);
		return {
			modifiers: mods,
			name: accessor + "_" + name,
			property: name,
			params: params,
			ret: ret,
			body: body,
			pos: span(start)
		};
	}

	/** `operator +(other : T) : R { }`; `operator` is not a reserved word. */
	function parseOperator(mods:Array<Modifier>, start:Position, foreign = false):FuncDecl {
		pos++;
		final symbol = next();
		final op = switch symbol.def {
			case TOp(o): o;
			case _: "";
		}
		if (op == "[")
			acceptOp("]");
		final problem = fizzle.sema.Operators.undeclarable(op);
		if (problem != null)
			errors.push(new ParseError(problem, symbol.pos));
		final params = parseParams();
		final ret = acceptOp(":") ? parseType() : null;
		final body = parseMemberBody(foreign);
		return {
			modifiers: mods,
			name: "operator " + op,
			op: op,
			params: params,
			ret: ret,
			body: body,
			pos: span(start)
		};
	}

	function parseParams():Array<Param> {
		expectOp("(", "to start parameter list");
		final params:Array<Param> = [];
		if (!checkOp(")")) {
			do {
				final pStart = peek().pos;
				final optional = acceptOp("?");
				final name = expectIdent("parameter name");
				final type = acceptOp(":") ? parseType() : null;
				final def = acceptOp("=") ? parseExpr() : null;
				if (optional && def != null)
					errors.push(new ParseError('Parameter \'$name\' is optional (?) and has a default value; use one or the other', def.pos));
				final prm:Param = {name: name, type: type, defaultValue: def, pos: span(pStart)};
				if (optional)
					prm.optional = true;
				params.push(prm);
			} while (acceptOp(","));
		}
		expectOp(")", "to close parameter list");
		return params;
	}

	function parseClass(mods:Array<Modifier>, start:Position, foreign = false, ?meta:Array<Annotation>, nested = false):ClassDecl {
		final kw = peek();
		expectKw(KClass);
		final name = checkKw(KExtends) || checkOp("{") ? impliedClassName(kw.pos, nested) : expectIdent("class name");
		final superClass = acceptKw(KExtends) ? parseType() : null;
		expectOp("{", "to start class body");
		final members = parseList("}", () -> parseMember(foreign));
		expectOp("}", "to close class body");
		final c:ClassDecl = {modifiers: mods, name: name, superClass: superClass, members: members, pos: span(start)};
		if (foreign)
			c.foreign = true;
		if (meta != null && meta.length > 0)
			c.meta = meta;
		return c;
	}

	/**
	 * The name of a class declared without one (`class { ... }` or `class extends Base { ... }`):
	 * its file's name, without directory or extension, so `Player.fz` declares `Player`.
	 */
	function impliedClassName(pos:Position, nested:Bool):String {
		if (nested) {
			errors.push(new ParseError("A nested class needs a name", pos));
			return "<anonymous>";
		}
		var base = file;
		final q = base.indexOf("?");
		if (fizzle.sema.Paths.scheme(base) != null && q >= 0)
			base = base.substr(0, q);
		final name = fizzle.sema.Paths.withoutExtension(fizzle.sema.Paths.withoutDirectory(base));
		if (!fizzle.sema.Paths.isIdentifier(name)) {
			errors.push(new ParseError('Class needs a name: the file name \'$name\' is not a valid class name', pos));
			return "<anonymous>";
		}
		return name;
	}

	function parseMember(foreign = false):ClassMember {
		final meta = parseAnnotations();
		final start = peek().pos;
		final mods = parseModifiers();
		final kind = switch peek().def {
			case TKeyword(KVar | KConst):
				final v = parseVar(mods, start, foreign);
				if (foreign && v.init != null)
					errors.push(new ParseError('Field \'${v.name}\' of a foreign class cannot have an initial value', v.init.pos));
				FVar(v);
			case TKeyword(KFunc) if (checkKw(KNew, 1)): // `func new(...)`: a constructor, as in Haxe
				pos += 2;
				final params = parseParams();
				FConstructor(mods, params, parseMemberBody(foreign));
			case TKeyword(KFunc): FFunc(parseFunc(mods, start, foreign));
			case TIdent(accessor = "get" | "set") if (peek(1).def.match(TIdent(_)) && checkOp("(", 2)):
				FFunc(parseAccessor(accessor, mods, start, foreign));
			case TIdent("operator") if (peek(1).def.match(TOp(_))):
				FFunc(parseOperator(mods, start, foreign));
			case TKeyword(KClass): FClass(parseClass(mods, start, false, null, true));
			case TKeyword(KConstructor):
				pos++;
				final params = parseParams();
				FConstructor(mods, params, parseMemberBody(foreign));
			case _: throw unexpected("'var', 'const', 'func', 'constructor' or 'class'");
		}
		if (meta.length > 0)
			switch kind {
				case FFunc(f) if (f.property == null && f.op == null):
					f.meta = meta;
				case _:
					errors.push(new ParseError('In a class, @${meta[0].name} can only be before a method', meta[0].pos));
			}
		return {kind: kind, pos: span(start)};
	}

	// ---------------------------------------------------------------- types

	/** `A.B<T, U>[]`, or a function type: `(A, B) -> R`, `A -> R` (right-associative). */
	function parseType():TypeHint {
		if (checkOp("(")) {
			pos++;
			final args:Array<TypeHint> = [];
			if (!checkOp(")")) {
				do
					args.push(parseType())
				while (acceptOp(","));
			}
			expectOp(")", "to close function type parameters");
			expectOp("->", "in function type");
			return TFunc(args, parseType());
		}
		final t = parseSimpleType();
		if (acceptOp("->"))
			return TFunc(t.match(TPath(["Void"], [])) ? [] : [t], parseType());
		return t;
	}

	function parseSimpleType():TypeHint {
		final path = parseDottedPath(false);
		final params:Array<TypeHint> = [];
		if (acceptOp("<")) {
			do
				params.push(parseType())
			while (acceptOp(","));
			expectOp(">", "to close type parameters");
		}
		var t = TPath(path, params);
		while (checkOp("[") && checkOp("]", 1)) {
			pos += 2;
			t = TArray(t);
		}
		return t;
	}

	// ---------------------------------------------------------------- expressions

	static final ASSIGN_OPS = ["=", "+=", "-=", "*=", "/=", "%="];

	/** Binary operator precedence; higher binds tighter. `is` shares the relational level. */
	public static function binaryPrecedence(op:String):Int {
		return switch op {
			case "||": 1;
			case "&&": 2;
			case "==" | "!=": 3;
			case "<" | ">" | "<=" | ">=" | "is": 4;
			case "+" | "-": 5;
			case "*" | "/" | "%": 6;
			case _: -1;
		}
	}

	public function parseExpr():Expr
		return parseAssign();

	function parseAssign():Expr {
		final start = peek().pos;
		final target = parseTernary();
		switch peek().def {
			case TOp(op) if (ASSIGN_OPS.contains(op)):
				final opTok = next();
				switch target.expr {
					case EIdent(_) | EField(_, _) | EIndex(_, _):
					case _: errors.push(new ParseError("Invalid assignment target", opTok.pos));
				}
				final value = parseAssign();
				return {expr: EAssign(op, target, value), pos: span(start)};
			case _:
				return target;
		}
	}

	function parseTernary():Expr {
		final start = peek().pos;
		final cond = parseBinary(1);
		if (!acceptOp("?"))
			return cond;
		final then = parseAssign();
		expectOp(":", "in conditional expression");
		final otherwise = parseAssign();
		return {expr: ETernary(cond, then, otherwise), pos: span(start)};
	}

	function parseBinary(minPrec:Int):Expr {
		final start = peek().pos;
		var left = parseUnary();
		while (true) {
			final op = switch peek().def {
				case TOp(o): o;
				case TKeyword(KIs): "is";
				case _: break;
			}
			final prec = binaryPrecedence(op);
			if (prec < minPrec)
				break;
			pos++;
			if (op == "is") {
				left = {expr: EIs(left, parseType()), pos: span(start)};
			} else {
				final right = parseBinary(prec + 1);
				left = {expr: EBinop(op, left, right), pos: span(start)};
			}
		}
		return left;
	}

	function parseUnary():Expr {
		final start = peek();
		switch start.def {
			case TOp(op = "!" | "-" | "+" | "++" | "--"):
				pos++;
				final e = parseUnary();
				return {expr: EUnop(op, false, e), pos: span(start.pos)};
			case _:
				return parsePostfix();
		}
	}

	function parsePostfix():Expr {
		final start = peek().pos;
		var e = parsePrimary();
		while (true) {
			switch peek().def {
				case TOp("."):
					pos++;
					final name = expectIdent("field name");
					e = {expr: EField(e, name), pos: span(start)};
				case TOp("("):
					final args = parseArgs();
					e = {expr: ECall(e, args), pos: span(start)};
				case TOp("["):
					pos++;
					final index = parseExpr();
					expectOp("]", "to close index");
					e = {expr: EIndex(e, index), pos: span(start)};
				case TOp(op = "++" | "--"):
					pos++;
					e = {expr: EUnop(op, true, e), pos: span(start)};
				case _:
					return e;
			}
		}
	}

	function parseArgs():Array<Expr> {
		expectOp("(");
		final args:Array<Expr> = [];
		if (!checkOp(")")) {
			do
				args.push(parseExpr())
			while (acceptOp(","));
		}
		expectOp(")", "to close argument list");
		return args;
	}

	/** Is the `(` here the start of `(params) => ...`? */
	function isArrowLambda():Bool {
		var depth = 0;
		var i = 0;
		while (true) {
			switch peek(i).def {
				case TOp("(" | "[" | "{"):
					depth++;
				case TOp(")" | "]" | "}"):
					depth--;
					if (depth == 0)
						return checkOp("=>", i + 1);
				case TEof:
					return false;
				case _:
			}
			i++;
		}
	}

	/** The body after `=>`: a block, or an expression that is returned. */
	function lambda(params:Array<Param>, ret:Null<TypeHint>, arrow:Bool, start:Position):Expr {
		if (checkOp("{")) {
			final body = parseBlock();
			return {expr: ELambda({params: params, ret: ret, body: body, exprBody: false, arrow: arrow}), pos: span(start)};
		}
		final e = parseExpr();
		final body:Array<Stmt> = [{stmt: SReturn(e), pos: e.pos}];
		return {expr: ELambda({params: params, ret: ret, body: body, exprBody: true, arrow: arrow}), pos: span(start)};
	}

	function parsePrimary():Expr {
		final t = peek();
		inline function mk(e:ExprDef):Expr
			return {expr: e, pos: span(t.pos)};

		switch t.def {
			case TInt(raw, suffix):
				pos++;
				return mk(EConst(CInt(raw, suffix)));
			case TFloat(raw, suffix):
				pos++;
				return mk(EConst(CFloat(raw, suffix)));
			case TString(s):
				pos++;
				return mk(EConst(CString(s)));
			case TKeyword(KTrue):
				pos++;
				return mk(EConst(CBool(true)));
			case TKeyword(KFalse):
				pos++;
				return mk(EConst(CBool(false)));
			case TKeyword(KNull):
				pos++;
				return mk(EConst(CNull));
			case TKeyword(KThis):
				pos++;
				return mk(EThis);
			case TKeyword(KSuper):
				pos++;
				return mk(ESuper);
			case TIdent(name) if (checkOp("=>", 1)):
				// `x => body`
				pos += 2;
				final prm:Param = {name: name, type: null, defaultValue: null, pos: t.pos};
				return lambda([prm], null, true, t.pos);
			case TIdent(name):
				pos++;
				return mk(EIdent(name));
			case TKeyword(KFunc) if (checkOp("(", 1)):
				// `func(params) : T { body }`
				pos++;
				final params = parseParams();
				final ret = acceptOp(":") ? parseType() : null;
				final body = parseBlock();
				return mk(ELambda({params: params, ret: ret, body: body, exprBody: false, arrow: false}));
			case TOp("(") if (isArrowLambda()):
				// `(params) => body`
				final params = parseParams();
				expectOp("=>");
				return lambda(params, null, true, t.pos);
			case TKeyword(KNew):
				pos++;
				final type = parseType();
				final args = checkOp("(") ? parseArgs() : [];
				return mk(ENew(type, args));
			case TOp("("):
				pos++;
				final e = parseExpr();
				expectOp(")", "to close parenthesized expression");
				return e;
			case TOp("["):
				pos++;
				final values:Array<Expr> = [];
				while (!checkOp("]")) {
					values.push(parseExpr());
					if (!acceptOp(","))
						break;
				}
				expectOp("]", "to close array literal");
				return mk(EArrayLit(values));
			case TOp("{"):
				pos++;
				final entries:Array<DictEntry> = [];
				while (!checkOp("}")) {
					final key = parseExpr();
					expectOp(":", "between dictionary key and value");
					final value = parseExpr();
					entries.push({key: key, value: value});
					if (!acceptOp(","))
						break;
				}
				expectOp("}", "to close dictionary literal");
				return mk(EDictLit(entries));
			case _:
				throw unexpected("expression");
		}
	}
}
