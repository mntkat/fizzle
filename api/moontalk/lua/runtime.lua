-- moontalk runtime for Lua 5.1.
-- Code produced by the moontalk Lua transpiler loads it with:
--   local __mt = require("moontalk_runtime")
--
-- Representation of moontalk values in Lua:
--   String, Int, Float, Bool, null  -> Lua string, number, boolean, nil
--   Array<T>                         -> table with elements at 0..length-1 and a `length` field
--   Dictionary<K, V>                 -> plain table of key/value pairs (methods live in __mt.Dictionary
--                                       so they can never clash with keys)
--   class instances                  -> tables whose metatable is the class
--
-- Note: loading this module adds moontalk string methods (toUpper, indexOf, split, ...) to the
-- shared string metatable, so `s:toUpper()` works on every Lua string.

local M = {}

local type, tostring, tonumber, setmetatable, getmetatable, rawget, next, select, error =
	type, tostring, tonumber, setmetatable, getmetatable, rawget, next, select, error
local floor, ceil, fmod = math.floor, math.ceil, math.fmod
local concat = table.concat
local format, sfind, ssub, supper, slower, smatch = string.format, string.find, string.sub, string.upper, string.lower, string.match
local _print = print

---------------------------------------------------------------------------- classes

local Object = {}
Object.__index = Object
Object.__name = "Object"
Object.__tostring = function(o) return M.str(o) end
function Object.__init(self) end
function Object.toString(self) return getmetatable(self).__name end
function Object.new(...)
	local o = setmetatable({}, Object)
	o:__init(...)
	return o
end
M.Object = Object

--- Creates a class. Instances look up methods through the class, the class through its superclass.
function M.class(name, super)
	super = super or Object
	local cls = setmetatable({}, { __index = super })
	cls.__index = cls
	cls.__name = name
	cls.__super = super
	cls.__tostring = Object.__tostring -- metamethods are not inherited through __index
	cls.new = function(...)
		local o = setmetatable({}, cls)
		o:__init(...)
		return o
	end
	return cls
end

--- The built-in Error class (declared for the type checker in Project.PRELUDE).
--- toString gives "Name: message", or just "Name" when the message is empty.
local Error = M.class("Error")
function Error.__init(self, message)
	if message == nil then message = "" end
	self.message = message
end
function Error.toString(self)
	local name = getmetatable(self).__name
	if self.message == "" then return name end
	return name .. ": " .. M.str(self.message)
end
M.Error = Error

--- Lua's own errors (e.g. indexing nil) as seen by moontalk's catch: message is Lua's message,
--- including the "file.mt:line:" it starts with.
local RuntimeError = M.class("RuntimeError", Error)
M.RuntimeError = RuntimeError

-- The value last raised by `throw`, to tell a thrown string from a Lua error message.
local lastThrown

--- `throw v`
function M.throw(v)
	lastThrown = v
	error(v, 0)
end

--- What a catch clause sees for error value `e`: thrown values as they are, Lua errors as
--- RuntimeError.
function M.caught(e)
	if type(e) == "string" and e ~= lastThrown then
		return RuntimeError.new(e)
	end
	return e
end

local function isInt(v) return type(v) == "number" and v == floor(v) and v - v == 0 end
local function isNumber(v) return type(v) == "number" end

local primitiveChecks = {
	String = function(v) return type(v) == "string" end,
	Int = isInt, Long = isInt,
	Float = isNumber, Double = isNumber, Number = isNumber,
	Bool = function(v) return type(v) == "boolean" end,
	Any = function(v) return v ~= nil end,
}

--- `v is T`. T is a class table, or the name of a primitive type.
function M.is(v, t)
	if type(t) == "string" then
		local check = primitiveChecks[t]
		return check ~= nil and check(v)
	end
	if type(v) ~= "table" then return false end
	local c = getmetatable(v)
	while c ~= nil do
		if c == t then return true end
		c = rawget(c, "__super")
	end
	return false
end

---------------------------------------------------------------------------- Array

local Array = M.class("Array")
M.Array = Array

function Array.__init(self) self.length = 0 end

--- Wraps a table holding elements at 0..n-1 (as generated for `[a, b, c]`).
function M.array(t, n)
	t.length = n
	return setmetatable(t, Array)
