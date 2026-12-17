package fizzle.lua;

/**
 * Version 3 source maps (https://tc39.es/ecma426/) for generated Lua.
 *
 * LuaGen writes every statement on the Lua line with the number of its fizzle line, so a map
 * only has to say which file the lines come from and which lines are the file's own code. Each
 * of those lines gets one segment, at its first non-blank column, pointing at the start of the
 * same line in the source. Blank lines (the source's comments and blank lines) and the
 * generated lines after `mappedLines` get none.
 */
class LuaSourceMap {
	static final BASE64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

	/**
	 * @param lua the generated code
	 * @param mappedLines how many of its lines hold the source's code (LuaGen.mappedLines)
	 * @param source the .fz file, as the map names it
	 * @param file the generated file's name, for the map's `file` field
	 */
	public static function lineAligned(lua:String, mappedLines:Int, source:String, ?file:String):String {
		final lines = lua.split("\n");
		final mappings = new StringBuf();
		var previousSourceLine = 0;
		for (i in 0...lines.length) {
			if (i > 0)
				mappings.add(";");
			final text = StringTools.rtrim(lines[i]);
			if (i >= mappedLines || text == "")
				continue;
			var column = 0;
			while (column < text.length && StringTools.isSpace(text, column))
				column++;
			// generated column (absolute on each line), source 0, source line (delta), source column 0
			mappings.add(vlq(column));
			mappings.add(vlq(0));
			mappings.add(vlq(i - previousSourceLine));
			mappings.add(vlq(0));
			previousSourceLine = i;
		}
		final fields = ['"version":3'];
		if (file != null)
			fields.push('"file":${haxe.Json.stringify(file)}');
		fields.push('"sources":[${haxe.Json.stringify(source)}]');
		fields.push('"names":[]');
		fields.push('"mappings":${haxe.Json.stringify(mappings.toString())}');
		return "{" + fields.join(",") + "}";
	}

	/** A Base64 VLQ, as source maps encode numbers. */
	public static function vlq(value:Int):String {
		var v = value < 0 ? ((-value) << 1) | 1 : value << 1;
		final b = new StringBuf();
		do {
			var digit = v & 31;
			v >>>= 5;
			if (v > 0)
				digit |= 32;
			b.add(BASE64.charAt(digit));
		} while (v > 0);
		return b.toString();
	}
}
