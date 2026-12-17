import fizzle.lua.LuaSourceMap;
import fizzle.lua.LuaTranspiler;

/**
 * Checks the source maps LuaTranspiler writes: every mapped Lua line points at the same line
 * of the .fz file, the generated lines after the file's code are not mapped, and the VLQs
 * decode back.
 *
 *   haxe sourcemap-test.hxml
 */
class SourceMapTest {
	static final BASE64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
	static var failures = 0;

	static function main() {
		for (n in [0, 1, -1, 15, 16, -16, 1000, -1000])
			check(decode(LuaSourceMap.vlq(n), [0])[0] == n, 'vlq $n round-trips');
		check(LuaSourceMap.vlq(0) == "A" && LuaSourceMap.vlq(1) == "C" && LuaSourceMap.vlq(-1) == "D" && LuaSourceMap.vlq(16) == "gB", "vlq matches the spec");

		final source = [
			"// A comment",
			"class Counter {",
			"\tvar count : Int;",
			"",
			"\tfunc add(n : Int) : Int {",
			"\t\tcount += n;",
			"\t\treturn count;",
			"\t}",
			"}",
			"",
			"var c := new Counter();",
			"var twice := (x : Int) => {",
			"\treturn x * 2;",
			"};",
			"print(c.add(twice(3)));",
			"// trailing comment",
			"// another",
		].join("\n");
		final t = new LuaTranspiler(".");
		t.addSource(source, "Counter", "/project/src/Counter.fz");
		final out = t.transpile();
		check(t.errors.length == 0, "compiles: " + t.errors.join("; "));
		final o = out[0];
		final map:Dynamic = haxe.Json.parse(o.map);
		check(map.version == 3, "version 3");
		check(map.sources.length == 1 && map.sources[0] == "/project/src/Counter.fz", "names the source: " + map.sources);
		check(map.file == "Counter.lua", "names the generated file: " + map.file);

		final luaLines = o.lua.split("\n");
		final mapped = new Map<Int, Int>(); // generated line -> source line, 1-based
		var state = [0, 0, 0, 0];
		final groups:Array<String> = (map.mappings : String).split(";");
		check(groups.length == luaLines.length, 'one group per Lua line (${groups.length} for ${luaLines.length})');
		for (i in 0...groups.length) {
			if (groups[i] == "")
				continue;
			state[0] = 0;
			final fields = decode(groups[i], state);
			state = fields;
			mapped.set(i + 1, fields[2] + 1);
			check(fields[0] < luaLines[i].length && StringTools.trim(luaLines[i].charAt(fields[0])) != "", 'line ${i + 1}: column ${fields[0]} is the code\'s start');
		}
		for (line => from in mapped)
			check(line == from, 'Lua line $line maps to fizzle line $line, not $from');
		for (line in [6, 7, 11, 12, 13, 15])
			check(mapped.exists(line), 'fizzle line $line has code and a mapping: ${luaLines[line - 1]}');
		for (line in [4, 10, 16, 17])
			check(!mapped.exists(line), 'blank or comment line $line is not mapped');
		final dispatcher = [for (i in 0...luaLines.length) if (luaLines[i].indexOf("__def[__i]()") >= 0) i + 1];
		check(dispatcher.length == 1 && !mapped.exists(dispatcher[0]), "the item dispatcher is not mapped: " + dispatcher);

		Sys.println(failures == 0 ? "source maps: ok" : 'source maps: $failures failure(s)');
		Sys.exit(failures == 0 ? 0 : 1);
	}

	/** Decodes the VLQs of one segment group, adding them to `state` (field 0 is absolute per line). */
	static function decode(text:String, state:Array<Int>):Array<Int> {
		final result = state.copy();
		var field = 0, value = 0, shift = 0;
		for (i in 0...text.length) {
			final c = text.charAt(i);
			if (c == ",") {
				field = 0;
				continue;
			}
			final digit = BASE64.indexOf(c);
			value |= (digit & 31) << shift;
			shift += 5;
			if (digit & 32 == 0) {
				final n = (value & 1) != 0 ? -(value >> 1) : value >> 1;
				result[field] = (field < result.length ? result[field] : 0) + n;
				field++;
				value = 0;
				shift = 0;
			}
		}
		return result;
	}

	static function check(ok:Bool, what:String) {
		if (!ok) {
			failures++;
			Sys.println("FAIL " + what);
		}
	}
}
