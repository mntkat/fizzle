# fizzle

fizzle is a small, statically typed, class-based scripting language that compiles to
**Lua 5.1**. This repository has its parser, type checker and Lua transpiler, all written in
Haxe. It also has `fizzle.lua`, the same compiler compiled to Lua, so plain Lua can load
and run `.fz` files directly.

```
using Sys;

class Greeter {
	private var name : String;

	constructor(n : String) {
		name = n;
	}

	func greet(punct : String = "!") : String {
		return "Hello, " + name + punct;
	}
}

var g := new Greeter("Moon");
print(g.greet());
```

```powershell
lua bin/fz.lua hello.fz
```

---

## Contents

- [Getting started](#getting-started)
- [The language](#the-language)
- [Tools](#tools)
- [Using fizzle from Lua](#using-fizzle-from-lua)
- [fizzle in Sunaba](#fizzle-in-sunaba)
- [How it compiles](#how-it-compiles)
- [Repository layout and tests](#repository-layout-and-tests)

---

## Getting started

You need [Lua 5.1](https://www.lua.org) to run programs. Newer Lua versions are untested. To build the
tools or use the Haxe API you also need [Haxe](https://haxe.org) 4.3+.

```powershell
haxe lua-build.hxml
```

That builds `bin/fizzle.lua` (compiler plus runtime, one file) and `bin/fz.lua` (the
command-line runner). After that, Haxe is no longer needed:

```powershell
lua bin/fz.lua examples/Example2.fz
```

---

## The language

### Comments and statements

```
// line comment
/* block
   comment */
print("statements end with a semicolon");
```

### Variables and types

```
var count : Int = 3;     // explicit type
var ratio := 0.5;        // `:=` infers the type from the value (Float here)
var label : String;      // no initializer: Int/Float get 0, Bool false, others null
```

`const` declares a constant. It takes the same forms as `var`, but it must have a value and
the checker rejects any later assignment (`=`, `+=`, `++` ...) to it:

```
const LIMIT := 10;
const GREETING : String = "hi";

class Box {
	static const SIDES := 6;   // fields can be constants too
	const label := "box";
}

LIMIT = 11;                 // error: Cannot assign to constant 'LIMIT'
const items := [1, 2];
items.push(3);              // fine: the constant is the reference, not the array's contents
```

A field of a `foreign class` may be declared `const` without a value, to say Lua code
should only read it.

| Type | Notes |
|---|---|
| `Int` | Whole numbers. `Long` is the same type. |
| `Float` | `Double` and `Number` are the same type. |
| `Bool` | `true` / `false` |
| `String` | Immutable text |
| `Void` | Return type of functions that return nothing |
| `Array<T>` | Zero-indexed list |
| `Dictionary<K, V>` | Key/value map |
| `Any` | Dynamic: anything goes in and out, any member can be used. `Object` is the same. |
| `(A, B) -> R` | A function taking `A` and `B` and returning `R`; see [Anonymous functions and closures](#anonymous-functions-and-closures) |
| `Func` | Any function: it takes any arguments and returns `Any`; see [Anonymous functions and closures](#anonymous-functions-and-closures) |
| `Class<T>` | A class itself, used as a value: `Sprite` has type `Class<Sprite>`; see [Generic functions](#generic-functions) |
| class names | Any class you declare |

**Literals:**

| Kind | Examples |
|---|---|
| Integer | `42`, `0xFF`, `10L` |
| Float | `3.14`, `1e-3`, `2.0f`, `5d` (an `f`/`d` suffix makes a float) |
| String | `"double"` or `'single'` quotes, escapes `\n \t \r \0 \\ \" \'` |
| Others | `true`, `false`, `null` |
| Array | `[1, 2, 3]` |
| Dictionary | `{ "ann" : 31, "bob" : 42 }` |

**Conversions:** `Int(x)`, `Float(x)`, `String(x)` and `Bool(x)` convert between types.
`Int("12")` parses a string, and `Int` truncates toward zero.

### Operators

From lowest to highest precedence:

| Operators | Meaning |
|---|---|
| `=  +=  -=  *=  /=  %=` | assignment (right-associative, usable as a value) |
| `c ? a : b` | conditional |
| `\|\|` | logical or |
| `&&` | logical and |
| `==  !=` | equality |
| `<  >  <=  >=  is` | comparison, type test |
| `+  -` | add, subtract; `+` joins strings if either side is a `String` |
| `*  /  %` | multiply, divide, remainder |
| `!  -  ++  --` | prefix operators |
| `x++  x--  f()  a[i]  a.b` | postfix |

Classes can [declare operators](#operators-1) for their instances.

- `/` on two `Int`s is integer division: `7 / 2` is `3`, while `7.0 / 2` is `3.5`.
- `%` keeps the sign of the left operand: `-7 % 3` is `-1`.
- `x is T` tests a value's type at run time: `rex is Animal`, `3 is Int`, `"x" is String`.
- `!`, `&&`, `||` and conditions need `Bool` values. No other values count as true or false.

### Control flow

```
if (n < 0) {
	print("negative");
} else if (n == 0) {
	print("zero");
} else {
	print("positive");
}

while (w < 3) w += 1;

for (var i : Int = 0; i < 10; i++) {
	if (i % 2 == 0) continue;
	if (i > 6) break;
}

foreach (var x in [1, 2, 3]) print(x);         // array items
foreach (var ch in "abc") print(ch);           // characters of a string
foreach (var key : String in ages) print(ages[key]);   // dictionary keys
```

Braces can be left out for single statements, as in C.

### Exceptions: `try`, `catch`, `finally`, `throw`

```
class NotFound extends Error {             // built-in Error class
	public var key : String;
	constructor(k : String) {
		super("no entry for " + k);          // sets message
		key = k;
	}
}

func lookup(key : String) : String {
	if (key == "") throw new Error("empty key");
	throw new NotFound(key);
}

try {
	print(lookup("moon"));
} catch (e : NotFound) {                    // clauses are tried in order
	print(e.message);                       // no entry for moon
} catch (e : RuntimeError) {               // Lua's own errors, e.g. using null
	print("bug: " + e.message);
} catch (e : Error) {                       // any other Error
	print(e);                               // Error: empty key
} catch (e : String) {                      // a thrown string stays a String
	print("thrown: " + e);
} catch (e) {                               // no type (or Any) catches everything
	print("something else: " + e);
} finally {
	print("always runs");
}
```

- **Throwing:** `throw value;` throws any value, but an `Error` (or a subclass of it) is
  the usual choice.
- **The built-in `Error` class** (also reachable as `Std.Error`):
  - `new Error(message)` creates one; the message is optional.
  - `e.message` holds the message.
  - `e.toString()` gives `"Name: message"`, using the class's own name for subclasses
    (`NotFound: no entry for moon`), or just the name when the message is empty.
  - Extend it for your own error types and call `super(message)` from their constructors.
  - An uncaught `Error` prints its `toString()` text and a traceback.
  - A program may declare its own class named `Error`, which then replaces the built-in one.
- **Catching:**
  - `catch (e : T)` catches values that pass `e is T`, so a clause for a class also catches
    its subclasses. Clause types can be classes, `String`, `Int`, `Float`, `Bool` or `Any`.
  - If no clause matches, the error continues outward.
  - `throw e;` inside a catch rethrows.
  - The checker warns about clauses after a catch-everything clause, since they can never run.
- **Lua run-time errors** (such as using a field of `null`) are caught as
  `RuntimeError`, a built-in subclass of `Error`, so `catch (e : Error)` and
  `catch (e : RuntimeError)` both catch them. Their `message` is Lua's message, starting
  with the file and line, as in `Main.fz:12: attempt to index a nil value`. Values your
  code throws are caught as they were thrown, so a thrown string is still a `String`.
- **`finally`** runs whether the `try` finished normally, returned, broke out of a loop,
  threw, or was caught. A `try` needs at least one `catch` or a `finally`.
- **Control flow:** `return`, `break` and `continue` work inside `try` and `catch` blocks. A
  function whose paths all end in `return` or `throw` counts as always returning.

### Functions

```
func add(a : Int, b : Int) : Int {
	return a + b;
}

func greet(who : String, punct : String = "!") : String {   // default value
	return "Hello, " + who + punct;
}

func log(message) {          // a parameter without a type is Any; no return type means Void
	print("[log] " + message);
}

func find(name : String, ?from : Int) : Int {   // optional: may be left out, and is then null
	// ...
}
```

- `func` is the only function keyword. `function` is an ordinary identifier.
- A parameter with a default value or `?` may be left out of a call. Parameters after it must
  be optional too.

- Functions can be called before they are declared. Functions declared inside other
  functions are local to them.
- A function with a non-`Void` return type must return a value on every path.
- Code after a `return`, `break` or `continue` gets an "Unreachable code" warning.

### Anonymous functions and closures

Functions are values. An anonymous function (a lambda) can be written three ways:

```
var twice := (x : Int) => x * 2;                 // => and an expression: it is returned
var greet := name => {                           // => and a block; one parameter needs no ()
	return "hi " + name;
};
var square := func(x : Int) : Int {              // func without a name; can declare a return type
	return x * x;
};
print(twice(4), greet("ann"), square(3));
```

They are **closures**: they use the variables around them, which live on as long as the
function does, and see later changes to them.

```
func makeCounter() : () -> Int {
	var count := 0;
	return () => {
		count += 1;
		return count;
	};
}
var next := makeCounter();
next();
print(next());                                   // 2
```

**Function types** are written `(Int, String) -> Bool`. `() -> Void` takes nothing and returns
nothing, and with one parameter the parentheses can be left out: `Int -> Int`. Arrows
group to the right, so `Int -> Int -> Int` is a function returning a function.

```
func apply(values : Array<Int>, f : (Int) -> Int) : Array<Int> {
	var out : Array<Int> = [];
	foreach (var v in values) out.append(f(v));
	return out;
}
print(apply([1, 2, 3], v => v + 10).join(","));  // 11,12,13
```

- **Inferred types:** a parameter without a type takes it from the function type expected
  where the lambda is used: `v` above is an `Int`. Elsewhere it is `Any`. A lambda without a
  return type takes the expected one, or else the type of what it returns (`Void` when it
  returns nothing).
- **Void callbacks:** where a function returning `Void` is expected, an expression body is just
  run, so `each(items, s => print(s))` works.
- **Fitting a function type:** a function can be used where a function type is expected if
  it needs no more arguments than that type passes (it may take fewer), its parameters accept
  the argument types, and its return type fits (anything fits `Void`).
- **`Func`** holds any function, whatever its parameters and return type. Calling one takes
  any arguments and returns `Any`, and a `Func` fits where a function type is expected.
  `x is Func` tests at run time whether `x` is a function.

  ```
  var handlers : Dictionary<String, Func> = new Dictionary<String, Func>();
  handlers["add"] = (a : Int, b : Int) => a + b;
  handlers["shout"] = (s : String) => s.toUpper();
  print(handlers["add"](2, 3));                  // 5
  ```
- **`this`** inside a lambda is the object of the method it was written in.
- **Methods as values:** `obj.method` and a bare method name inside a class, when not
  called, give a function bound to that object: `button.onClick = this.save;`.
- A lambda made in a `foreach` loop captures that iteration's item, so each one sees its
  own.
- `return`, `break` and `continue` inside a lambda apply to the lambda, not to the code
  around it.

### Generic functions

A function can take **type parameters**, written after its name. Each call works them out
from its arguments:

```
func first<T>(items : Array<T>) : T {
	return items[0];
}

func map<T, R>(items : Array<T>, f : (T) -> R) : Array<R> {
	var out : Array<R> = [];
	foreach (var x in items) out.append(f(x));
	return out;
}

var n := first([1, 2, 3]);                       // Int
var lengths := map(["a", "bb"], s => s.length);  // Array<Int>: s is a String
```

- **Inference:** each call matches its arguments against the parameter types to find out what
  `T` is. The arguments that are not anonymous functions go first, so an anonymous function's
  untyped parameters get the types found from them. A type parameter that no argument decides
  is its constraint, or `Any`.
- **Constraints:** `T : Base` accepts only `Base` and its subclasses. Inside the function, a
  `T` has `Base`'s members:

  ```
  func names<T : Animal>(items : Array<T>) : Array<String> {
  	var out : Array<String> = [];
  	foreach (var a in items) out.append(a.speak());
  	return out;
  }
  ```

- **Inside the function** a `T` without a constraint only has `toString()`, and it can only be
  stored where a `T` (or `Any`) is expected. `x is T`, `new T()` and `catch (e : T)` are errors,
  because type parameters do not exist at run time.
- **Class values:** a class name used as a value is the class itself, of type `Class<C>`. This
  is how Haxe APIs take a type, and `Class<T>` parameters decide `T`:

  ```
  foreign class Entity {
  	func getComponent<T>(type : Class<T>) : T;
  }
  var sprite := entity.getComponent(Sprite);     // a Sprite
  var c : Class<Component> = Sprite;             // a subclass's class fits
  ```

  At run time a class value is the class's Lua table, which is what Haxe code takes for a
  `Class<T>`.
- **Where:** functions, methods, static functions and foreign class members can be generic.
  Constructors, getters, setters and anonymous functions cannot, and calls cannot give type
  arguments explicitly (`f<Int>(x)`): they come from the arguments.
- A generic function used as a value, without being called, works as if each type parameter
  were its constraint, or `Any`.

### Classes

```
class Animal {
	static var count : Int;          // shared by all instances: Animal.count
	protected var name : String;     // visible here and in subclasses

	constructor(n : String) {
		name = n;
		count += 1;
	}

	func speak() : String {
		return name + " makes a sound";
	}

	func toString() : String {       // used by print and String(...)
		return "Animal(" + name + ")";
	}
}

class Dog extends Animal {
	var tricks : Array<String> = [];   // initialized for each new instance

	func speak() : String {            // override: same parameter and return types
		return super.speak() + ": woof";
	}
}

var rex := new Dog("Rex");
print(rex.speak());
```

- `new Class(args)` creates an instance. Inside methods, fields can be used bare (`name`) or
  as `this.name`.
- **Constructors:** `constructor(...)`, which can also be written `func new(...)`, as in
  Haxe. A class without a constructor uses its superclass's. A subclass
  constructor must call `super(...)` when the superclass constructor needs arguments.
- **Inheritance:** single inheritance with `extends`. A subclass can be used anywhere its
  superclass is expected.
- **Members are public by default:**
  - `private` members are visible only inside the class.
  - `protected` members are visible in the class and its subclasses.
  - A subclass cannot redeclare a field of its superclass.
- **Static members:** `static` vars and funcs belong to the class itself, as in `Animal.count`.
- **Implied class names:** a top-level class may leave out its name, as in `class { ... }`
  or `class extends Animal { ... }`. It is then named after its file, without directory or
  extension: in `Dog.fz` it declares `Dog`. The file name must be a valid identifier.
- **Reserved member names:** `new`, `__init`, `__index`, `__name`, `__super`, `__tostring`,
  `__operators`, `__events` and names starting with `__op_` are used by the generated Lua.

#### Getters and setters

A property looks like a field but runs code when it is read or assigned:

```
class Temperature {
	private var c : Float = 0;

	get celsius() : Float {
		return c;
	}
	set celsius(value : Float) {
		c = value < -273.15 ? -273.15 : value;
	}
	get fahrenheit() : Float {          // a getter without a setter is read-only
		return celsius * 9 / 5 + 32;
	}
	static get absoluteZero() : Float {
		return -273.15;
	}
}

var t := new Temperature();
t.celsius = 25;                         // calls the setter
t.celsius += 1;                         // calls the getter, then the setter
print(t.fahrenheit);                    // calls the getter
```

- A getter takes no parameters and returns the value. A setter takes the new value and
  returns nothing. When a property has both, they must agree on its type, and both must be
  static or neither.
- A property with only a getter cannot be assigned, and one with only a setter cannot be
  read.
- Subclasses can override a getter or setter. `super.x` uses the superclass's.
- `get` and `set` are not reserved words: they only start a getter or setter as the first
  word of a class member.
- They compile to methods named `get_x` and `set_x`, the names Haxe gives property
  accessors, so Lua and Haxe code can call them too.

#### Operators

A class can declare what operators do with its instances:

```
class Vec {
	var x : Float;
	var y : Float;
	constructor(x : Float, y : Float) {
		this.x = x;
		this.y = y;
	}
	operator +(other : Vec) : Vec {
		return new Vec(x + other.x, y + other.y);
	}
	operator -() : Vec {                              // -v
		return new Vec(-x, -y);
	}
	operator *(by : Float) : Vec {                    // v * 2
		return new Vec(x * by, y * by);
	}
	operator *(other : Vec) : Float {                 // v * w
		return x * other.x + y * other.y;
	}
	static operator *(by : Float, v : Vec) : Vec {    // 2 * v
		return v * by;
	}
	operator ==(other : Vec) : Bool {
		return x == other.x && y == other.y;
	}
}

var v := new Vec(1, 2);
v += new Vec(3, 4) * 2;                 // v = v + new Vec(3, 4) * 2
```

As in Haxe, a method can be marked as an operator instead, and then has a name too. `A` is the
left operand and `B` the right one:

```
class Money {
	var cents : Int = 0;

	@op(A + B)
	func add(other : Money) : Money { ... }        // a + b, or a.add(b)

	@op(A * B)
	static func timesLeft(by : Int, m : Money) : Money { ... }    // 3 * m

	@op(-A)
	func negate() : Money { ... }
}
```

- `+ - * / %`, prefix `-`, and `== < <=` can be declared. The rest follow from them: `a += b`
  is `a = a + b`, `a != b` is the opposite of `a == b`, `a > b` is `b < a`, and `a >= b` is
  `b <= a`.
- The left operand is `this` and the right one is the parameter. When the left operand is of
  another type, as in `2 * v`, declare a `static` operator with both; its second parameter is
  the class. The left operand's own operators are looked at first.
- An operator can be declared several times for different operand types. The most specific one
  that takes the operands is used.
- `==`, `<` and `<=` take the class itself (or a superclass) and return `Bool`. Comparing with
  `null` never calls `==`: only `null` equals `null`. A dictionary's keys are not compared
  with it either.
- `+` with a `String` on either side always joins strings.
- Subclasses inherit operators and can override them, like methods.
- With an operand of type `Any`, the operator is chosen at run time if it has to be. For a
  class that extends a Lua class, that needs objects made with `new`.
- In a [foreign class](#foreign-classes), `operator +(other : Vec) : Vec;` says that Lua's own
  operator works on its objects.
- Both forms follow the same rules. Overriding a method marked with `@op` overrides the
  operator, without marking it again. In a foreign class, an `@op` method is called by name.
- `operator` is not a reserved word: it only has this meaning before an operator in a class.

### Namespaces, `using` and files

```
namespace Geometry {
	class Point { /* ... */ }
	func origin() : Point { return new Point(0, 0); }
}

namespace Game.Levels;     // file-scoped: the rest of the file is in Game.Levels

using Geometry;            // use Point and origin() without the prefix
using Example3.Vector3;    // bring a single class into scope
```

- Code outside any namespace is global.
- Namespace-level declarations marked `private` are visible only in their own file.
- Built-in names live in the `Sys`, `Std` and `Std.Collections` namespaces. They can also be
  used without `using`.

**Splitting a program across files** uses the `#import` directive. Paths are relative to
the importing file, and each file is compiled once:

```
#import "./Example.fz"
#import "./Example3.fz"

print(Example.SumClass.add(1, 2));
```

An import can also be a URL, such as `#import "app://lib/Util.fz"`, as Sunaba names files.
A URL is the same file wherever it is imported from, and a relative path in a file that was
itself imported by URL is relative to that URL. Where the files are on disk, such as in a
build or an editor, the host says which folder a URL root stands for
([`fizzle.seturlroot`](#using-fizzle-from-lua), or `FileIO.urlRoots` from Haxe). Sunaba's
Gamepak and Studio map the project's `rootUrl` to its assets folder.

### Lua modules and Lua classes

`require("name")` loads a Lua module, as Lua's own `require` does; its value has type `Any`.
A variable initialized with `require(...)` can also be used as a class, when the module is
a class compiled from Haxe (such as Sunaba's API) or built the same way: a table with
`prototype` (instance methods), `new(...)` (creates an instance) and `super(self, ...)`
(the constructor body). Such a variable can be used with `new`, `is`, `catch` and type
annotations, and fizzle classes can extend it:

```
var Node := require("sunaba.Node");

class Player extends Node {
	var health : Int = 100;
	constructor(name : String) {
		super();                   // runs Node's constructor
		this.name = name;          // members of Node are not checked: they are Any
	}
	func ready() {                 // overrides Node.ready
		print("ready: " + this.name);
	}
}

var p := new Player("hero");
var isNode : Bool = p is Node;   // true
var n := Node.create();          // static functions are called on the class
```

A class with a Lua ancestor is created in the same layout (`Player.prototype`,
`Player.new`), so Lua and Haxe code can use and extend it too. Members inherited from
the Lua class, and the arguments of its constructor, are not type checked.

**Haxe properties work like fizzle properties.** Haxe compiles a property with a getter or
setter (`var rootNode(get, default):Node`) to `get_rootNode` and `set_rootNode` methods, and
leaves the field itself `nil`. So when fizzle does not know an object to be a fizzle
class (a Lua class, an object it gives, or a value of type `Any`), it reads `o.x` with
`__fz.get`, which calls `o:get_x()` if there is such a method and reads the field
otherwise, and assigns `o.x = v` with `__fz.set`, which calls `o:set_x(v)` the same way. On a
class itself (`App.global`) the static accessors are called, without `self`:

```
var App := require("sunaba.App");

class Main extends App {
	func init() {
		var root := this.rootNode;      // calls get_rootNode()
		root.name = "Main";             // calls set_name("Main") if Node has it
		print(App.global == this);      // calls App.get_global()
	}
}
```

### Foreign classes

A `foreign class` declares a class that already exists in Lua, usually one compiled from Haxe,
such as Sunaba's API. Its members are declared with their types but have no bodies, so code
that uses the class is type checked like code that uses a fizzle class:

```
namespace Sunaba.Core.Native;

public foreign class NativeBase {
	public func getClass() : String;
	public func isClass(classname : String) : Bool;
	public static func callStatic(classname : String, methodname : String, args : ArrayList) : Variant;
}

public foreign class NativeObject extends NativeBase {
	public func new(classname : String, ?args : ArrayList, ?scriptType : ScriptType);
	public func free() : Void;
	public static func getService(classname : String) : NativeObject;
}
```

```
namespace Sunaba;

@require("sunaba.core.BaseClass")
public foreign class BaseClass {
}
```

- **Where the class comes from:** with `@require("module")` the class is `require("module")`.
  Without it, it is the Lua global of the same name (`NativeObject` above), whatever the
  namespace. The namespace only names the class in fizzle.
- **Members:** methods, `static` functions, fields (`var tag : String;`, without a value),
  getters and setters (`get name() : String;`) and a constructor, written as
  `constructor(...);` or `func new(...);`, and [operators](#operators-1). A class without a constructor takes no
  arguments. Getters and setters are called as Haxe names them: `get_name()` and
  `set_name(v)`. Methods can be [generic](#generic-functions), as Haxe's are:
  `func getComponent<T>(type : Class<T>) : T;`.
- **Only declared members can be used:** a misspelt member is an error, unlike a member of a
  `var X := require(...)` class, which is not checked.
- **Inheritance:** a foreign class can extend another foreign class, and redeclare its
  members as Haxe externs do. fizzle classes can extend foreign classes; they are then laid
  out as Haxe lays out classes, as with `require` classes.
- No Lua code is generated for a foreign class.
- `x is C` works for native objects (userdata) when the host sets `isnative` on the
  `fizzle_runtime` module: a function taking an object and a class. Sunaba does.
- `foreign` is not a reserved word: it only has this meaning before `class`.

### Built-in functions and methods

| Name | Description |
|---|---|
| `print(a, b, ...)` | Prints values separated by tabs. |
| `require(name)` | Loads a Lua module; see [Lua modules and Lua classes](#lua-modules-and-lua-classes). |
| `Sys.args()` | The program's command-line arguments, as an `Array<String>`. |
| `Error`, `RuntimeError` | Built-in error classes; see [Exceptions](#exceptions-try-catch-finally-throw). |
| `x.toString()` | Text form of any value. |

| Type | Members |
|---|---|
| `String` | `length`, `toUpper()`, `toLower()`, `trim()`, `charAt(i)`, `contains(s)`, `startsWith(s)`, `endsWith(s)`, `indexOf(s, from?)`, `substring(start, end?)`, `split(sep)`, `replace(from, to)` |
| `Array<T>` | `length`, `append(x)` / `push(x)`, `pop()`, `insert(i, x)`, `removeAt(i)`, `indexOf(x)`, `contains(x)`, `clear()`, `join(sep?)` |
| `Dictionary<K, V>` | `length` / `count()`, `keys()`, `values()`, `containsKey(k)`, `remove(k)`, `clear()`, and `d[k]` to read or write |

### Type checking rules

The checker runs before compiling and stops on errors.

- `Int` converts to `Float`, and a subclass converts to its superclass.
- `null` converts to any type except `Int`, `Float` and `Bool`.
- `Array` and `Dictionary` type parameters must match exactly. `Array<Int>` is not an
  `Array<Float>`, but `Any` matches anything.
- `var x := e` gives `x` the type of `e`. An untyped function that contains `return value;`
  returns `Any`; an untyped anonymous function returns the type of what it returns.
- Generic functions find their type parameters from each call's arguments; see
  [Generic functions](#generic-functions). `Class<A>` converts to `Class<B>` when `A` converts to `B`.
- Function types check parameter types, argument counts and return types; see
  [Anonymous functions and closures](#anonymous-functions-and-closures).
- Calls check the number of arguments and their types, and default values count.
- Unknown names get a "did you mean" suggestion when a similar name exists.
- **Errors** include wrong types, missing returns, privacy violations, bad overrides, a
  missing `super(...)` call, `break` or `continue` outside a loop, and catching a type that
  can't be caught.
- **Warnings** include unreachable code, catch clauses that can never run, and unknown
  directives.

Use `Any` to opt out of checking for a value. Use `--no-check` (CLI) or
`fizzle.typecheck = false` (Lua) to skip the checker entirely.

---

## Tools

### `fz` — compile and run (pure Lua)

```
lua bin/fz.lua [options] file.fz [args...]
```

| Option | Description |
|---|---|
| *(none)* | Compile `file.fz` and its `#import`s, then run it. Later arguments go to `Sys.args()`. |
| `-e code` | Run code given on the command line, as in `lua bin/fz.lua -e 'print(1 + 2);'`. |
| `-c`, `--check` | Type check only and print diagnostics. Exits with 1 if there are errors. |
| `-l`, `--lua` | Print the generated Lua instead of running. |
| `-o file` | Write a self-contained Lua bundle (runtime included) that plain `lua` can run. |
| `--no-check` | Skip the type checker. |
| `-q` | Hide warnings. |
| `-v`, `-h` | Print the version or the help text. |

If the program returns a number at the top level, that becomes the exit code. Compile errors
print as `file:line:col: message` and exit with 1.

### Haxe command-line tools

These run the compiler natively through Haxe, from the repository root.

**Transpile:**

```powershell
haxe lua.hxml examples/Example2.fz -o out
```

| Option | Description |
|---|---|
| `-o dir` | Write one `.lua` per module, plus `fizzle_runtime.lua` (default `out`). |
| `--bundle file.lua` | Write a single self-contained file instead. |
| `--root dir` | Folder that module names are relative to (default: the first entry's folder). |
| `--force` | Write output even when there are errors. |
| `--no-check` | Skip the type checker. |

**Type check:**

```powershell
haxe check.hxml examples/Example2.fz
```

Accepts `--root dir`. Prints diagnostics and an error/warning count.

**Parse and print (round-trip test):**

```powershell
haxe test.hxml examples/Example.fz
```

### Using the compiler from Haxe

The `api` folder is a haxelib (`fizzle`) with these entry points:

```haxe
import fizzle.Parser;
import fizzle.lua.LuaTranspiler;

final r = Parser.parseString(source, "main.fz");    // { program, errors }

final t = new LuaTranspiler("src");                 // source root
t.addFile("src/main.fz");                           // follows #import
final outputs = t.transpile();                      // [{ module, path, source, lua, map }]
if (t.errors.length == 0)
	sys.io.File.saveContent("app.lua", LuaTranspiler.bundle(outputs, ["main"]));
```

Each output's `map` is a version 3 source map of its `lua` back to `source`, as JSON, for
debuggers. The generated code is line-aligned (see [How it compiles](#how-it-compiles)), so
the map gives each line of the file's code the same line of the `.fz` file. Lines that hold no
code, and the lines after the file's code that run its items, have no mapping.

`fizzle.sema.Project` and `fizzle.sema.TypeChecker` are available on their own for
analysis, and `fizzle.Printer` turns an AST back into source.

For editors, `fizzle.sema.Completion` works on unsaved text. Files the text imports are
read from disk, or through the optional `read` function:

```haxe
import fizzle.sema.Completion;

final report = Completion.check(text, "src/Main.fz");        // report.errors, report.warnings
final items = Completion.complete(text, "src/Main.fz", caret); // [{ label, kind, detail }]
```

`complete` lists what can be written at `caret` (an index into `text`):
- **After a dot:** the members of the value's type, a class's static members, or a namespace's contents.
- **After `:`, `<`, `new` or `extends`:** type names.
- **Elsewhere:** the locals, members, names and keywords in scope.

It doesn't filter by the word being typed, because editors narrow the list as you type. Inside
strings and comments it returns nothing.

---

## Using fizzle from Lua

`bin/fizzle.lua` is one module containing the compiler, type checker and runtime. It needs
no C libraries.

```lua
package.path = "bin/?.lua;" .. package.path
local fizzle = require("fizzle")

fizzle.dofile("main.fz")                          -- compile main.fz and its #imports, run it
local f, err = fizzle.loadfile("main.fz")         -- compile only; f() runs it
local f, err = fizzle.loadstring('print("hi");', "hi.fz")
local lua, err = fizzle.compile(source)           -- generated Lua source text
local modules, err = fizzle.compilefile("main.fz")  -- { {name, lua, source, map}, ... }, entry first
local ok, msg = fizzle.check("main.fz")           -- type check only

fizzle.install()                                  -- require("Foo") now also finds Foo.fz
```

Errors come back Lua-style, as `nil` plus a message with one `file:line:col: message` line
per problem. `dofile` raises the error instead.

| Setting | Default | Description |
|---|---|---|
| `fizzle.typecheck` | `true` | Run the type checker before compiling. |
| `fizzle.path` | `"./?.fz"` | Where the `install()` loader looks; `;`-separated patterns. |
| `fizzle.onwarning` | prints to stderr | `function(message)` called for each warning; `nil` ignores them. |
| `fizzle.setreader(fn)` | `io.open` | `fn(path)` returns a file's contents or `nil`, e.g. for a game's virtual file system. |
| `fizzle.seturlroot(root, dir)` | none | Makes a URL root such as `"app://"` stand for the folder `dir` in `#import` paths. |
| `fizzle.runtime` | | The runtime table compiled code uses. |

**Run-time errors point at fizzle lines.** The generated Lua keeps every statement on
the same line number as in the `.fz` file, and each module is named after its file. So
errors and tracebacks read `Main.fz:12: attempt to index a nil value` with no translation
step, including in debuggers and inside your own `pcall`.

---

## fizzle in Sunaba

Sunaba runs apps written in fizzle. A project with `"language": "fizzle"` (Studio's
"Blank - fizzle" template) keeps its `.fz` files in its assets folder and names the main
one in `luabin`:

```json
{ "language": "fizzle", "luabin": "Main.fz", "rootUrl": "app://", "type": "executable", ... }
```

```
var App := require("sunaba.App");

class Main extends App {
	func init() {
		print("Hello, World!");
	}
}

new Main();
```

Gamepak type checks the app when it builds it (when Gamepak is built with `--library
fizzle`, as Studio is): errors fail the build and appear in Studio's Problems list. It
packs the `.fz` files as they are, with `"runtime": "fizzle"` in the header. When
the app starts, the fizzle runtime (`libraries/fizzle.slib`, built from the `fizzle`
project in Sunaba's repository, which uses this library) compiles it and runs it in
Sunaba's script environment, the one Lua apps get: `require("sunaba.…")` gives Sunaba's
classes, and classes extending them are made with Sunaba's `class` function, so the engine
treats them as its own. Type errors are shown before the app starts; runtime errors
name `Main.fz` and its line numbers. Studio's code editor checks `.fz` files as you type
and offers completion, including the members and types of Sunaba's classes
(`this.rootNode.` lists Node's members).

Under Sunaba's debugger, the runtime loads each module under the path of its `.fz` file and
announces it with its source map first, so breakpoints, stepping and the call stack work in
the `.fz` files. Gamepak writes the maps into the compiled app it packs (`Main.fz.lua`).

Building `fizzle.slib` needs this library registered with haxelib:
`haxelib dev fizzle <path to this folder>`.

---

## How it compiles

Each `.fz` file becomes one Lua module, required as `require("ModuleName")`.

| fizzle | Lua |
|---|---|
| foreign classes | nothing; uses are `require("module")` (with `@require`) or the global of the class's name |
| classes | metatables created by `__fz.class(name, super)`, constructor `__init`, instances via `Class.new(...)`; a class with a Lua ancestor uses `__fz.extend(name, base)` instead (Haxe's layout: `prototype`, `super`, `new`) |
| namespaces | global tables (`Geometry.Point`) |
| `Array<T>` | tables indexed from 0 with a `length` field |
| `Dictionary<K, V>` | plain tables; methods live in the runtime |
| `continue` | a `repeat ... until true` wrapper inside the loop |
| `try` / `catch` / `finally` | `pcall` around the body and the catch clauses; `throw x` raises `x` with `error(x, 0)`, and catch turns Lua's own error strings into `RuntimeError` |
| `#import` | `require` of the imported module |
| anonymous functions | Lua closures (`function(...) ... end`), on the same lines as in the source |
| `obj.method` not called | `__fz.bind(obj, "method")`, a closure calling the method on `obj` |
| getters and setters | methods `get_x` and `set_x`; reading `o.x` calls `o:get_x()`. On objects not known to be fizzle classes, `__fz.get` / `__fz.set` call them when they exist |
| declared operators | the method marked `@op`, or one named after the operator and its operand types (`__op_add_Vec`), called directly; metamethods find them for operands of type `Any`. A foreign class's are Lua's operators |
| `a + b` on strings | `..` with `tostring` conversion as needed |

Every statement goes on the Lua line with the same number as its line in the `.fz` file, so
Lua's errors and tracebacks point at the right line, and the source map (`LuaOutput.map`) is
one line to one line. Top-level items are wrapped in functions on their own lines, which a
dispatcher after the file's code runs in order.

Names that are Lua keywords (`end`, `local`, ...) are renamed automatically. The runtime is
the `fizzle_runtime` module, which `-o` writes next to the output and bundles embed.

---

## Repository layout and tests

```
api/fizzle/          Lexer, Parser, Ast, Printer
api/fizzle/sema/     Project (files, symbols, imports), TypeChecker
api/fizzle/lua/      LuaTranspiler, LuaGen, runtime.lua, LuaCore + fizzle_api.lua (Lua build)
cli/                   FizzleLua.hx, FizzleCheck.hx, fz.lua
tools/PackLua.hx       packs the Lua build into bin/fizzle.lua
examples/              sample programs
test/                  test runners and test programs
bin/                   build output (fizzle.lua, fz.lua)
```

| Command | Tests |
|---|---|
| `haxe test.hxml examples/*.fz` | Parser: no errors, and printing and reparsing gives the same program |
| `haxe check-test.hxml` | Type checker: `test/check/*.fz` with `// ERR:` / `// WARN:` markers |
| `haxe completion-test.hxml` | Completion and checking of unsaved text (`test/CompletionTest.hx`) |
| `haxe sourcemap-test.hxml` | Source maps: every mapped Lua line points at its own `.fz` line (`test/SourceMapTest.hx`) |
| `haxe lua-test.hxml` | Runs `test/lua/*.fz` and compares with `.expected`, then runs the Lua API tests (`test/lua/api_test.lua`) |

`lua-test.hxml` needs the `LUA` environment variable set to your Lua 5.1 executable, and
`haxe lua-build.hxml` run first for the API tests:

```powershell
$env:LUA = "C:\Program Files (x86)\Lua\5.1\lua.exe"
```
