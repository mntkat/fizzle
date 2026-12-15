-- Tests bin/moontalk.lua (the compiler running inside Lua). Run from the repository root
-- after `haxe lua-build.hxml`:   lua test/lua/api_test.lua
package.path = "bin/?.lua;" .. package.path
local moontalk = require("moontalk")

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
	local old = moontalk.runtime.print
	-- compiled code calls __mt.print, which is this runtime table's field
	moontalk.runtime.print = function(...)
		local parts = {}
		for i = 1, select("#", ...) do parts[i] = moontalk.runtime.str((select(i, ...))) end
		lines[#lines + 1] = table.concat(parts, "\t")
	end
	local ok, err = pcall(fn)
	moontalk.runtime.print = old
	assert(ok, err)
	return table.concat(lines, "\n")
end

local warnings = {}
moontalk.onwarning = function(msg) warnings[#warnings + 1] = msg end

test("loadstring runs code", function()
	local f = assert(moontalk.loadstring('var x : Int = 6 * 7; print("answer " + x);', "answer.mt"))
	assert(capture(f) == "answer 42")
end)

test("compile returns Lua source", function()
	local lua = assert(moontalk.compile("var greeting := \"hi\";"))
	assert(lua:find("greeting = \"hi\"", 1, true), lua)
end)

test("type errors are returned", function()
	local f, err = moontalk.loadstring('var n : Int = "nope";', "bad.mt")
	assert(f == nil)
	assert(err:find("bad.mt:1:15: Expected Int but found String", 1, true), err)
end)

test("parse errors are returned", function()
	local f, err = moontalk.loadstring("var = ;", "syntax.mt")
	assert(f == nil and err:find("syntax.mt:1:5", 1, true), err)
end)

test("warnings go to onwarning", function()
	warnings = {}
	assert(moontalk.loadstring("func f() : Int { return 1; print(2); }", "warn.mt"))
	assert(#warnings == 1 and warnings[1]:find("Unreachable code", 1, true), warnings[1])
end)

test("typecheck = false skips the checker", function()
	moontalk.typecheck = false
	local f = moontalk.loadstring('var n : Int = "fine without checking";', "lax.mt")
	moontalk.typecheck = true
	assert(f ~= nil)
end)

test("check reports problems", function()
	local ok, msg = moontalk.check("examples/Example2.mt")
	assert(ok and msg == nil, msg)
end)

test("dofile follows #import", function()
	local out = capture(function() moontalk.dofile("examples/Example2.mt") end)
	assert(out:find("Example3.Vector3", 1, true), out)
end)

test("feature test matches expected output", function()
	local f = assert(moontalk.loadfile("test/lua/Features.mt"))
	local expected = assert(io.open("test/lua/Features.expected", "rb")):read("*a"):gsub("\r\n", "\n")
	local out = capture(f)
	assert(out .. "\n" == expected, "output differs:\n" .. out)
end)

test("install lets require find .mt files", function()
	moontalk.path = "test/lua/?.mt"
	moontalk.install()
	package.loaded["Greeter"] = nil
	local out = capture(function() require("Greeter") end)
	assert(out == "Hello from Greeter", out)
end)

test("setreader supplies files", function()
	local files = {
		["virtual/main.mt"] = '#import "./lib.mt"\nprint(Lib.twice(21));',
		["virtual/lib.mt"] = "namespace Lib { func twice(n : Int) : Int { return n * 2; } }",
	}
	moontalk.setreader(function(path) return files[path] end)
	local f, err = moontalk.loadfile("virtual/main.mt")
	moontalk.setreader(nil)
	assert(f, err)
	assert(capture(f) == "42")
end)

test("Sys.args returns the global arg table", function()
	local saved = arg
	arg = { [0] = "prog.mt", "one", "two" }
	local f = assert(moontalk.loadstring('var a := Sys.args();\nprint(a.length + " " + a[0] + " " + a[1]);', "args.mt"))
	local out = capture(f)
	arg = saved
	assert(out == "2 one two", out)
end)

local line_cases = {
	{ "top-level statement", 3, "var a : Any = null;\n\nprint(a.field);" },
	{ "hoisted function", 4, "boom();\nfunc boom() {\n\tvar x : Any = null;\n\tx.go();\n}" },
	{ "class method", 4, "class A {\n\tvar v : Int = 1;\n\tfunc f(o : Any) : Any {\n\t\treturn o.missing.deeper;\n\t}\n}\nnew A().f(null);" },
	{ "field initializer", 2, "class B {\n\tvar bad : Any = 5.oops;\n}\nvar b := new B();" },
	{ "loop with continue", 4, "var xs : Array<Any> = [1, null];\nforeach (var x in xs) {\n\tif (x == 1) continue;\n\tprint(x.y);\n}" },
}
for _, case in ipairs(line_cases) do
	test("error line: " .. case[1], function()
		moontalk.typecheck = false -- these deliberately fail at run time
		local f, err = moontalk.loadstring(case[3], "case.mt")
		moontalk.typecheck = true
		assert(f, err)
		local ok, msg = pcall(f)
		assert(not ok, "expected a run-time error")
		local want = "case.mt:" .. case[2] .. ":"
		assert(msg:find(want, 1, true), "wanted " .. want .. " in: " .. msg)
	end)
end

print(failures == 0 and "all passed" or (failures .. " failed"))
os.exit(failures == 0 and 0 or 1)
