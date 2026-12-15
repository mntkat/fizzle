#!/usr/bin/env lua
-- mt: compile and run moontalk programs with nothing but Lua 5.1+.
-- Needs moontalk.lua next to this file (both are in bin/ after `haxe lua-build.hxml`).

local usage = [[
usage: lua mt.lua [options] file.mt [args...]

Compiles file.mt (and the files it #imports) and runs it. Arguments after the
file are passed to the program in the global `arg` table, as with lua.

options:
  -e code      run moontalk code given on the command line
  -c, --check  type check only; print diagnostics
  -l, --lua    print the generated Lua instead of running
  -o file      write a self-contained Lua bundle instead of running
  --no-check   skip the type checker
  -q           don't print warnings
  -v           print the version
  -h, --help   show this help]]

local script = arg and arg[0] or "mt.lua"
local dir = script:match("^(.*)[/\\]") or "."
package.path = dir .. "/?.lua;" .. package.path

local ok, moontalk = pcall(require, "moontalk")
if not ok then
	io.stderr:write("mt: cannot load moontalk.lua (looked next to ", script, ")\n", tostring(moontalk), "\n")
	os.exit(1)
end

local function fail(msg)
	io.stderr:write(msg, "\n")
	os.exit(1)
end

-- options stop at the first file name; everything after it belongs to the program
local opts = {}
local file, code
local i = 1
while arg[i] do
	local a = arg[i]
	if a == "-e" then
		i = i + 1
		code = arg[i] or fail("mt: -e needs an argument")
		break
	elseif a == "-c" or a == "--check" then opts.check = true
	elseif a == "-l" or a == "--lua" then opts.lua = true
	elseif a == "-o" then
		i = i + 1
		opts.out = arg[i] or fail("mt: -o needs a file name")
	elseif a == "--no-check" then moontalk.typecheck = false
	elseif a == "-q" then moontalk.onwarning = nil
	elseif a == "-v" or a == "--version" then print("moontalk " .. moontalk.version) os.exit(0)
	elseif a == "-h" or a == "--help" then print(usage) os.exit(0)
	elseif a:sub(1, 1) == "-" and a ~= "-" then fail("mt: unknown option " .. a .. "\n" .. usage)
	else
		file = a
		break
	end
	i = i + 1
end
if not file and not code then
	fail(usage)
end
local first_arg = i

if opts.check then
	if not file then fail("mt: --check needs a file") end
	local passed, msg = moontalk.check(file)
	if msg then io.stderr:write(msg, "\n") end
	os.exit(passed and 0 or 1)
end

if opts.lua or opts.out then
	local modules, err
	if file then
		modules, err = moontalk.compilefile(file)
	else
		local lua
		lua, err = moontalk.compile(code, "(command line)")
		modules = lua and { { name = "main", lua = lua, source = "(command line)" } }
	end
	if not modules then fail(err) end

	local out
	if opts.lua then
		local parts = {}
		for _, m in ipairs(modules) do
			parts[#parts + 1] = "-- " .. m.name .. " (" .. m.source .. ")\n" .. m.lua
		end
		out = table.concat(parts, "\n")
	else
		local parts = {
			"-- Bundled by mt (moontalk " .. moontalk.version .. ").",
			"local __load = loadstring or load",
			string.format("package.preload[%q] = assert(__load(%q, %q))",
				"moontalk_runtime", moontalk.runtimesource, "@moontalk_runtime.lua"),
		}
		for _, m in ipairs(modules) do
			local chunk = "@" .. (m.source:match("[^/\\]+$") or m.source)
			parts[#parts + 1] = string.format("package.preload[%q] = assert(__load(%q, %q))", m.name, m.lua, chunk)
		end
		-- Lua 5.1 can't print a thrown object (e.g. an Error), so uncaught ones are turned into text
		parts[#parts + 1] = string.format("local ok, result = xpcall(function() return require(%q) end,", modules[1].name)
		parts[#parts + 1] = "\tfunction(e) if type(e) ~= \"string\" then e = tostring(e) end return debug.traceback(e, 2) end)"
		parts[#parts + 1] = "if not ok then error(result, 0) end"
		parts[#parts + 1] = "return result"
		out = table.concat(parts, "\n") .. "\n"
	end

	if opts.out then
		local f, ferr = io.open(opts.out, "wb")
		if not f then fail("mt: " .. ferr) end
		f:write(out)
		f:close()
	else
		io.write(out)
	end
	os.exit(0)
end

-- run
local main, err
if file then
	main, err = moontalk.loadfile(file)
else
	main, err = moontalk.loadstring(code, "(command line)")
end
if not main then fail(err) end

local program_arg = { [0] = file or "-e" }
for j = first_arg + 1, #arg do
	program_arg[#program_arg + 1] = arg[j]
end
_G.arg = program_arg

local function traceback(e)
	if type(e) ~= "string" then e = tostring(e) end -- thrown objects, e.g. an Error
	return debug.traceback(e, 2)
end
local results = { xpcall(function() return main(unpack(program_arg)) end, traceback) }
if not results[1] then
	fail(tostring(results[2]))
end
if type(results[2]) == "number" then
	os.exit(results[2])
end
