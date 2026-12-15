import haxe.io.Path;
import moontalk.sema.Project;
import moontalk.sema.TypeChecker;
import sys.FileSystem;
import sys.io.File;

/**
 * Type checks each test/check/*.mt. A line ending in `// ERR: text` (or `// WARN: text`) must get
 * an error (warning) containing `text`; every other diagnostic is a failure.
 *
 *   haxe check-test.hxml
 */
class CheckTest {
	static function main() {
		final dir = "test/check";
		var failures = 0;
		for (name in FileSystem.readDirectory(dir)) {
			if (Path.extension(name) != "mt")
				continue;
			final path = Path.join([dir, name]);
			final p = new Project(dir);
			p.addFile(path);
			new TypeChecker(p).check();

			final expected = new Map<Int, {kind:String, text:String}>();
			final lines = File.getContent(path).split("\n");
			final marker = ~/\/\/ (ERR|WARN): (.*?)\s*$/;
			for (i in 0...lines.length)
				if (marker.match(lines[i]))
					expected.set(i + 1, {kind: marker.matched(1), text: marker.matched(2)});

			final problems = [];
			final matched = new Map<Int, Bool>();
			function consider(kind:String, list:Array<moontalk.Token.ParseError>) {
				for (d in list) {
					final want = expected.get(d.pos.line);
					if (want != null && want.kind == kind && d.message.indexOf(want.text) >= 0)
						matched.set(d.pos.line, true);
					else
						problems.push('unexpected ${kind == "ERR" ? "error" : "warning"} at line ${d.pos.line}: ${d.message}');
				}
			}
			consider("ERR", p.report.errors);
			consider("WARN", p.report.warnings);
			for (line => want in expected)
				if (!matched.exists(line))
					problems.push('missing ${want.kind} at line $line: ${want.text}');

			if (problems.length == 0) {
				Sys.println('ok   $name (${Lambda.count(expected)} expected diagnostics)');
			} else {
				failures++;
				Sys.println('FAIL $name');
				problems.sort(Reflect.compare);
				for (pr in problems)
					Sys.println('  $pr');
			}
		}
		Sys.exit(failures > 0 ? 1 : 0);
	}
}
