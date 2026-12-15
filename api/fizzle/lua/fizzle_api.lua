-- fizzle for Lua 5.1: the fizzle compiler and runtime in one module.
--
--   local fizzle = require("fizzle")
--   fizzle.dofile("main.fz")                 -- compile main.fz (and its #imports) and run it
--   local f, err = fizzle.loadfile("main.fz") -- compile without running
--   local f, err = fizzle.loadstring('print("hi");', "hi.fz")
--   local lua, err = fizzle.compile(source)   -- Lua source text
--   local ok, msg = fizzle.check("main.fz")   -- type check only
--   fizzle.install()                          -- require("Foo") now also finds Foo.fz
--
-- Settings (plain fields):
--   fizzle.typecheck = true      run the type checker before compiling
--   fizzle.path = "./?.fz"       where install()'s loader looks for modules
--   fizzle.onwarning = function(message) ... end   called per warning (nil to ignore them)
--
-- Errors are returned Lua-style as nil plus a message with "file:line:col: message" lines.
-- Note: Lua error line numbers refer to the generated Lua, not to the .fz source.

local core = (function(...)
--[[FIZZLE_CORE]]
end)().core

local loadstring = loadstring or load
local runtime_source = core.runtimeSource()

if package.preload["fizzle_runtime"] == nil then
	package.preload["fizzle_runtime"] = function(...)
		return assert(loadstring(runtime_source, "=fizzle_runtime"))(...)
	end
end

local M = {
	version = "0.1.0",
	typecheck = true,
	path = "./?.fz",
	onwarning = function(message)
		io.stderr:write("fizzle: warning: ", message, "\n")
	end,
}

--- Reports warnings; returns the result, or nil plus the errors.
local function finish(result)
	if result.warnings and M.onwarning then
		for line in string.gmatch(result.warnings, "[^\n]+") do
			M.onwarning(line)
		end
	end
	if result.errors then
		return nil, result.errors
	end
	return result
end

--- Registers imported modules in package.preload and returns the entry module as a function.
local function load_modules(result)
	local entry = result.modules[1]
	for i = 2, #result.modules do
		local m = result.modules[i]
		if package.loaded[m.name] == nil then
			local f, err = loadstring(m.lua, "@" .. m.source)
			if not f then
				return nil, err
			end
			package.preload[m.name] = f
		end
	end
	return loadstring(entry.lua, "@" .. entry.source)
end

--- Compiles fizzle source text to Lua source text.
function M.compile(source, name)
	local result, err = finish(core.compileString(source, name or "main.fz", M.typecheck))
	if not result then
		return nil, err
	end
	return result.modules[1].lua
end

--- Compiles source text into a function, like Lua's loadstring.
function M.loadstring(source, name)
	local result, err = finish(core.compileString(source, name or "main.fz", M.typecheck))
	if not result then
		return nil, err
	end
	return load_modules(result)
end

--- Compiles a file (and the files it #imports) into a function, like Lua's loadfile.
function M.loadfile(path)
	local result, err = finish(core.compileFile(path, M.typecheck))
	if not result then
		return nil, err
	end
	return load_modules(result)
end

--- Compiles a file and its #imports. Returns a list of { name, lua, source } (the entry
--- module first), or nil plus the errors.
function M.compilefile(path)
	local result, err = finish(core.compileFile(path, M.typecheck))
	if not result then
		return nil, err
	end
	local modules = {}
	for i = 1, #result.modules do
		local m = result.modules[i]
		modules[i] = { name = m.name, lua = m.lua, source = m.source }
	end
	return modules
end

--- Compiles and runs a file, like Lua's dofile. Raises an error if it does not compile.
function M.dofile(path, ...)
	local f, err = M.loadfile(path)
	if not f then
		error(err, 2)
	end
	return f(...)
end

--- Type checks a file and its #imports. Returns ok, plus the diagnostics text (or nil).
function M.check(path)
	local result = core.checkFile(path)
	local parts = {}
	if result.errors then parts[#parts + 1] = result.errors end
	if result.warnings then parts[#parts + 1] = result.warnings end
	return result.errors == nil, #parts > 0 and table.concat(parts, "\n") or nil
end

--- Uses `fn(path)` (returning the contents or nil) to read files, e.g. for a virtual file
--- system. Call with no argument to go back to io.open.
function M.setreader(fn)
	core.setReader(fn)
end

--- Makes a URL root such as "app://" stand for a folder in #import paths:
--- fizzle.seturlroot("app://", "game/assets"). Call with no folder to remove it.
function M.seturlroot(root, dir)
	core.setUrlRoot(root, dir)
end

local function find_module(name)
	local file = string.gsub(name, "%.", "/")
	local tried = {}
	for pattern in string.gmatch(M.path, "[^;]+") do
		local path = string.gsub(pattern, "%?", file)
		local f = io.open(path, "rb")
		if f then
			f:close()
			return path
		end
		tried[#tried + 1] = "\n\tno file '" .. path .. "'"
	end
	return nil, table.concat(tried)
end

local installed = false

--- Adds a package loader so `require("Name")` finds Name.fz along `fizzle.path`.
function M.install()
	if installed then return end
	installed = true
	local loaders = package.loaders or package.searchers
	table.insert(loaders, 2, function(name)
		local path, tried = find_module(name)
		if not path then
			return tried
		end
		local f, err = M.loadfile(path)
		if not f then
			error(err, 0)
		end
		return f
	end)
end

--- Lua source of the runtime library, as loaded into package.preload["fizzle_runtime"].
M.runtimesource = runtime_source

--- The runtime library used by compiled code.
M.runtime = require("fizzle_runtime")

return M
