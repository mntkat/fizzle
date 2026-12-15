import fizzle.sema.Completion;

/**
 * Completion and unsaved-text checking (fizzle.sema.Completion). In each source, `|` marks
 * the caret.
 *
 *   haxe completion-test.hxml
 */
class CompletionTest {
	static var failures = 0;

	static final LIB = "namespace Geo {
	public class Point {
		public var x : Int = 0;
		public static func origin() : Point { return new Point(); }
	}
	public func dist(a : Point, b : Point) : Float { return 0.0; }
}
";

	static final MAIN = "#import \"./Lib.fz\"
class Animal {
	public var name : String = \"\";
	public var health : Int = 10;
	public static var count : Int = 0;
	func speak() : String { return name; }
	static func create() : Animal { return new Animal(); }
}
class Dog extends Animal {
	var tricks : Array<String> = [];
	func fetch(times : Int) {
		var thrown := 0;
		BODY
	}
}
func helper(s : String) : String { return s; }
";

	static function files(body:String):String->Null<String> {
		final main = StringTools.replace(MAIN, "BODY", body);
		return p -> StringTools.endsWith(p, "Lib.fz") ? LIB : (StringTools.endsWith(p, "Main.fz") ? main : null);
	}

	/** Completes at the `|` in `body` (placed inside Dog.fetch). */
	static function at(body:String):Array<String> {
		final main = StringTools.replace(MAIN, "BODY", body);
		final caret = main.indexOf("|");
		final text = main.substr(0, caret) + main.substr(caret + 1);
		final items = Completion.complete(text, "/virtual/Main.fz", caret, "/virtual", files(body));
		return [for (i in items) i.label];
	}

	static function expect(name:String, labels:Array<String>, has:Array<String>, ?hasNot:Array<String>) {
		final missing = has.filter(h -> !labels.contains(h));
		final extra = hasNot == null ? [] : hasNot.filter(h -> labels.contains(h));
		if (missing.length == 0 && extra.length == 0) {
			Sys.println('ok   $name');
		} else {
			failures++;
			Sys.println('FAIL $name');
			if (missing.length > 0)
				Sys.println('     missing: ' + missing.join(", "));
			if (extra.length > 0)
				Sys.println('     unexpected: ' + extra.join(", "));
			Sys.println('     got: ' + labels.join(", "));
		}
	}

	static function main() {
		expect("instance members", at("this.|"), ["name", "health", "speak", "tricks", "fetch", "toString"], ["count", "create"]);
		expect("members of a local", at("var d := new Dog(); d.|"), ["fetch", "health"], ["count", "thrown"]);
		expect("static members", at("Animal.|"), ["count", "create"], ["name", "speak"]);
		expect("namespace members", at("Geo.|"), ["Point", "dist"], ["x"]);
		expect("class in a namespace", at("Geo.Point.|"), ["origin"], ["x"]);
		expect("String members", at("name.|"), ["toUpper", "length", "split"], ["append"]);
		expect("Array members", at("tricks.|"), ["append", "length", "join"], ["toUpper"]);
		expect("scope", at("|"), ["thrown", "times", "name", "tricks", "this", "super", "Animal", "Dog", "Geo", "helper", "print", "var", "return"]);
		expect("partial word", at("var n := hea|"), ["health", "helper"]);
		expect("inside a call", at("print(this.na|)"), ["name"], ["thrown"]);
		expect("unfinished line with code after it", at("this.|\n\t\tprint(1);"), ["name", "fetch"]);
		expect("super", at("super.|"), ["speak", "name"], ["fetch", "tricks"]);
		expect("type annotation", at("var a : |"), ["Animal", "Dog", "Int", "String", "Geo", "Any"], ["thrown", "helper", "var"]);
		expect("after new", at("var a := new |"), ["Animal", "Dog"], ["thrown", "var"]);
		expect("in a string", at("print(\"this.|\");"), [], ["name", "thrown"]);
		expect("in a comment", at("// this.|"), [], ["name", "thrown"]);
		expect("after a number", at("var f := 1.|"), [], ["name"]);
		expect("method result", at("this.speak().|"), ["toUpper"], ["name"]);

		// static context: no instance members, no this
		final statics = Completion.complete("class A {\n\tvar inst : Int = 1;\n\tstatic var st : Int = 2;\n\tstatic func f() {\n\t\t\n\t}\n}\n", "/v/A.fz", 54, "/v",
			p -> null);
		expect("static method scope", [for (i in statics) i.label], ["st", "f", "A"], ["inst", "this"]);

		// classes extending Lua classes: their own members are known
		final lua = "var App := require(\"sunaba.App\");\nclass Main extends App {\n\tvar score : Int = 0;\n\tfunc init() {\n\t\tthis.\n\t}\n}\n";
		final luaItems = Completion.complete(lua, "/v/Main.fz", lua.indexOf("this.") + 5, "/v", p -> null);
		expect("class extending a Lua class", [for (i in luaItems) i.label], ["score", "init"]);

		// members of Lua classes come from the host
		final host:(String, Bool) -> Array<CompletionItem> = (module:String, statics:Bool) -> module != "sunaba.App" ? [] : (statics ? [
			{label: "create", kind: CompletionKind.MethodKind, detail: ""}
		] : [
			{label: "addChild", kind: CompletionKind.MethodKind, detail: ""},
			{label: "rootNode", kind: CompletionKind.FieldKind, detail: ""}
		]);
		final luaApp = "var App := require(\"sunaba.App\");\nclass Main extends App {\n\tvar score : Int = 0;\n\tfunc init() {\n\t\tWHERE\n\t}\n}\n";
		function hosted(where:String):Array<String> {
			final src = StringTools.replace(luaApp, "WHERE", where);
			final caret = src.indexOf("|");
			final text = src.substr(0, caret) + src.substr(caret + 1);
			return [for (i in Completion.complete(text, "/v/Main.fz", caret, "/v", p -> null, host)) i.label];
		}
		expect("this. with a Lua superclass", hosted("this.|"), ["score", "init", "addChild", "rootNode"], ["create"]);
		expect("super. with a Lua superclass", hosted("super.|"), ["addChild", "rootNode"], ["score"]);
		expect("statics of a Lua class", hosted("App.|"), ["create"], ["addChild"]);
		expect("Lua class scope", hosted("|"), ["score", "addChild", "App"]);
		final unhosted = Completion.complete(StringTools.replace(luaApp, "WHERE", "this."), "/v/Main.fz", luaApp.indexOf("WHERE") + 5, "/v", p -> null);
		expect("Lua superclass without a host", [for (i in unhosted) i.label], ["score", "init"], ["addChild", "App", "var"]);

		// foreign classes: their declared members
		final fc = "foreign class Base {\n\tfunc name() : String;\n\tstatic func make() : Base;\n}\n@require(\"m.W\")\nforeign class W extends Base {\n\tget size() : Int;\n\tstatic var count : Int;\n}\nclass Mine extends W {\n\tvar own : Int = 0;\n\tfunc f() {\n\t\tWHERE\n\t}\n}\n";
		function foreignAt(where:String):Array<String> {
			final src = StringTools.replace(fc, "WHERE", where);
			final caret = src.indexOf("|");
			final text = src.substr(0, caret) + src.substr(caret + 1);
			return [for (i in Completion.complete(text, "/v/F.fz", caret, "/v", p -> null)) i.label];
		}
		expect("this. with a foreign superclass", foreignAt("this.|"), ["own", "f", "name", "size"], ["make", "count", "get_size"]);
		expect("statics of a foreign class", foreignAt("W.|"), ["make", "count"], ["name", "size"]);
		expect("members of a foreign instance", foreignAt("var w : W = null; w.|"), ["name", "size"], ["make"]);
		expect("foreign method result", foreignAt("this.name().|"), ["toUpper"], ["own"]);

		// following the types the host gives Lua class members
		final typed:(String, Bool) -> Array<CompletionItem> = (module:String, statics:Bool) -> switch [module, statics] {
			case ["sunaba.App", false]: [
				{label: "rootNode", kind: CompletionKind.FieldKind, detail: "", type: "sunaba.core.Node"},
				{label: "init", kind: CompletionKind.MethodKind, detail: "", type: "Void"}
			];
			case ["sunaba.App", true]: [{label: "global", kind: CompletionKind.FieldKind, detail: "", type: "sunaba.App"}];
			case ["sunaba.core.Node", false]: [
				{label: "name", kind: CompletionKind.FieldKind, detail: "", type: "String"},
				{label: "getParent", kind: CompletionKind.MethodKind, detail: "", type: "sunaba.core.Node"},
				{label: "addChild", kind: CompletionKind.MethodKind, detail: "", type: "Void"}
			];
			case _: [];
		};
		final typedApp = "var App := require(\"sunaba.App\");\nvar Node := require(\"sunaba.core.Node\");\nclass Main extends App {\n\tvar score : Int = 0;\n\tfunc init() {\n\t\tWHERE\n\t}\n\tfunc take(n : Node) {\n\t\tTAKE\n\t}\n}\n";
		function chain(where:String, ?take:String):Array<String> {
			final src = StringTools.replace(StringTools.replace(typedApp, "WHERE", where), "TAKE", take != null ? take : "");
			final caret = src.indexOf("|");
			final text = src.substr(0, caret) + src.substr(caret + 1);
			return [for (i in Completion.complete(text, "/v/Main.fz", caret, "/v", p -> null, typed)) i.label];
		}
		expect("member of a Lua member", chain("this.rootNode.|"), ["name", "getParent", "addChild"], ["score", "rootNode"]);
		expect("member of a Lua member without this", chain("rootNode.|"), ["name", "getParent"], ["score"]);
		expect("String member of a Lua member", chain("this.rootNode.name.|"), ["toUpper", "length"], ["getParent"]);
		expect("method result", chain("this.rootNode.getParent().|"), ["name", "addChild"]);
		expect("long chain", chain("this.rootNode.getParent().getParent().|"), ["name"]);
		expect("static field of a Lua class", chain("App.global.|"), ["rootNode", "init"], ["global"]);
		expect("local holding a Lua member", chain("var n := this.rootNode;\n\t\tn.|"), ["name", "addChild"], ["score"]);
		expect("parameter of a Lua class", chain("", "n.|"), ["name", "getParent"], ["score"]);
		expect("new of a Lua class", chain("var n := new Node();\n\t\tn.|"), ["name", "addChild"]);
		expect("instance of the fizzle class", chain("var m := new Main();\n\t\tm.rootNode.|"), ["name"]);
		expect("unknown member stays quiet", chain("this.nothing.|"), [], ["name", "score"]);

		// properties
		final props = "class Box {\n\tvar w : Int = 1;\n\tget label() : String {\n\t\treturn \"box\";\n\t}\n\tset label(v : String) {\n\t}\n\tstatic get count() : Int {\n\t\treturn 0;\n\t}\n}\nvar b := new Box();\nWHERE\n";
		function propsAt(where:String):Array<CompletionItem> {
			final src = StringTools.replace(props, "WHERE", where);
			final caret = src.indexOf("|");
			return Completion.complete(src.substr(0, caret) + src.substr(caret + 1), "/v/Main.fz", caret, "/v", p -> null);
		}
		expect("property listed, accessors hidden", [for (i in propsAt("b.|")) i.label], ["label", "w"], ["get_label", "set_label", "count"]);
		final label = propsAt("b.|").filter(i -> i.label == "label")[0];
		expect("property is a field with its type", [label.kind + " " + label.detail], ["field String"]);
		expect("member of a property", [for (i in propsAt("b.label.|")) i.label], ["toUpper", "length"]);
		expect("static property", [for (i in propsAt("Box.|")) i.label], ["count"], ["get_count", "label"]);

		// details
		final speak = Completion.complete("class A { func speak(n : Int) : String { return \"\"; } }\nvar a := new A();\na.", "/v/A.fz", 76, "/v", p -> null)
			.filter(i -> i.label == "speak");
		if (speak.length == 1 && speak[0].detail == "(Int) -> String" && speak[0].kind == CompletionKind.MethodKind)
			Sys.println("ok   detail and kind");
		else {
			failures++;
			Sys.println("FAIL detail and kind: " + speak);
		}

		// errors in unsaved text, with imports read through `read`
		final report = Completion.check("#import \"./Lib.fz\"\nvar p := new Geo.Point();\nvar s : String = p.x;\n", "/v/Main.fz", "/v",
			p -> StringTools.endsWith(p, "Lib.fz") ? LIB : null);
		if (report.errors.length == 1 && report.errors[0].message.indexOf("Expected String but found Int") >= 0 && report.errors[0].pos.line == 3)
			Sys.println("ok   check unsaved text");
		else {
			failures++;
			Sys.println("FAIL check unsaved text: " + [for (e in report.errors) e.toString()]);
		}

		// #import by URL
		final util = "namespace Util {\n\tfunc twice(n : Int) : Int {\n\t\treturn n * 2;\n\t}\n}\n";
		final mainSrc = "#import \"app://lib/Util.fz\"\n#import \"./lib/Util.fz\"\nvar x : Int = Util.twice(2);\nvar y : String = Util.twice(3);\n";
		function urlCheck(name:String, path:String, files:Map<String, String>, roots:Map<String, String>, wantErrors:Array<String>) {
			fizzle.sema.FileIO.urlRoots = roots;
			final r = Completion.check(mainSrc, path, null, p -> files.get(p));
			fizzle.sema.FileIO.urlRoots = new Map();
			final got = [for (e in r.errors) e.message].concat([for (w in r.warnings) "warning: " + w.message]);
			final ok = got.length == wantErrors.length && [for (i in 0...got.length) got[i].indexOf(wantErrors[i]) >= 0].indexOf(false) < 0;
			if (ok)
				Sys.println('ok   $name');
			else {
				failures++;
				Sys.println('FAIL $name: $got');
			}
		}
		// on disk, with app:// standing for the assets folder: one file, imported twice
		urlCheck("import by URL from disk", "/game/assets/Main.fz", ["/game/assets/lib/Util.fz" => util], ["app://" => "/game/assets"],
			["Expected String but found Int"]);
		// where the files are URLs themselves, as in Sunaba
		urlCheck("import by URL in a virtual file system", "app://Main.fz", ["app://lib/Util.fz" => util], new Map(),
			["Expected String but found Int"]);
		// a URL root with no folder, and no such file
		urlCheck("import by unknown URL", "/game/assets/Main.fz", ["/game/assets/lib/Util.fz" => util], new Map(),
			["Cannot find file 'app://lib/Util.fz'", "Expected String but found Int"]);

		Sys.println(failures == 0 ? "all passed" : '$failures failed');
		Sys.exit(failures == 0 ? 0 : 1);
	}
}
