// Every line marked ERR or WARN must produce a diagnostic containing the text after the
// marker, and no other line may produce one. Checked by `haxe check-test.hxml`.
using Sys;

namespace Shapes {
	class Shape {
		private var secret : Int = 1;
		protected var sides : Int;
		public var name : String;

		constructor(n : String, s : Int) {
			name = n;
			sides = s;
		}

		func area() : Float {
			return 0;
		}

		static func unit() : Shape {
			return new Shape("unit", 0);
		}
	}

	class Square extends Shape {
		var size : Float = 1;

		constructor(s : Float) {
			super("square", 4);
			size = s;
			print(secret); // ERR: 'secret' is private to Shape
		}

		func area() : Float {
			return size * size;
		}
	}

	class Bad extends Shape {
		var name : String; // ERR: already declared in superclass Shape

		constructor() { // ERR: must call super(...)
		}

		func area() : String { // ERR: same signature as Shape.area
			return "big";
		}
	}

	private func hidden() : Int {
		return 1;
	}
}

// --- assignments and declarations
var i : Int = 1.5; // ERR: Expected Int but found Float
var f : Float = 1;
var s : String = 5; // ERR: Expected String but found Int
var b : Bool = null; // ERR: Expected Bool but found null
var u : Unknown = 3; // ERR: Unknown type 'Unknown'
var n := null; // ERR: Cannot infer the type of 'n' from null
var ok : String = null;
i = "x"; // ERR: Expected Int but found String
f = i;
i += 0.5; // ERR: += produces Float
i = undefinedThing; // ERR: Unknown identifier 'undefinedThing'

// --- operators
var t1 := 1 + "a";
var t2 := true + 1; // ERR: Operator + cannot be applied to Bool and Int
var t3 := "a" - 1; // ERR: Operator - cannot be applied to String and Int
var t4 := !5; // ERR: Operator ! needs a Bool but found Int
var t5 := 1 && true; // ERR: Operator && needs Bool operands
var t6 := 1 == "1"; // WARN: is always false
var t7 := 1 < "2"; // ERR: Operator < cannot be applied to Int and String
var t8 := true ? 1 : "one"; // ERR: incompatible types Int and String
var t9 : Float = true ? 1 : 2.5;

// --- conditions and loops
if (1) { // ERR: Expected Bool but found Int (condition)
}
while ("yes") { // ERR: Expected Bool but found String (condition)
}
func stray() {
	break; // ERR: 'break' outside of a loop
}
foreach (var x : String in [1, 2]) { // ERR: The items of Array<Int> are Int, not String
}
foreach (var y in 42) { // ERR: Cannot iterate over Int
}

// --- collections
var nums : Array<Int> = [1, 2, "three"]; // ERR: Expected Int but found String (array item)
var anys : Array<Any> = [1, "two"];
var nums2 : Array<Int> = anys;
var floats : Array<Float> = nums; // ERR: Expected Array<Float> but found Array<Int>
var d : Dictionary<String, Int> = { "a" : 1, "b" : "2" }; // ERR: Expected Int but found String (dictionary value)
var dv : Int = d["a"];
var dk : Int = d[3]; // ERR: Expected String but found Int (key)
nums.append("4"); // ERR: Expected Int but found String (argument 1 of 'append')
nums.length = 3; // ERR: 'length' of Array<Int> cannot be assigned
var ch : String = "abc"[0];
"abc"[0] = "z"; // ERR: Strings cannot be changed
var bad := 5[0]; // ERR: Int cannot be indexed
nums.shuffle(); // ERR: Array<Int> has no member 'shuffle'

// --- functions
func add(a : Int, b : Int = 2) : Int {
	return a + b;
}
add(1);
add(1, 2, 3); // ERR: 'add' expects 1 to 2 argument(s) but got 3
add("1"); // ERR: Expected Int but found String (argument 1 of 'add')

func noReturn() : Int { // ERR: must return a value of type Int on every path
	if (true) {
		return 1;
	}
}

func voidFn() : Void {
	return 3; // ERR: returns Void and cannot return a value
}

func missing() : String {
	return; // ERR: must return a value of type String
}

func defaults(a : Int = 1, b : Int) { // ERR: Parameter 'b' needs a default value
}

func dup(a : Int, a : Int) { // ERR: 'a' is already declared in this scope
}

func dead() : Int {
	return 1;
	print("never"); // WARN: Unreachable code
}

var v := voidFn(); // ERR: has no value
add = 3; // ERR: Cannot assign to 'add'
5; // WARN: This expression has no effect

// --- classes
var sq := new Shapes.Square(2);
var area : Float = sq.area();
var shape : Shapes.Shape = sq;
var square : Shapes.Square = shape; // ERR: Expected Shapes.Square but found Shapes.Shape
print(sq.sides); // ERR: 'sides' is protected in Shape
print(sq.nope); // ERR: Square has no member 'nope'
var sh2 := new Shapes.Shape("x"); // ERR: 'new Shape' expects 2 argument(s) but got 1
var sh3 := Shapes.Shape.unit();
Shapes.Shape.area(); // ERR: 'area' is an instance member of Shape
var sq2 := Shapes.Square(3); // ERR: Use 'new Square(...)'
print(sq is String); // WARN: This is always false
print(Shapes); // ERR: Namespace Shapes is not a value
this.x = 1; // ERR: 'this' can only be used in instance methods

// --- try / catch / throw
func throwsInstead(n : Int) : Int {
	if (n > 0) return n;
	throw "negative";
}
func returnsInTry() : String {
	try {
		return "ok";
	} catch (e) {
		return "failed";
	}
}
func missingInCatch() : String { // ERR: must return a value
	try {
		return "ok";
	} catch (e) {
		print(e);
	}
}
try {
	throw voidFn(); // ERR: has no value
} catch (e : Array<Int>) { // ERR: Cannot catch Array<Int>
} catch (e) {
	var n : Int = e;
} catch (e : String) { // WARN: never reached
}
try {
	print(1);
} catch (e : String) {
	var n : Int = e; // ERR: Expected Int but found String
} finally {
	if (true) break; // ERR: 'break' outside of a loop
}

// --- the built-in Error class
class Failure extends Error {
	constructor() {
		super("failed");
	}
}
var failure : Error = new Failure();
var failMsg : String = failure.message;
var badErr := new Error(5); // ERR: Expected String but found Int
var badMsg : Int = failure.message; // ERR: Expected Int but found String
print(failure.nope); // ERR: Error has no member 'nope'

// --- classes extending Lua classes
var LuaBase := require("some.Base");
var notRequired : Any = null;
class FromLua extends LuaBase {
	func f() : Any {
		return this.anything + super.whatever();
	}
}
class NotReady extends notRequired { // ERR: must be initialized with require(...)
}
var fromLua := new FromLua(1, 2, "any arguments");
var inherited : Any = fromLua.inherited;
var isLua : Bool = fromLua is LuaBase;
var luaObject := new LuaBase();
func takesLua(b : LuaBase) : Any {
	return b.x;
}
var notLua := new notRequired(); // ERR: Unknown type
