# moontalk

moontalk is a small, statically typed, class-based scripting language that compiles to
**Lua 5.1**. This repository has its parser, type checker and Lua transpiler, all written in
Haxe. It also has `moontalk.lua`, the same compiler compiled to Lua, so plain Lua can load
and run `.mt` files directly.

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
lua bin/mt.lua hello.mt
```

---

## Contents

- [Getting started](#getting-started)
- [The language](#the-language)
- [Tools](#tools)
- [Using moontalk from Lua](#using-moontalk-from-lua)
- [How it compiles](#how-it-compiles)
- [Repository layout and tests](#repository-layout-and-tests)

---

## Getting started

You need [Lua 5.1](https://www.lua.org) to run programs. Newer Lua versions are untested. To build the
tools or use the Haxe API you also need [Haxe](https://haxe.org) 4.3+.

```powershell
haxe lua-build.hxml
```

That builds `bin/moontalk.lua` (compiler plus runtime, one file) and `bin/mt.lua` (the
command-line runner). After that, Haxe is no longer needed:

```powershell
lua bin/mt.lua examples/Example2.mt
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
  with the file and line, as in `Main.mt:12: attempt to index a nil value`. Values your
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
```

- Functions can be called before they are declared. Functions declared inside other
  functions are local to them.
- A function with a non-`Void` return type must return a value on every path.
- Code after a `return`, `break` or `continue` gets an "Unreachable code" warning.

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
- **Constructors:** a class without a constructor uses its superclass's. A subclass
  constructor must call `super(...)` when the superclass constructor needs arguments.
- **Inheritance:** single inheritance with `extends`. A subclass can be used anywhere its
  superclass is expected.
- **Members are public by default:**
  - `private` members are visible only inside the class.
  - `protected` members are visible in the class and its subclasses.
  - A subclass cannot redeclare a field of its superclass.
- **Static members:** `static` vars and funcs belong to the class itself, as in `Animal.count`.
- **Reserved member names:** `new`, `__init`, `__index`, `__name`, `__super` and
  `__tostring` are used by the generated Lua.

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
#import "./Example.mt"
#import "./Example3.mt"

print(Example.SumClass.add(1, 2));
```

### Built-in functions and methods

| Name | Description |
|---|---|
| `print(a, b, ...)` | Prints values separated by tabs. |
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
  returns `Any`.
- Calls check the number of arguments and their types, and default values count.
- Unknown names get a "did you mean" suggestion when a similar name exists.
- **Errors** include wrong types, missing returns, privacy violations, bad overrides, a
  missing `super(...)` call, `break` or `continue` outside a loop, and catching a type that
  can't be caught.
- **Warnings** include unreachable code, catch clauses that can never run, and unknown
  directives.

Use `Any` to opt out of checking for a value. Use `--no-check` (CLI) or
`moontalk.typecheck = false` (Lua) to skip the checker entirely.

---

## Tools

### `mt` — compile and run (pure Lua)

```
lua bin/mt.lua [options] file.mt [args...]
```

| Option | Description |
|---|---|
| *(none)* | Compile `file.mt` and its `#import`s, then run it. Later arguments go to `Sys.args()`. |
| `-e code` | Run code given on the command line, as in `lua bin/mt.lua -e 'print(1 + 2);'`. |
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
haxe lua.hxml examples/Example2.mt -o out
```

| Option | Description |
|---|---|
| `-o dir` | Write one `.lua` per module, plus `moontalk_runtime.lua` (default `out`). |
| `--bundle file.lua` | Write a single self-contained file instead. |
| `--root dir` | Folder that module names are relative to (default: the first entry's folder). |
| `--force` | Write output even when there are errors. |
| `--no-check` | Skip the type checker. |

**Type check:**

```powershell
haxe check.hxml examples/Example2.mt
```

Accepts `--root dir`. Prints diagnostics and an error/warning count.

**Parse and print (round-trip test):**

```powershell
haxe test.hxml examples/Example.mt
```

### Using the compiler from Haxe

The `api` folder is a haxelib (`moontalk`) with these entry points:

```haxe
import moontalk.Parser;
import moontalk.lua.LuaTranspiler;

final r = Parser.parseString(source, "main.mt");    // { program, errors }

