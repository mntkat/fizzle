-- Tests bin/fizzle.lua (the compiler running inside Lua). Run from the repository root
-- after `haxe lua-build.hxml`:   lua test/lua/api_test.lua
package.path = "bin/?.lua;" .. package.path
local fizzle = require("fizzle")

local failures = 0
local function test(name, fn)
	local ok, err = pcall(fn)
	if ok then
		print("ok   " .. name)
	else
		failures = failures + 1
		print("FAIL " .. name .. ": " .. tostring(err))
	end
end

local function capture(fn)
	local lines = {}
	local old = fizzle.runtime.print
	-- compiled code calls __fz.print, which is this runtime table's field
	fizzle.runtime.print = function(...)
		local parts = {}
		for i = 1, select("#", ...) do parts[i] = fizzle.runtime.str((select(i, ...))) end
		lines[#lines + 1] = table.concat(parts, "\t")
	end
	local ok, err = pcall(fn)
	fizzle.runtime.print = old
	assert(ok, err)
	return table.concat(lines, "\n")
end

local warnings = {}
fizzle.onwarning = function(msg) warnings[#warnings + 1] = msg end

test("loadstring runs code", function()
	local f = assert(fizzle.loadstring('var x : Int = 6 * 7; print("answer " + x);', "answer.fz"))
	assert(capture(f) == "answer 42")
end)

test("compile returns Lua source", function()
	local lua = assert(fizzle.compile("var greeting := \"hi\";"))
	assert(lua:find("greeting = \"hi\"", 1, true), lua)
end)

test("type errors are returned", function()
	local f, err = fizzle.loadstring('var n : Int = "nope";', "bad.fz")
	assert(f == nil)
	assert(err:find("bad.fz:1:15: Expected Int but found String", 1, true), err)
end)

test("parse errors are returned", function()
	local f, err = fizzle.loadstring("var = ;", "syntax.fz")
	assert(f == nil and err:find("syntax.fz:1:5", 1, true), err)
end)

test("func is the only function keyword", function()
	local f = assert(fizzle.loadstring("func twice(x : Int) : Int { return x * 2; } var function := twice; print(function(3));"))
	assert(capture(f) == "6")
	for _, source in ipairs({
		"function old() {}",
		"class A { function old() {} }",
		"foreign class A { static function old() : Void; }",
		"var f := function() {};",
	}) do
		assert(fizzle.compile(source) == nil, source)
	end
end)

test("warnings go to onwarning", function()
	warnings = {}
	assert(fizzle.loadstring("func f() : Int { return 1; print(2); }", "warn.fz"))
	assert(#warnings == 1 and warnings[1]:find("Unreachable code", 1, true), warnings[1])
end)

test("typecheck = false skips the checker", function()
	fizzle.typecheck = false
	local f = fizzle.loadstring('var n : Int = "fine without checking";', "lax.fz")
	fizzle.typecheck = true
	assert(f ~= nil)
end)

test("check reports problems", function()
	local ok, msg = fizzle.check("examples/Example2.fz")
	assert(ok and msg == nil, msg)
end)

test("dofile follows #import", function()
	local out = capture(function() fizzle.dofile("examples/Example2.fz") end)
	assert(out:find("Example3.Vector3", 1, true), out)
end)

test("feature test matches expected output", function()
	local f = assert(fizzle.loadfile("test/lua/Features.fz"))
	local expected = assert(io.open("test/lua/Features.expected", "rb")):read("*a"):gsub("\r\n", "\n")
	local out = capture(f)
	assert(out .. "\n" == expected, "output differs:\n" .. out)
end)

test("install lets require find .fz files", function()
	fizzle.path = "test/lua/?.fz"
	fizzle.install()
	package.loaded["Greeter"] = nil
	local out = capture(function() require("Greeter") end)
	assert(out == "Hello from Greeter", out)
end)

test("setreader supplies files", function()
	local files = {
		["virtual/main.fz"] = '#import "./lib.fz"\nprint(Lib.twice(21));',
		["virtual/lib.fz"] = "namespace Lib { func twice(n : Int) : Int { return n * 2; } }",
	}
	fizzle.setreader(function(path) return files[path] end)
	local f, err = fizzle.loadfile("virtual/main.fz")
	fizzle.setreader(nil)
	assert(f, err)
	assert(capture(f) == "42")
end)

test("Sys.args returns the global arg table", function()
	local saved = arg
	arg = { [0] = "prog.fz", "one", "two" }
	local f = assert(fizzle.loadstring('var a := Sys.args();\nprint(a.length + " " + a[0] + " " + a[1]);', "args.fz"))
	local out = capture(f)
	arg = saved
	assert(out == "2 one two", out)
end)

local line_cases = {
	{ "top-level statement", 3, "var a : Any = null;\n\nprint(a.field);" },
	{ "hoisted function", 4, "boom();\nfunc boom() {\n\tvar x : Any = null;\n\tx.go();\n}" },
	{ "class method", 4, "class A {\n\tvar v : Int = 1;\n\tfunc f(o : Any) : Any {\n\t\treturn o.missing.deeper;\n\t}\n}\nnew A().f(null);" },
	{ "field initializer", 2, "class B {\n\tvar bad : Any = 5.oops;\n}\nvar b := new B();" },
	{ "multi-line lambda", 3, "var f := () => {\n\tvar t : Any = null;\n\tprint(t.y);\n};\nf();" },
	{ "lambda starting on a later line", 5, "func run(f : () -> Void) { f(); }\nrun(\n\t() => {\n\t\tvar t : Any = null;\n\t\tprint(t.y);\n\t});" },
	{ "second lambda in a statement", 7, "func run(f : () -> Void, g : () -> Void) { g(); }\nrun(() => {\n\tprint(1);\n}, () => {\n\tprint(2);\n\tvar t : Any = null;\n\tprint(t.y);\n});" },
	{ "statement after a lambda", 5, "var f := () => {\n\tprint(1);\n};\nvar t : Any = null;\nprint(t.y);" },
	{ "loop with continue", 4, "var xs : Array<Any> = [1, null];\nforeach (var x in xs) {\n\tif (x == 1) continue;\n\tprint(x.y);\n}" },
}
for _, case in ipairs(line_cases) do
	test("error line: " .. case[1], function()
		fizzle.typecheck = false -- these deliberately fail at run time
		local f, err = fizzle.loadstring(case[3], "case.fz")
		fizzle.typecheck = true
		assert(f, err)
		local ok, msg = pcall(f)
		assert(not ok, "expected a run-time error")
		local want = "case.fz:" .. case[2] .. ":"
		assert(msg:find(want, 1, true), "wanted " .. want .. " in: " .. msg)
	end)
end

print(failures == 0 and "all passed" or (failures .. " failed"))
os.exit(failures == 0 and 0 or 1)
