package fizzle.lua;

import fizzle.sema.Symbols;

using Lambda;

/** How fizzle names map to Lua expressions. */
class LuaNames {
	static final KEYWORDS = [
		"and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in", "local", "nil", "not", "or", "repeat",
		"return", "then", "true", "until", "while"
	];

	public static function isKeyword(name:String):Bool
		return KEYWORDS.contains(name);

	/** `.name`, or `["name"]` when `name` is a Lua keyword. */
	public static function field(name:String):String
		return isKeyword(name) ? '["$name"]' : '.$name';

	/** Lua name for a fizzle local or parameter. */
	public static function local(name:String):String {
		return (isKeyword(name) || name == "self" || StringTools.startsWith(name, "__")) ? name + "_" : name;
	}

	/** Namespaces are global tables: `A.B` -> `A.B`. */
	public static function ns(ns:NsInfo):String {
		if (ns.parent == null)
			return "";
		return member(ns.parent, ns.shortName);
	}

	/** A member of a namespace. Members of the root namespace are globals. */
	public static function member(owner:NsInfo, name:String):String {
		if (owner.parent == null)
			return isKeyword(name) ? '_G["$name"]' : name;
		return ns(owner) + field(name);
	}

	/**
	 * A class. A foreign class already exists in Lua: it is `require("module")` when it has
	 * `@require("module")`, and otherwise the global of its name (whatever its namespace).
	 */
	public static function cls(c:ClassInfo):String {
		if (c.isForeign)
			return c.requirePath != null ? 'require(${quote(c.requirePath)})' : (isKeyword(c.name) ? '_G["${c.name}"]' : c.name);
		return c.isBuiltin ? builtin(c.name) : member(c.ctx.ns, c.name);
	}

	/** Runtime implementation of a builtin. */
	public static function builtin(name:String):String {
		return switch name {
			case "Long": "__fz.Int";
			case "Double" | "Number": "__fz.Float";
			case "require": "require"; // the host's (Lua's or Sunaba's) module loader
			case _: "__fz." + name;
		}
	}

	/** True for `a.b.c`: usable in `function a.b.c(...)`. */
	public static function isNamePath(s:String):Bool {
		return s.split(".").foreach(fizzle.sema.Paths.isIdentifier);
	}

	public static function quote(s:String):String {
		final b = new StringBuf();
		b.add("\"");
		for (i in 0...s.length) {
			final c = s.charCodeAt(i);
			switch c {
				case "\n".code: b.add("\\n");
				case "\t".code: b.add("\\t");
				case "\r".code: b.add("\\r");
				case "\\".code: b.add("\\\\");
				case "\"".code: b.add("\\\"");
				case _ if (c < 32 || c == 127): b.add("\\" + StringTools.lpad(Std.string(c), "0", 3));
				case _: b.addChar(c);
			}
		}
		b.add("\"");
		return b.toString();
	}
}