final t = new LuaTranspiler("src");                 // source root
t.addFile("src/main.mt");                           // follows #import
final outputs = t.transpile();                      // [{ module, path, source, lua }]
if (t.errors.length == 0)
	sys.io.File.saveContent("app.lua", LuaTranspiler.bundle(outputs, ["main"]));
```

`moontalk.sema.Project` and `moontalk.sema.TypeChecker` are available on their own for
analysis, and `moontalk.Printer` turns an AST back into source.

---

## Using moontalk from Lua

`bin/moontalk.lua` is one module containing the compiler, type checker and runtime. It needs
no C libraries.

```lua
package.path = "bin/?.lua;" .. package.path
local moontalk = require("moontalk")

moontalk.dofile("main.mt")                          -- compile main.mt and its #imports, run it
local f, err = moontalk.loadfile("main.mt")         -- compile only; f() runs it
local f, err = moontalk.loadstring('print("hi");', "hi.mt")
local lua, err = moontalk.compile(source)           -- generated Lua source text
local modules, err = moontalk.compilefile("main.mt")  -- { {name, lua, source}, ... }, entry first
local ok, msg = moontalk.check("main.mt")           -- type check only

moontalk.install()                                  -- require("Foo") now also finds Foo.mt
```

Errors come back Lua-style, as `nil` plus a message with one `file:line:col: message` line
per problem. `dofile` raises the error instead.

| Setting | Default | Description |
|---|---|---|
| `moontalk.typecheck` | `true` | Run the type checker before compiling. |
| `moontalk.path` | `"./?.mt"` | Where the `install()` loader looks; `;`-separated patterns. |
| `moontalk.onwarning` | prints to stderr | `function(message)` called for each warning; `nil` ignores them. |
| `moontalk.setreader(fn)` | `io.open` | `fn(path)` returns a file's contents or `nil`, e.g. for a game's virtual file system. |
| `moontalk.runtime` | | The runtime table compiled code uses. |

**Run-time errors point at moontalk lines.** The generated Lua keeps every statement on
the same line number as in the `.mt` file, and each module is named after its file. So
errors and tracebacks read `Main.mt:12: attempt to index a nil value` with no translation
step, including in debuggers and inside your own `pcall`.

---

## How it compiles

Each `.mt` file becomes one Lua module, required as `require("ModuleName")`.

| moontalk | Lua |
|---|---|
| classes | metatables created by `__mt.class(name, super)`, constructor `__init`, instances via `Class.new(...)` |
| namespaces | global tables (`Geometry.Point`) |
| `Array<T>` | tables indexed from 0 with a `length` field |
| `Dictionary<K, V>` | plain tables; methods live in the runtime |
| `continue` | a `repeat ... until true` wrapper inside the loop |
| `try` / `catch` / `finally` | `pcall` around the body and the catch clauses; `throw x` raises `x` with `error(x, 0)`, and catch turns Lua's own error strings into `RuntimeError` |
| `#import` | `require` of the imported module |
| `a + b` on strings | `..` with `tostring` conversion as needed |

Names that are Lua keywords (`end`, `local`, ...) are renamed automatically. The runtime is
the `moontalk_runtime` module, which `-o` writes next to the output and bundles embed.

---

## Repository layout and tests

```
api/moontalk/          Lexer, Parser, Ast, Printer
api/moontalk/sema/     Project (files, symbols, imports), TypeChecker
api/moontalk/lua/      LuaTranspiler, LuaGen, runtime.lua, LuaCore + moontalk_api.lua (Lua build)
cli/                   MoontalkLua.hx, MoontalkCheck.hx, mt.lua
tools/PackLua.hx       packs the Lua build into bin/moontalk.lua
examples/              sample programs
test/                  test runners and test programs
bin/                   build output (moontalk.lua, mt.lua)
```

| Command | Tests |
|---|---|
| `haxe test.hxml examples/*.mt` | Parser: no errors, and printing and reparsing gives the same program |
| `haxe check-test.hxml` | Type checker: `test/check/*.mt` with `// ERR:` / `// WARN:` markers |
| `haxe lua-test.hxml` | Runs `test/lua/*.mt` and compares with `.expected`, then runs the Lua API tests (`test/lua/api_test.lua`) |

`lua-test.hxml` needs the `LUA` environment variable set to your Lua 5.1 executable, and
`haxe lua-build.hxml` run first for the API tests:

```powershell
$env:LUA = "C:\Program Files (x86)\Lua\5.1\lua.exe"
```