end

function Array.append(self, v)
	local n = self.length
	self[n] = v
	self.length = n + 1
end
Array.push = Array.append

function Array.pop(self)
	local n = self.length
	if n == 0 then return nil end
	n = n - 1
	local v = self[n]
	self[n] = nil
	self.length = n
	return v
end

function Array.insert(self, i, v)
	for j = self.length - 1, i, -1 do self[j + 1] = self[j] end
	self[i] = v
	self.length = self.length + 1
end

function Array.removeAt(self, i)
	local n = self.length
	if i < 0 or i >= n then return nil end
	local v = self[i]
	for j = i, n - 2 do self[j] = self[j + 1] end
	self[n - 1] = nil
	self.length = n - 1
	return v
end

function Array.indexOf(self, v)
	for i = 0, self.length - 1 do
		if self[i] == v then return i end
	end
	return -1
end

function Array.contains(self, v) return Array.indexOf(self, v) >= 0 end

function Array.clear(self)
	for i = 0, self.length - 1 do self[i] = nil end
	self.length = 0
end

function Array.join(self, sep)
	local parts = {}
	for i = 0, self.length - 1 do parts[i + 1] = M.str(self[i]) end
	return concat(parts, sep or ", ")
end

function Array.toString(self) return "[" .. Array.join(self, ", ") .. "]" end

---------------------------------------------------------------------------- Dictionary

-- Not a class: dictionaries have no __index, so `d[k]` and `d.k` only ever see stored entries.
-- Methods are called as __mt.Dictionary.<name>(d, ...).
local Dictionary = { __name = "Dictionary", __super = Object }
Dictionary.__tostring = Object.__tostring
M.Dictionary = Dictionary

function M.dict(t) return setmetatable(t, Dictionary) end
function Dictionary.new() return setmetatable({}, Dictionary) end

function Dictionary.keys(d)
	local a = M.array({}, 0)
	for k in next, d do Array.append(a, k) end
	return a
end

function Dictionary.values(d)
	local a = M.array({}, 0)
	for _, v in next, d do Array.append(a, v) end
	return a
end

function Dictionary.count(d)
	local n = 0
	for _ in next, d do n = n + 1 end
	return n
end

function Dictionary.containsKey(d, k) return rawget(d, k) ~= nil end

function Dictionary.remove(d, k)
	local had = rawget(d, k) ~= nil
	d[k] = nil
	return had
end

function Dictionary.clear(d)
	for k in next, d do d[k] = nil end
end

