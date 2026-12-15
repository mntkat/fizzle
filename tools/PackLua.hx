import sys.io.File;

/**
 * Packs the compiler (compiled to Lua by Haxe) into the moontalk_api.lua template.
 *
 *   haxe -cp tools --run PackLua <core.lua> <template.lua> <out.lua> [<from> <to>]...
 */
class PackLua {
	static function main() {
		final args = Sys.args();
		final core = File.getContent(args[0]);
		final template = File.getContent(args[1]);
		final marker = "--[[MOONTALK_CORE]]";
		final at = template.indexOf(marker);
		if (at < 0)
			throw 'marker $marker not found in ${args[1]}';
		final out = template.substr(0, at) + core + template.substr(at + marker.length);
		File.saveContent(args[2], out);
		Sys.println('wrote ${args[2]} (${Std.int(out.length / 1024)} KB)');
		// further pairs of arguments: files copied as they are (e.g. the mt command)
		var i = 3;
		while (i + 1 < args.length) {
			File.copy(args[i], args[i + 1]);
			Sys.println('wrote ${args[i + 1]}');
			i += 2;
		}
	}
}
