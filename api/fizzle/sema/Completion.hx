package fizzle.sema;

import fizzle.Token;

enum abstract CompletionKind(String) to String {
	var KeywordKind = "keyword";
	var VariableKind = "variable";
	var FunctionKind = "function";
	var FieldKind = "field";
	var MethodKind = "method";
	var ClassKind = "class";
	var NamespaceKind = "namespace";
	/** A builtin type name such as Int or Array. */
	var TypeKind = "type";
}

typedef CompletionItem = {
	var label:String;
	var kind:CompletionKind;
	/** The type, e.g. "Int" or "(String) -> Bool"; may be empty. */
	var detail:String;
	/**
	 * Members of Lua classes only (from `foreignMembers`): what the member gives, so that
	 * completion can go on after it (`this.rootNode.`). A field's type or a method's result:
	 * a Lua class's module name (e.g. "sunaba.core.Node") or String, Int, Float, Bool, Array.
	 */
	var ?type:String;
}

/** Items without duplicates: the first one added for a name wins (the innermost scope). */
class CompletionList {
	public final items:Array<CompletionItem> = [];

	final seen = new Map<String, Bool>();

	public function new() {}

	public function add(label:String, kind:CompletionKind, detail:String) {
		push({label: label, kind: kind, detail: detail});
	}

	public function push(item:CompletionItem) {
		if (item.label == Completion.MARKER || seen.exists(item.label))
			return;
		seen.set(item.label, true);
		items.push(item);
	}
}

/**
 * Editor support: errors in unsaved text, and completion.
 *
 *   final r = Completion.check(text, "src/Main.fz");          // r.errors, r.warnings
 *   final items = Completion.complete(text, "src/Main.fz", caretOffset);
 *
 * Both read the files that `path` imports with `FileIO` (or `read`, when given), and use the
 * text given for `path` itself. `rootDir` is the source root (as for `Project`); by default
 * the file's own directory.
 *
 * Completion puts a marker identifier where the caret is and type checks the file; when the
 * checker reaches the marker it lists what could be written there. The word being typed is
 * not used to filter the list: editors do that as the user types.
 *
 * fizzle knows nothing about the members of Lua classes (`var App := require("sunaba.App")`).
 * A host that does can pass `foreignMembers`, which `complete` asks for them by module name.
 */
class Completion {
	/** Stands for the word at the caret. Not a name anyone would write. */
	public static inline final MARKER = "__fz_complete__";

	/**
	 * Type checks `source` as the contents of `path`. Only that file's code is checked: the
	 * files it imports give their declarations, and only their syntax errors are reported.
	 */
	public static function check(source:String, path:String, ?rootDir:String, ?read:String->Null<String>):Report {
		final project = withSource(source, path, read, () -> {
			final p = new Project(rootDir != null ? rootDir : Paths.directory(path));
			final file = p.addFile(path);
			final checker = new TypeChecker(p);
			checker.checkOnly = file;
			checker.check();
			return p;
		});
		return project.report;
	}

	/**
	 * What could be written at `offset` (a character index into `source`): the members of
	 * the value before a dot, or the names in scope. Empty inside strings and comments.
	 */
	public static function complete(source:String, path:String, offset:Int, ?rootDir:String, ?read:String->Null<String>,
			?foreignMembers:(module:String, statics:Bool) -> Array<CompletionItem>):Array<CompletionItem> {
		if (offset < 0)
			offset = 0;
		if (offset > source.length)
			offset = source.length;
		if (inStringOrComment(source, offset))
			return [];

		// the word around the caret is replaced by the marker
		var start = offset;
		while (start > 0 && isIdentChar(source.charCodeAt(start - 1)))
			start--;
		var end = offset;
		while (end < source.length && isIdentChar(source.charCodeAt(end)))
			end++;
		if (start < offset && isDigit(source.charCodeAt(start)))
			return []; // a number

		final before = previousToken(source, start);
		final typeContext = before == ":" || before == "<" || before == "new" || before == "extends" || before == "is" || before == "catch";
		if (before == "." && start > 0 && isDigitBeforeDot(source, start))
			return [];

		// The statement around the caret is usually unfinished; try endings until the
		// checker reaches the marker.
		for (ending in ["", ";", ");", "));", ")));", "];", "]);", "}"]) {
			final text = source.substring(0, start) + MARKER + ending + source.substring(end);
			var found:Null<Array<CompletionItem>> = null;
			withSource(text, path, read, () -> {
				final p = new Project(rootDir != null ? rootDir : Paths.directory(path));
				final file = p.addFile(path);
				final checker = new TypeChecker(p);
				checker.checkOnly = file;
				checker.onCompletion = items -> if (found == null) found = items;
				checker.foreignMembers = foreignMembers;
				checker.check();
				if (found == null && (typeContext || ending == "}")) {
					// Nothing reached the marker (it is a type, or nothing parses): offer what
					// is visible at the top of the file.
					final file = p.files.length > 0 ? p.files[0] : null;
					if (file != null) {
						final all = checker.globalCompletions({file: file, ns: p.rootNs});
						found = typeContext ? all.filter(i -> i.kind == CompletionKind.ClassKind || i.kind == CompletionKind.NamespaceKind
							|| i.kind == CompletionKind.TypeKind || (i.kind == CompletionKind.VariableKind && before != ":"))
							.concat(before == ":" || before == "<" ? [{label: "Any", kind: CompletionKind.TypeKind, detail: ""}] : []) : all;
					}
				}
				return p;
			});
			if (found != null)
				return found;
		}
		return [];
	}

