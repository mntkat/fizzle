package fizzle;

import fizzle.Ast;

/**
 * Prints an AST back to fizzle source. Parentheses are added only where precedence
 * needs them, so the output shows how the parser grouped each expression.
 */
class Printer {
	final buf = new StringBuf();
	var indent = 0;

	public static function print(p:Program):String {
		final pr = new Printer();
		for (s in p.body)
			pr.stmt(s);
		return pr.buf.toString();
	}

	public static function printExpr(e:Expr):String {
		return new Printer().expr(e, 0);
	}

	function new() {}

	function line(s:String) {
		for (_ in 0...indent)
			buf.add("\t");
		buf.add(s);
		buf.add("\n");
	}

	function stmt(s:Stmt) {
		switch s.stmt {
			case SUsing(path):
				line('using ${path.join(".")};');
			case SNamespace(path, body, fileScoped):
				if (fileScoped) {
					line('namespace ${path.join(".")};');
					for (x in body)
						stmt(x);
				} else {
					line('namespace ${path.join(".")} {');
					blockBody(body);
					line("}");
				}
			case SDirective(name, arg):
				line('#$name' + (arg != null ? ' ${quote(arg)}' : ""));
			case SVar(v):
				line(varDecl(v));
			case SFunc(f):
				line(mods(f.modifiers) + 'func ${f.name}${typeParams(f.typeParams)}(${params(f.params)})' + (f.ret != null ? ' : ${type(f.ret)}' : "") + " {");
				blockBody(f.body);
				line("}");
			case SClass(c):
				classDecl(c);
			case SExpr(e):
				final s = expr(e, 0);
				line((s.charAt(0) == "{" ? '($s)' : s) + ";");
			case SBlock(body):
				line("{");
				blockBody(body);
				line("}");
			case SIf(cond, then, otherwise):
				ifChain("", cond, then, otherwise);
			case SFor(init, cond, update, body):
				final i = init == null ? ";" : switch init.stmt {
					case SVar(v): varDecl(v);
					case SExpr(e): expr(e, 0) + ";";
					case _: ";";
				}
				final c = cond == null ? "" : " " + expr(cond, 0);
				final u = update == null ? "" : " " + expr(update, 0);
				nested('for ($i$c;$u)', body);
			case SForeach(v, iterable, body):
				nested('foreach (var ${v.name}' + (v.type != null ? ' : ${type(v.type)}' : "") + ' in ${expr(iterable, 0)})', body);
			case SWhile(cond, body):
				nested('while (${expr(cond, 0)})', body);
			case SReturn(e):
				line(e == null ? "return;" : 'return ${expr(e, 0)};');
			case SBreak:
				line("break;");
			case SContinue:
				line("continue;");
			case SThrow(e):
				line('throw ${expr(e, 0)};');
			case STry(body, catches, fin):
				line("try {");
				blockBody(body);
				for (c in catches) {
					line("} catch (" + c.name + (c.type != null ? ' : ${type(c.type)}' : "") + ") {");
					blockBody(c.body);
				}
				if (fin != null) {
					line("} finally {");
					blockBody(fin);
				}
				line("}");
		}
	}

	/** Header plus body of if/else/for/while: `header {` for blocks, otherwise the statement indented below. */
	function nested(header:String, s:Stmt) {
		switch s.stmt {
			case SBlock(body):
				line(header + " {");
				blockBody(body);
				line("}");
			case _:
				line(header);
				indent++;
				stmt(s);
				indent--;
		}
	}

	function ifChain(prefix:String, cond:Expr, then:Stmt, otherwise:Null<Stmt>) {
		nested(prefix + 'if (${expr(cond, 0)})', then);
		if (otherwise != null) {
			switch otherwise.stmt {
				case SIf(c, t, o): ifChain("else ", c, t, o);
				case _: nested("else", otherwise);
			}
		}
	}

	function blockBody(body:Array<Stmt>) {
		indent++;
		for (s in body)
			stmt(s);
		indent--;
	}

	function annotations(meta:Null<Array<Annotation>>) {
		if (meta != null)
			for (a in meta)
				line('@${a.name}' + (a.args.length > 0 ? '(${a.args.map(x -> expr(x, 0)).join(", ")})' : ""));
	}

	function classDecl(c:ClassDecl) {
		annotations(c.meta);
		final foreign = c.foreign == true;
		line(mods(c.modifiers) + (foreign ? "foreign " : "") + 'class ${c.name}' + (c.superClass != null ? ' extends ${type(c.superClass)}' : "") + " {");
		indent++;
		// a member's header, then its body; members of a foreign class have none
		function member(header:String, body:Array<Stmt>) {
			if (foreign) {
				line(header + ";");
				return;
			}
			line(header + " {");
			blockBody(body);
			line("}");
		}
		for (m in c.members) {
			switch m.kind {
				case FVar(v):
					line(varDecl(v));
				case FFunc(f) if (f.property != null):
					member(mods(f.modifiers) + f.name.substr(0, 3) + ' ${f.property}(${params(f.params)})' + (f.ret != null ? ' : ${type(f.ret)}' : ""), f.body);
				case FFunc(f) if (f.op != null):
					member(mods(f.modifiers) + '${f.name}(${params(f.params)})' + (f.ret != null ? ' : ${type(f.ret)}' : ""), f.body);
				case FFunc(f) if (foreign):
					annotations(f.meta);
					member(mods(f.modifiers) + 'func ${f.name}${typeParams(f.typeParams)}(${params(f.params)})' + (f.ret != null ? ' : ${type(f.ret)}' : ""), f.body);
				case FFunc(f):
					annotations(f.meta);
					stmt({stmt: SFunc(f), pos: m.pos});
				case FConstructor(ms, ps, body):
					member(mods(ms) + 'constructor(${params(ps)})', body);
				case FClass(inner):
					classDecl(inner);
			}
		}
		indent--;
		line("}");
	}