function Dictionary.toString(d)
	local parts = {}
	for k, v in next, d do parts[#parts + 1] = M.str(k) .. ": " .. M.str(v) end
	return "{" .. concat(parts, ", ") .. "}"
end

--- Method call on a receiver whose type was unknown at compile time.
function M.invoke(o, name, ...)
	if getmetatable(o) == Dictionary then return Dictionary[name](o, ...) end
	local f = o[name]
	if f == nil then error("no method '" .. name .. "' on " .. M.str(o), 2) end
	return f(o, ...)
end

---------------------------------------------------------------------------- strings

local StringMethods = setmetatable({}, { __index = string })
getmetatable("").__index = StringMethods

function StringMethods.toUpper(s) return supper(s) end
function StringMethods.toLower(s) return slower(s) end
function StringMethods.trim(s) return smatch(s, "^%s*(.-)%s*$") end
function StringMethods.toString(s) return s end
function StringMethods.charAt(s, i) return ssub(s, i + 1, i + 1) end
function StringMethods.contains(s, sub) return sfind(s, sub, 1, true) ~= nil end
function StringMethods.startsWith(s, prefix) return ssub(s, 1, #prefix) == prefix end
function StringMethods.endsWith(s, suffix) return suffix == "" or ssub(s, -#suffix) == suffix end

--- 0-based index of `sub`, or -1.
function StringMethods.indexOf(s, sub, from)
	local i = sfind(s, sub, (from or 0) + 1, true)
	return i and i - 1 or -1
end

--- Characters from `first` up to (not including) `last`, 0-based.
function StringMethods.substring(s, first, last)
	return ssub(s, first + 1, last)
end

function StringMethods.split(s, sep)
	local out = M.array({}, 0)
	if sep == "" then
		for i = 1, #s do Array.append(out, ssub(s, i, i)) end
		return out
	end
	local pos = 1
	while true do
		local a, b = sfind(s, sep, pos, true)
		if a == nil then break end
		Array.append(out, ssub(s, pos, a - 1))
		pos = b + 1
	end
	Array.append(out, ssub(s, pos))
	return out
end

function StringMethods.replace(s, from, to)
	if from == "" then return s end
	local parts, pos = {}, 1
	while true do
		local a, b = sfind(s, from, pos, true)
		if a == nil then break end
		parts[#parts + 1] = ssub(s, pos, a - 1)
		parts[#parts + 1] = to
		pos = b + 1
	end
	parts[#parts + 1] = ssub(s, pos)
	return concat(parts)
end

function M.charAt(s, i) return ssub(s, i + 1, i + 1) end

---------------------------------------------------------------------------- operators

--- Converts any value to its moontalk string form.
function M.str(v)
	local t = type(v)
	if t == "string" then return v end
	if t == "nil" then return "null" end
	if t == "boolean" then return v and "true" or "false" end
	if t == "number" then
		if v == floor(v) and v > -1e15 and v < 1e15 then return format("%d", v) end
		return tostring(v)
	end
	if t == "table" then
		local meta = getmetatable(v)
		if meta == Dictionary then return Dictionary.toString(v) end
		if meta ~= nil then
			local f = v.toString
			if f ~= nil then return f(v) end
		end
	end
	return tostring(v)
end

--- `a + b` when the operand types were unknown at compile time.
function M.add(a, b)
	if type(a) == "string" or type(b) == "string" then return M.str(a) .. M.str(b) end
	return a + b
end

--- Integer division, truncating toward zero.
function M.idiv(a, b)
	local q = a / b
	if q >= 0 then return floor(q) end
	return ceil(q)
end

--- `%` with the sign of the dividend, as in C, Java and C#.
M.mod = fmod

--- `x.length`
function M.len(v)
	local t = type(v)
	if t == "string" then return #v end
	if t == "table" then
		if getmetatable(v) == Dictionary then return Dictionary.count(v) end
		return v.length
	end
	error("cannot take the length of " .. M.str(v), 2)
end

--- Iterator for `foreach`: yields (position, item). Arrays and strings yield their items,
--- dictionaries and plain tables yield their keys.
function M.iter(v)
	local t = type(v)
	if t == "table" then
		local meta = getmetatable(v)
		if meta ~= Dictionary and meta ~= nil and v.length ~= nil then
			local i = -1
			return function()
				i = i + 1
				if i < v.length then return i, v[i] end
			end
		end
		local k = nil
		return function()
			k = next(v, k)
			return k, k
		end
	elseif t == "string" then
		local i = 0
		return function()
			i = i + 1
			if i <= #v then return i, ssub(v, i, i) end
		end
	end
	error("cannot iterate over " .. M.str(v), 2)
end

---------------------------------------------------------------------------- Std / Sys

function M.print(...)
	local n = select("#", ...)
	local parts = { ... }
	for i = 1, n do parts[i] = M.str(parts[i]) end
	_print(concat(parts, "\t", 1, n))
end

M.String = M.str

-- Sys.args(): the program's command-line arguments (Lua's global `arg`, from index 1)
function M.args()
	local a = rawget(_G, "arg")
	local out = {}
	local n = 0
	if type(a) == "table" then
		for i = 1, #a do out[n] = tostring(a[i]) n = n + 1 end
	end
	return M.array(out, n)
end

function M.Int(v)
	if type(v) == "string" then v = tonumber(v) end
	if type(v) == "boolean" then return v and 1 or 0 end
	if v == nil then return nil end
	if v >= 0 then return floor(v) end
	return ceil(v)
end

function M.Float(v)
	if type(v) == "string" then return tonumber(v) end
	if type(v) == "boolean" then return v and 1 or 0 end
	return v
end

function M.Bool(v)
	if type(v) == "string" then return v == "true" end
	if type(v) == "number" then return v ~= 0 end
	return v == true
end

return M
