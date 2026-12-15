package moontalk.sema;

import moontalk.Token;

/** Collected diagnostics. Errors stop code generation; warnings don't. */
class Report {
	public final errors:Array<ParseError> = [];
	public final warnings:Array<ParseError> = [];

	public function new() {}

	public function error(msg:String, pos:Position)
		errors.push(new ParseError(msg, pos));

	public function warn(msg:String, pos:Position)
		warnings.push(new ParseError(msg, pos));

	/** Sorts both lists by file, then position, and drops exact duplicates. */
	public function sort() {
		for (list in [errors, warnings]) {
			list.sort((a, b) -> a.pos.file == b.pos.file ? a.pos.min - b.pos.min : (a.pos.file < b.pos.file ? -1 : 1));
			var i = list.length;
			while (i-- > 1)
				if (list[i].toString() == list[i - 1].toString())
					list.splice(i, 1);
		}
	}
}