	function varDecl(v:VarDecl):String {
		var s = mods(v.modifiers) + (v.isConst == true ? 'const ' : 'var ') + v.name;
		if (v.type != null)
			s += ' : ${type(v.type)}';
		if (v.init != null)
			s += (v.type != null ? " = " : " := ") + expr(v.init, 0);
		return s + ";";
	}

	function mods(ms:Array<Modifier>):String {
		return [
			for (m in ms)
				switch m {
					case MPublic: "public ";
					case MPrivate: "private ";
					case MProtected: "protected ";
					case MStatic: "static ";
				}
		].join("");
	}

	static function typeParams(tps:Null<Array<TypeParamDecl>>):String {
		if (tps == null || tps.length == 0)
			return "";
		return "<" + [for (tp in tps) tp.name + (tp.constraint != null ? ' : ${type(tp.constraint)}' : "")].join(", ") + ">";
	}

	function params(ps:Array<Param>):String {
		return [
			for (p in ps)
				(p.optional == true ? "?" : "") + p.name + (p.type != null ? ' : ${type(p.type)}' : "") + (p.defaultValue != null ? ' = ${expr(p.defaultValue, 0)}' : "")
		].join(", ");
	}

	public static function type(t:TypeHint):String {
		return switch t {
			case TPath(path, ps): path.join(".") + (ps.length > 0 ? "<" + ps.map(type).join(", ") + ">" : "");
			case TArray(of): (of.match(TFunc(_, _)) ? '(${type(of)})' : type(of)) + "[]";
			case TFunc(args, ret): "(" + args.map(type).join(", ") + ") -> " + type(ret);
		}
	}

	static function quote(s:String):String {
		final b = new StringBuf();
		b.add("\"");
		for (i in 0...s.length) {
			switch s.charCodeAt(i) {
				case "\n".code: b.add("\\n");
				case "\t".code: b.add("\\t");
				case "\r".code: b.add("\\r");
				case 0: b.add("\\0");
				case "\\".code: b.add("\\\\");
				case "\"".code: b.add("\\\"");
				case c: b.addChar(c);
			}
		}
		b.add("\"");
		return b.toString();
	}

	// Precedence levels: 0 assignment, 1 ternary, 2-7 binary (see Parser.binaryPrecedence + 1),
	// 8 prefix unary, 9 postfix/call/field, 10 primary.

	/** The expression a lambda's `=>` body returns. */
	function lambdaExpr(f:LambdaDecl):String {
		return switch f.body[0].stmt {
			case SReturn(e) if (e != null):
				final s = expr(e, 0);
				s.charAt(0) == "{" ? '($s)' : s;
			case _: "null";
		}
	}

	/** A block inside an expression: its lines are indented one level more than the current line. */
	function block(body:Array<Stmt>):String {
		final pr = new Printer();
		pr.indent = indent + 1;
		for (s in body)
			pr.stmt(s);
		final tabs = [for (_ in 0...indent) "\t"].join("");
		return "{\n" + pr.buf.toString() + tabs + "}";
	}

	function expr(e:Expr, minPrec:Int):String {
		var prec = 10;
		final s = switch e.expr {
			case EConst(c):
				switch c {
					case CInt(raw, suffix) | CFloat(raw, suffix): raw + suffix;
					case CString(v): quote(v);
					case CBool(b): b ? "true" : "false";
					case CNull: "null";
				}
			case EIdent(n): n;
			case EThis: "this";
			case ESuper: "super";
			case EField(o, name):
				prec = 9;
				expr(o, 9) + "." + name;
			case EIndex(o, i):
				prec = 9;
				expr(o, 9) + "[" + expr(i, 0) + "]";
			case ECall(f, args):
				prec = 9;
				expr(f, 9) + "(" + args.map(a -> expr(a, 0)).join(", ") + ")";
			case ENew(t, args):
				"new " + type(t) + "(" + args.map(a -> expr(a, 0)).join(", ") + ")";
			case EUnop(op, true, o):
				prec = 9;
				expr(o, 9) + op;
			case EUnop(op, false, o):
				prec = 8;
				final inner = expr(o, 8);
				// avoid `- -x` turning into `--x`
				op + ((op == "-" || op == "+") && (inner.charAt(0) == "-" || inner.charAt(0) == "+") ? " " : "") + inner;
			case EBinop(op, l, r):
				prec = Parser.binaryPrecedence(op) + 1;
				expr(l, prec) + ' $op ' + expr(r, prec + 1);
			case EIs(o, t):
				prec = Parser.binaryPrecedence("is") + 1;
				expr(o, prec) + " is " + type(t);
			case EAssign(op, t, v):
				prec = 0;
				expr(t, 1) + ' $op ' + expr(v, 0);
			case ETernary(c, a, b):
				prec = 1;
				expr(c, 2) + " ? " + expr(a, 0) + " : " + expr(b, 0);
			case EArrayLit(values):
				"[" + values.map(v -> expr(v, 0)).join(", ") + "]";
			case EDictLit(entries):
				entries.length == 0 ? "{}" : "{ " + entries.map(en -> expr(en.key, 0) + " : " + expr(en.value, 0)).join(", ") + " }";
			case ELambda(f):
				prec = 0;
				final body = f.exprBody ? lambdaExpr(f) : block(f.body);
				if (f.arrow)
					"(" + params(f.params) + ") => " + body;
				else
					"func(" + params(f.params) + ")" + (f.ret != null ? ' : ${type(f.ret)}' : "") + " " + body;
		}
		return prec < minPrec ? '($s)' : s;
	}
}
