package fizzle;

import fizzle.Token;

/**
 * Turns fizzle source text into tokens.
 * Invalid input is reported in `errors` and skipped, so lexing always completes.
 */
class Lexer {
	static final KEYWORDS:Map<String, Keyword> = [
		"using" => KUsing, "namespace" => KNamespace, "var" => KVar, "const" => KConst, "func" => KFunc, "function" => KFunc,
		"class" => KClass, "extends" => KExtends, "constructor" => KConstructor,
		"public" => KPublic, "private" => KPrivate, "protected" => KProtected,
		"static" => KStatic, "return" => KReturn, "if" => KIf, "else" => KElse,
		"for" => KFor, "foreach" => KForeach, "in" => KIn, "while" => KWhile,
		"break" => KBreak, "continue" => KContinue, "new" => KNew, "this" => KThis,
		"super" => KSuper, "true" => KTrue, "false" => KFalse, "null" => KNull, "is" => KIs,
		"try" => KTry, "catch" => KCatch, "finally" => KFinally, "throw" => KThrow,
	];

	static final OPS2 = [":=", "==", "!=", "<=", ">=", "&&", "||", "++", "--", "+=", "-=", "*=", "/=", "%=", "=>", "->"];
	static final OPS1 = "+-*/%=<>!(){}[];,.:?@";

	final src:String;
	final file:String;
	var i = 0;
	var line = 1;
	var lineStart = 0;

	public final errors:Array<ParseError> = [];

	public function new(src:String, file = "<input>") {
		this.src = src;
		this.file = file;
	}

	public function tokenize():Array<Token> {
		final out:Array<Token> = [];
		while (true) {
			skipTrivia();
			if (i >= src.length) {
				out.push({def: TEof, pos: posFrom(i, line, i - lineStart + 1)});
				return out;
			}
			final t = readToken();
			if (t != null)
				out.push(t);
		}
	}

	inline function c(offset = 0):Int {
		final k = i + offset;
		return k < src.length ? StringTools.fastCodeAt(src, k) : -1;
	}

	function advance() {
		if (c() == "\n".code) {
			line++;
			lineStart = i + 1;
		}
		i++;
	}

	function posFrom(start:Int, startLine:Int, startCol:Int):Position {
		return {file: file, line: startLine, col: startCol, min: start, max: i};
	}

	function error(msg:String, start:Int, startLine:Int, startCol:Int) {
		errors.push(new ParseError(msg, posFrom(start, startLine, startCol)));
	}

	static inline function isDigit(ch:Int)
		return ch >= "0".code && ch <= "9".code;

	static inline function isHexDigit(ch:Int)
		return isDigit(ch) || (ch >= "a".code && ch <= "f".code) || (ch >= "A".code && ch <= "F".code);

	static inline function isIdentStart(ch:Int)
		return (ch >= "a".code && ch <= "z".code) || (ch >= "A".code && ch <= "Z".code) || ch == "_".code;

	static inline function isIdentChar(ch:Int)
		return isIdentStart(ch) || isDigit(ch);

	function skipTrivia() {
		while (i < src.length) {
			final ch = c();
			if (ch == " ".code || ch == "\t".code || ch == "\r".code || ch == "\n".code) {
				advance();
			} else if (ch == "/".code && c(1) == "/".code) {
				while (i < src.length && c() != "\n".code)
					advance();
			} else if (ch == "/".code && c(1) == "*".code) {
				final start = i, sl = line, sc = i - lineStart + 1;
				advance();
				advance();
				while (i < src.length && !(c() == "*".code && c(1) == "/".code))
					advance();
				if (i >= src.length) {
					error("Unterminated block comment", start, sl, sc);
				} else {
					advance();
					advance();
				}
			} else {
				return;
			}
		}
	}

