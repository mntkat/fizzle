// Getters and setters. Every line marked ERR or WARN must produce a diagnostic containing the
// text after the marker, and no other line may produce one.
class Box {
	private var w : Int = 1;
	get width() : Int {
		return w;
	}
	set width(value : Int) {
		w = value;
	}
	get area() : Int {
		return width * width;
	}
	set onlySet(value : String) {
	}
	private set secret(value : Int) {
	}
	get name() : String {
		return "box";
	}
	set name(value : Int) { // ERR: takes Int but its getter returns String
	}
	get withParam(x : Int) : Int { // ERR: cannot take parameters
		return x;
	}
	set noParam() { // ERR: exactly one parameter
	}
	set returns(v : Int) : Int { // ERR: cannot return a value
		return v;
	}
	get nothing() : Void { // ERR: must return a value
	}
	var width : Int; // ERR: Duplicate member 'width'
	static get total() : Int {
		return 0;
	}
	set total(v : Int) { // ERR: both be static
	}
	func useInside() {
		width = 3;
		width += 1;
		var s : String = area; // ERR: Int
	}
}

class Bigger extends Box {
	get width() : Int {
		return super.width + 1;
	}
	func area() : Int { // ERR: hides property
		return 0;
	}
}

class Clash extends Box {
	var name : String = ""; // ERR: already declared in superclass
}

var b := new Box();
var a : Int = b.area;
b.width = 4;
b.width++;
b.area = 3; // ERR: has a getter but no setter
var s : String = b.onlySet; // ERR: has a setter but no getter
b.onlySet = "fine";
b.secret = 1; // ERR: private
var wrong : String = b.width; // ERR: Int
b.width = "four"; // ERR: String
var t : Int = Box.total;
var direct : Int = b.get_width();
