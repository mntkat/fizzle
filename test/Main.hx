import moontalk.Parser;
import moontalk.Printer;

/**
 * Parses each file given on the command line, reports errors, prints the AST back as
 * source, and checks that printing is stable (parse -> print -> parse -> print).
 *
 *   haxe test.hxml examples/Example.mt examples/Example2.mt
 */
class Main {
	static function main() {
		final files = Sys.args();
		if (files.length == 0) {
			Sys.println("usage: haxe test.hxml <file.mt> ...");
			Sys.exit(1);
		}
		var failed = false;
		for (file in files) {
			Sys.println('==== $file');
			final result = Parser.parseString(sys.io.File.getContent(file), file);
			for (e in result.errors)
				Sys.println('error: $e');
			final printed = Printer.print(result.program);
			Sys.println(printed);

			final again = Parser.parseString(printed, file + " (reprinted)");
			final printedAgain = Printer.print(again.program);
			if (again.errors.length > 0 || printedAgain != printed) {
				failed = true;
				Sys.println("ROUND-TRIP FAILED");
				for (e in again.errors)
					Sys.println('  error: $e');
			} else {
				Sys.println('ok: ${result.errors.length} error(s), round-trip stable');
			}
		}
		Sys.exit(failed ? 1 : 0);
	}
}