	static function withSource(source:String, path:String, read:Null<String->Null<String>>, fn:() -> Project):Project {
		final target = Paths.normalize(path);
		final previous = FileIO.reader;
		final fallback = read != null ? read : previous;
		FileIO.reader = p -> Paths.normalize(p) == target ? source : (fallback != null ? fallback(p) : readDefault(p));
		try {
			final result = fn();
			FileIO.reader = previous;
			return result;
		} catch (e:Dynamic) {
			FileIO.reader = previous;
			throw e;
		}
	}

	static function readDefault(path:String):Null<String> {
		final saved = FileIO.reader;
		FileIO.reader = null;
		final s = FileIO.read(path);
		FileIO.reader = saved;
		return s;
	}

	/** The token just before `pos`, if it is punctuation or a keyword that matters here. */
	static function previousToken(src:String, pos:Int):String {
		var i = pos;
		while (i > 0 && isSpace(src.charCodeAt(i - 1)))
			i--;
		if (i == 0)
			return "";
		final c = src.charCodeAt(i - 1);
		if (!isIdentChar(c))
			return String.fromCharCode(c);
		var j = i;
		while (j > 0 && isIdentChar(src.charCodeAt(j - 1)))
			j--;
		return src.substring(j, i);
	}

	/** `1.` and `1.5` are numbers, not member access. */
	static function isDigitBeforeDot(src:String, start:Int):Bool {
		var i = start;
		while (i > 0 && isSpace(src.charCodeAt(i - 1)))
			i--;
		// i - 1 is the dot
		var j = i - 1;
		var k = j;
		while (k > 0 && isIdentChar(src.charCodeAt(k - 1)))
			k--;
		return k < j && isDigit(src.charCodeAt(k));
	}

	/** Is `offset` inside a string literal or a comment? Follows the lexer's rules. */
	public static function inStringOrComment(src:String, offset:Int):Bool {
		var i = 0;
		while (i < offset) {
			final c = src.charCodeAt(i);
			if (c == "/".code && src.charCodeAt(i + 1) == "/".code) {
				while (i < src.length && src.charCodeAt(i) != "\n".code) {
					if (i >= offset)
						return true;
					i++;
				}
				if (i >= offset)
					return true;
			} else if (c == "/".code && src.charCodeAt(i + 1) == "*".code) {
				i += 2;
				while (i < src.length && !(src.charCodeAt(i) == "*".code && src.charCodeAt(i + 1) == "/".code)) {
					if (i >= offset)
						return true;
					i++;
				}
				if (i >= offset)
					return true;
				i += 2;
				continue;
			} else if (c == "\"".code || c == "'".code) {
				i++;
				while (i < src.length && src.charCodeAt(i) != c && src.charCodeAt(i) != "\n".code) {
					if (i >= offset)
						return true;
					if (src.charCodeAt(i) == "\\".code)
						i++;
					i++;
				}
				if (i >= offset)
					return true; // unterminated, or the caret is right before the closing quote
			}
			i++;
		}
		return false;
	}

	static inline function isIdentChar(c:Null<Int>):Bool
		return c != null && ((c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code);

	static inline function isDigit(c:Null<Int>):Bool
		return c != null && c >= "0".code && c <= "9".code;

	static inline function isSpace(c:Null<Int>):Bool
		return c == " ".code || c == "\t".code || c == "\n".code || c == "\r".code;
}
