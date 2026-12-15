using Sys;
using Std.Collections;

namespace Features {

	class Animal {
		static var count : Int;
		protected var name : String;

		constructor(n : String) {
			name = n;
			count += 1;
		}

		func speak() : String {
			return name + " makes a sound";
		}

		func toString() : String {
			return "Animal(" + name + ")";
		}
	}

	class Dog extends Animal {
		var tricks : Array<String> = [];

		func speak() : String {
			return super.speak() + ": woof";
		}

		func learn(t : String) {
			tricks.append(t);
		}
	}

	func greet(who : String, punct : String = "!") : String {
		return "Hello, " + who + punct;
	}
}

using Features;

// arithmetic
print(7 / 2);
print(7.0 / 2);
print(-7 % 3);
print(1 + 2 * 3 - -4);
var s := "n=" + 1 + 2;
print(s);
print("sum=" + (1 + 2));

// ternaries
var big := 5 > 3 ? "yes" : "no";
var maybe : Bool = false;
var t := true ? maybe : true;
print(big + " " + t);

// assignment and ++ as values
var a : Int = 1;
var b : Int = a++;
var c : Int = ++a;
var d : Int;
d = a = 10;
print("" + a + " " + b + " " + c + " " + d);

// loops: break and continue together
var found : Int = -1;
for (var i : Int = 0; i < 10; i++) {
	if (i % 2 == 0) {
		continue;
	}
	if (i > 6) {
		found = i;
		break;
	}
}
print("found " + found);

var w : Int = 0;
while (w < 3) w += 1;
print("w " + w);

foreach (var ch in "abc") {
	print(ch);
}

// else-if chain
func classify(n : Int) : String {
	if (n < 0) return "negative";
	else if (n == 0) return "zero";
	else return "positive";
	print("unreachable");
}
print(classify(-2) + " " + classify(0) + " " + classify(9));

// classes
var rex := new Dog("Rex");
rex.learn("sit");
rex.learn("roll");
print(rex.speak());
print(rex.tricks);
print(rex);
print(new Animal("Cat").speak());
print("animals: " + Animal.count);
print(rex is Dog, rex is Animal, rex is String, "x" is String, 3 is Int, 3.5 is Int);

// collections
var nums : Array<Int> = [3, 1, 2];
nums.append(4);
nums[0] = 30;
nums[1] += 5;
print(nums, nums.length, nums.indexOf(2), nums.contains(9));
var ages : Dictionary<String, Int> = { "ann" : 31, "bob" : 42 };
ages["cy"] = 7;
print(ages.count(), ages.containsKey("bob"), ages["ann"]);
var total : Int = 0;
foreach (var k : String in ages) {
	total += ages[k];
}
print("total " + total);

// strings
var msg := "  Hello Moon  ";
print("[" + msg.trim() + "]", msg.length, msg.trim().toUpper(), msg.indexOf("Moon"));
print("a,b,c".split(","), "moon".substring(1, 3), "x".replace("x", "y"));

// defaults, local functions, recursion
print(greet("you"), Features.greet("Lua", "?"));
func fib(n : Int) : Int {
	return n < 2 ? n : fib(n - 1) + fib(n - 2);
}
print(fib(15));

// identifiers that are Lua keywords
var end : Int = 3;
var local : Int = end * 2;
print(end + local);
var x : String = null;
print(x == null, x != null);
