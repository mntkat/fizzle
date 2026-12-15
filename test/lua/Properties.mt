// Getters and setters: declared in moontalk, and the get_/set_ methods of Haxe properties
// (a stand-in for Sunaba's classes, from Properties.host.lua).
var Widget := require("sunaba.Widget");

class Temperature {
	private var c : Float = 0;
	static var made : Int = 0;
	constructor(c : Float) {
		this.c = c;
		Temperature.made++;
	}
	get celsius() : Float {
		return c;
	}
	set celsius(value : Float) {
		c = value < -273.15 ? -273.15 : value;
	}
	get fahrenheit() : Float {
		return celsius * 9 / 5 + 32;
	}
	set fahrenheit(value : Float) {
		celsius = (value - 32) * 5 / 9;
	}
	static get count() : Int {
		return made;
	}
}

class Counter {
	var n : Int = 0;
	var reads : Int = 0;
	get value() : Int {
		reads++;
		return n;
	}
	set value(v : Int) {
		n = v;
	}
	get readCount() : Int {
		return reads;
	}
}

class Loud extends Counter {
	get value() : Int {
		return super.value * 10;
	}
	set value(v : Int) {
		super.value = v + 1;
	}
}

class Fancy extends Widget {
	func show() : String {
		return this.label + " plain " + this.plain;
	}
}

var t := new Temperature(100);
print("celsius " + t.celsius + ", fahrenheit " + t.fahrenheit);
t.fahrenheit = 32;
print("after fahrenheit = 32: celsius " + t.celsius);
t.celsius = -500;
print("clamped: " + t.celsius);
t.celsius += 10;
print("after += 10: " + t.celsius);
new Temperature(1);
print("made " + Temperature.count);

var c := new Counter();
c.value = 5;
c.value++;
++c.value;
var old := c.value++;
print("value " + c.value + ", old " + old + ", reads " + c.readCount);
var assigned := (c.value = 42);
print("assigned " + assigned + ", value " + c.value);

var loud := new Loud();
loud.value = 2;
print("loud " + loud.value);
var asCounter : Counter = loud;
print("as Counter " + asCounter.value);

var w := new Widget();
print("label " + w.label);
w.label = "hello";
print("label " + w.label + ", plain " + w.plain);
w.plain += 1;
print("plain " + w.plain);
print("parent " + w.parent.label);
Widget.current = w;
print("current " + Widget.current.label);
print("made " + Widget.made);

var f := new Fancy();
f.label = "fancy";
print(f.show());
var anything : Any = f;
anything.label = "dynamic";
print("any " + anything.label);
try {
	var nothing : Any = null;
	print(nothing.label);
} catch (e : Error) {
	print("caught: " + e.message.contains("Properties.mt:104: attempt to index a nil value (reading 'label')"));
}
