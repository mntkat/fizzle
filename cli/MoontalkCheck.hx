import haxe.io.Path;
import moontalk.sema.Project;
import moontalk.sema.TypeChecker;
import sys.FileSystem;

/**
 * Type checks moontalk files (and the files they #import) without generating code.
 *
 *   haxe check.hxml <file.mt>... [--root <dir>]
 *
 * Exits with 1 when there are errors.
 */
class MoontalkCheck {
	static function main() {
		final args = Sys.args();
		final files:Array<String> = [];
		var root:Null<String> = null;
		var i = 0;
		while (i < args.length) {
			final a = args[i++];
			switch a {
				case "--root": root = args[i++];
				case "-h" | "--help": usage(0);
				case _ if (StringTools.startsWith(a, "-")):
					Sys.println('Unknown option $a');
					usage(1);
				case _: files.push(a);
			}
		}
		if (files.length == 0)
			usage(1);

		final p = new Project(root != null ? root : Path.directory(FileSystem.fullPath(files[0])));
		for (f in files)
			p.addFile(f);
		new TypeChecker(p).check();

		for (w in p.report.warnings)
			Sys.println('warning: $w');
		for (e in p.report.errors)
			Sys.println('error: $e');
		Sys.println('${p.report.errors.length} error(s), ${p.report.warnings.length} warning(s)');
		Sys.exit(p.report.errors.length > 0 ? 1 : 0);
	}

	static function usage(code:Int) {
		Sys.println("usage: haxe check.hxml <file.mt>... [--root <dir>]");
		Sys.exit(code);
	}
}
