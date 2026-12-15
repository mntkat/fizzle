package moontalk.sema;

/**
 * Path helpers using plain string operations only (haxe.io.Path relies on regular
 * expressions, which the dependency-free Lua build of the compiler does not have).
 * Paths are returned with '/' separators.
 */
class Paths {
	public static function isAbsolute(p:String):Bool {
		return StringTools.startsWith(p, "/") || StringTools.startsWith(p, "\\") || (p.length > 1 && p.charAt(1) == ":");
	}

	/** Uses '/', removes `.` and resolves `..` where possible. */
	public static function normalize(p:String):String {
		p = StringTools.replace(p, "\\", "/");
		final rooted = StringTools.startsWith(p, "/");
		final out:Array<String> = [];
		for (part in p.split("/")) {
			switch part {
				case "" | ".":
				case "..":
					if (out.length > 0 && out[out.length - 1] != ".." && !(out.length == 1 && isDrive(out[0])))
						out.pop();
					else if (!rooted)
						out.push("..");
				case _:
					out.push(part);
			}
		}
		final joined = out.join("/");
		return rooted ? "/" + joined : (joined == "" ? "." : joined);
	}

	static function isDrive(s:String):Bool
		return s.length == 2 && s.charAt(1) == ":";

	public static function join(dir:String, rel:String):String {
		if (isAbsolute(rel) || dir == "" || dir == ".")
			return normalize(rel);
		return normalize(dir + "/" + rel);
	}

	public static function directory(p:String):String {
		p = StringTools.replace(p, "\\", "/");
		final i = p.lastIndexOf("/");
		return i < 0 ? "" : (i == 0 ? "/" : p.substr(0, i));
	}

	public static function withoutDirectory(p:String):String {
		p = StringTools.replace(p, "\\", "/");
		return p.substr(p.lastIndexOf("/") + 1);
	}

	public static function withoutExtension(p:String):String {
		final dot = p.lastIndexOf(".");
		final slash = Std.int(Math.max(p.lastIndexOf("/"), p.lastIndexOf("\\")));
		return dot > slash + 1 ? p.substr(0, dot) : p;
	}

	/** True for an identifier: [A-Za-z_][A-Za-z0-9_]* */
	public static function isIdentifier(s:String):Bool {
		if (s.length == 0)
			return false;
		for (i in 0...s.length) {
			final c = s.charCodeAt(i);
			final letter = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || c == "_".code;
			if (!letter && !(i > 0 && c >= "0".code && c <= "9".code))
				return false;
		}
		return true;
	}
}