	function readToken():Null<Token> {
		final start = i, sl = line, sc = i - lineStart + 1;
		final ch = c();
		inline function tok(def:TokenDef):Token
			return {def: def, pos: posFrom(start, sl, sc)};

		if (isIdentStart(ch)) {
			while (isIdentChar(c()))
				advance();
			final word = src.substring(start, i);
			final kw = KEYWORDS.get(word);
			return tok(kw != null ? TKeyword(kw) : TIdent(word));
		}

		if (isDigit(ch))
			return readNumber(start, sl, sc);

		if (ch == "\"".code || ch == "'".code)
			return readString(start, sl, sc);

		if (ch == "#".code) {
			advance();
			if (!isIdentStart(c())) {
				error("Expected a directive name after '#'", start, sl, sc);
				return null;
			}
			final nameStart = i;
			while (isIdentChar(c()))
				advance();
			return tok(TDirective(src.substring(nameStart, i)));
		}

		if (i + 1 < src.length) {
			final two = src.substr(i, 2);
			if (OPS2.contains(two)) {
				advance();
				advance();
				return tok(TOp(two));
			}
		}
		if (OPS1.indexOf(String.fromCharCode(ch)) >= 0) {
			advance();
			return tok(TOp(String.fromCharCode(ch)));
		}

		advance();
		error('Unexpected character \'${String.fromCharCode(ch)}\'', start, sl, sc);
		return null;
	}

	function readNumber(start:Int, sl:Int, sc:Int):Null<Token> {
		var isFloat = false;
		if (c() == "0".code && (c(1) == "x".code || c(1) == "X".code)) {
			advance();
			advance();
			while (isHexDigit(c()))
				advance();
		} else {
			while (isDigit(c()))
				advance();
			// `.` only starts a fraction when followed by a digit, so `a.length` and `1.foo()` still work.
			if (c() == ".".code && isDigit(c(1))) {
				isFloat = true;
				advance();
				while (isDigit(c()))
					advance();
			}
			if ((c() == "e".code || c() == "E".code)
				&& (isDigit(c(1)) || ((c(1) == "+".code || c(1) == "-".code) && isDigit(c(2))))) {
				isFloat = true;
				advance();
				advance();
				while (isDigit(c()))
					advance();
			}
		}
		final raw = src.substring(start, i);
		var suffix = "";
		switch c() {
			case "f".code, "F".code, "d".code, "D".code:
				isFloat = true;
				suffix = String.fromCharCode(c());
				advance();
			case "l".code, "L".code:
				suffix = String.fromCharCode(c());
				advance();
			case _:
		}
		if (isIdentChar(c())) {
			while (isIdentChar(c()))
				advance();
			error('Invalid numeric literal \'${src.substring(start, i)}\'', start, sl, sc);
			return null;
		}
		return {def: isFloat ? TFloat(raw, suffix) : TInt(raw, suffix), pos: posFrom(start, sl, sc)};
	}

	function readString(start:Int, sl:Int, sc:Int):Null<Token> {
		final quote = c();
		advance();
		final buf = new StringBuf();
		while (true) {
			final ch = c();
			if (ch == -1 || ch == "\n".code) {
				// Keep what we have, so the parser still sees a string up to the end of the line.
				error("Unterminated string literal", start, sl, sc);
				break;
			}
			advance();
			if (ch == quote)
				break;
			if (ch == "\\".code) {
				final esc = c();
				advance();
				switch esc {
					case "n".code: buf.addChar("\n".code);
					case "t".code: buf.addChar("\t".code);
					case "r".code: buf.addChar("\r".code);
					case "0".code: buf.addChar(0);
					case "\\".code | "\"".code | "'".code: buf.addChar(esc);
					case -1:
						error("Unterminated string literal", start, sl, sc);
						return null;
					case _:
						error('Unknown escape sequence \'\\${String.fromCharCode(esc)}\'', i - 2, line, i - 2 - lineStart + 1);
						buf.addChar(esc);
				}
			} else {
				buf.addChar(ch);
			}
		}
		return {def: TString(buf.toString()), pos: posFrom(start, sl, sc)};
	}
}
