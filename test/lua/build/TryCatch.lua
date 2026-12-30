-- Bundled by the fizzle Lua transpiler.
local __load = loadstring or load
package.preload["fizzle_runtime"] = assert(__load([[
-- fizzle runtime for Lua 5.1.
-- Code produced by the fizzle Lua transpiler loads it with:
--   local __fz = require("fizzle_runtime")
--
-- Representation of fizzle values in Lua:
--   String, Int, Float, Bool, null  -> Lua string, number, boolean, nil
--   Array<T>                         -> table with elements at 0..length-1 and a `length` field
--   Dictionary<K, V>                 -> plain table of key/value pairs (methods live in __fz.Dictionary
--                                       so they can never clash with keys)
--   class instances                  -> tables whose metatable is the class
--
-- Note: loading this module adds fizzle string methods (toUpper, indexOf, split, ...) to the
-- shared string metatable, so `s:toUpper()` works on every Lua string.

local M = {}

local type, tostring, tonumber, setmetatable, getmetatable, rawget, next, select, error =
	type, tostring, tonumber, setmetatable, getmetatable, rawget, next, select, error
local floor, ceil, fmod = math.floor, math.ceil, math.fmod
local concat = table.concat
local format, sfind, ssub, supper, slower, smatch = string.format, string.find, string.sub, string.upper, string.lower, string.match
local _print = print
local pairs, ipairs, rawequal = pairs, ipairs, rawequal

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

-- Installs the metamethods of the operators `base` declares or inherits (see M.operator).
local function inheritOperators(cls, base)
	local events = base ~= nil and rawget(base, "__events")
	if events then
		for event in pairs(events) do M.overload(cls, event) end
	end
end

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
	inheritOperators(cls, super)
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

--- Lua's own errors (e.g. indexing nil) as seen by fizzle's catch: message is Lua's message,
--- including the "file.fz:line:" it starts with.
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

--------------------------------------------------------------- classes extending Lua/host classes

-- A fizzle class whose superclass is a Lua value (e.g. `var App := require("sunaba.App");`
-- then `class Main extends App`) uses prototype-style classes, the layout Haxe's Lua output uses:
--   cls.prototype        instance methods (instances look them up through it)
--   cls.super(self, ...) the constructor
--   cls.new(...)         creates an instance and runs cls.super on it
-- so such classes can extend classes compiled from Haxe (Sunaba's API) and be used by them.

--- Optional host hook: function(name, base) returning a new prototype-style class. Sunaba sets
--- it to its `class` function, so the engine sees fizzle classes as its own.
M.hostclass = nil

--- Optional host hook: function(value, class) telling whether `value`, a userdata, is an
--- instance of the host's `class`. Without it, `is` is false for the host's native objects.
M.isnative = nil

local function protoOf(c)
	if c == nil then return nil end
	return rawget(c, "prototype") or c
end

--- Creates a prototype-style class named `name` extending `base`.
function M.extend(name, base)
	if M.hostclass ~= nil then
		local cls = M.hostclass(name, base)
		inheritOperators(cls, base)
		return cls
	end
	local cls = { __name__ = name, __super__ = base }
	local proto = { __class__ = cls }
	cls.prototype = proto
	if base ~= nil then
		setmetatable(proto, { __index = protoOf(base) })
	end
	local instanceMeta = { __index = proto, __tostring = function(o) return M.str(o) end }
	cls.super = function(self, ...)
		if base ~= nil then
			local init = rawget(base, "super") or base.__init
			if init ~= nil then init(self, ...) end
		end
	end
	cls.new = function(...)
		local o = setmetatable({}, instanceMeta)
		cls.super(o, ...)
		return o
	end
	inheritOperators(cls, base)
	return cls
end

--- Table holding the instance methods of a class of either kind.
M.proto = protoOf

local function superOf(c)
	local s = rawget(c, "__super__")
	if s == nil then
		local p = rawget(c, "prototype")
		if type(p) == "table" then s = rawget(p, "__super__") end
	end
	return s
end

local function isInt(v) return type(v) == "number" and v == floor(v) and v - v == 0 end
local function isNumber(v) return type(v) == "number" end

local primitiveChecks = {
	String = function(v) return type(v) == "string" end,
	Int = isInt, Long = isInt,
	Float = isNumber, Double = isNumber, Number = isNumber,
	Bool = function(v) return type(v) == "boolean" end,
	Any = function(v) return v ~= nil end,
	Func = function(v) return type(v) == "function" end,
}

--- `v is T`. T is a class table, or the name of a primitive type.
function M.is(v, t)
	if type(t) == "string" then
		local check = primitiveChecks[t]
		return check ~= nil and check(v)
	end
	if type(v) == "userdata" and M.isnative ~= nil then return M.isnative(v, t) == true end
	if type(v) ~= "table" or type(t) ~= "table" then return false end
	if rawget(t, "prototype") ~= nil then
		-- prototype-style class (Haxe's, or a fizzle class extending one)
		local c = v.__class__
		local guard = 0
		while c ~= nil and guard < 100 do
			if c == t then return true end
			c = superOf(c)
			guard = guard + 1
		end
		return false
	end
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
-- Methods are called as __fz.Dictionary.<name>(d, ...).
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
--- `o.name(...)` when the type of `o` was unknown at compile time.
function M.invoke(o, name, ...)
	if getmetatable(o) == Dictionary then return Dictionary[name](o, ...) end
	local f = o[name]
	if f == nil then error("no method '" .. name .. "' on " .. M.str(o), 2) end
	-- a function stored on a class itself (as Haxe compiles statics) takes no `self`
	if type(o) == "table" and rawget(o, "prototype") ~= nil and rawget(o, name) ~= nil then
		return f(...)
	end
	return f(o, ...)
end

---------------------------------------------------------------------------- strings

-- Chains to whatever indexed strings before (normally the `string` table), so a host that
-- already added string methods keeps them.
local stringMeta = getmetatable("")
local oldStringIndex = stringMeta.__index or string
local StringMethods = {}
if type(oldStringIndex) == "function" then
	stringMeta.__index = function(str, k)
		local m = StringMethods[k]
		if m ~= nil then return m end
		return oldStringIndex(str, k)
	end
else
	setmetatable(StringMethods, { __index = oldStringIndex })
	stringMeta.__index = StringMethods
end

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

--- Converts any value to its fizzle string form.
-- A method used as a value (`obj.method`, not called): calls it on obj.
function M.bind(o, name)
	if o == nil then error("cannot take method '" .. name .. "' of null", 2) end
	return function(...) return o[name](o, ...) end
end

-- `o.name` where o is not known to be a fizzle object (a Lua or Haxe object, or a value of
-- unknown type). Haxe compiles a property with a getter to a get_name method, and its field is
-- nil, so the getter is called when there is one. A class table (with a `prototype`) has static
-- getters, called without `self`.
function M.get(o, name, getter)
	if type(o) == "table" then
		local f = o[getter]
		if type(f) == "function" then
			if rawget(o, "prototype") ~= nil and rawget(o, getter) ~= nil then return f() end
			return f(o)
		end
	elseif o == nil then
		error("attempt to index a nil value (reading '" .. name .. "')", 2)
	end
	return o[name]
end

-- `o.name = value`, the same way: through a set_name method when there is one.
function M.set(o, name, setter, value)
	if type(o) == "table" then
		local f = o[setter]
		if type(f) == "function" then
			if rawget(o, "prototype") ~= nil and rawget(o, setter) ~= nil then f(value) else f(o, value) end
			return
		end
	elseif o == nil then
		error("attempt to index a nil value (setting '" .. name .. "')", 2)
	end
	o[name] = value
end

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
function M.mod(a, b)
	if type(a) == "number" and type(b) == "number" then return fmod(a, b) end
	return a % b
end

---------------------------------------------------------------------------- declared operators

-- A class's `operator` members are methods the generated code calls directly when it knows the
-- operand types. For operands of unknown type, Lua's own operators find them through
-- metamethods: one function per event, shared by all classes (Lua compares two objects with
-- __eq, __lt or __le only if both have the same one), which picks the method by the operands.

local symbols = { __add = "+", __sub = "-", __mul = "*", __div = "/", __mod = "%", __unm = "-", __eq = "==", __lt = "<", __le = "<=" }

local function classOf(v)
	if type(v) ~= "table" then return nil end
	local meta = getmetatable(v)
	if meta == nil or meta == Dictionary then return nil end
	if rawget(meta, "__super") ~= nil then return meta end
	return v.__class__
end

-- The class named by an operand type: classes are given as functions, as they may be declared later.
local function accepts(v, t)
	if type(t) == "function" then t = t() end
	if v == nil then return t ~= "Int" and t ~= "Float" and t ~= "Bool" end
	return M.is(v, t)
end

local function findOperator(c, event, static, a, b)
	local guard = 0
	while c ~= nil and guard < 100 do
		local declared = rawget(c, "__operators")
		for _, o in ipairs(declared and declared[event] or {}) do
			if (o.left ~= nil) == static and (not static or accepts(a, o.left)) and (o.right == nil or accepts(b, o.right)) then
				return o, c
			end
		end
		c = rawget(c, "__super") or superOf(c)
		guard = guard + 1
	end
end

--- `a op b` with the operator chosen by the operands' types at run time.
function M.operate(event, a, b)
	local o = findOperator(classOf(a), event, false, a, b)
	if o ~= nil then return a[o.method](a, b) end
	local s, c = findOperator(classOf(b), event, true, a, b)
	if s ~= nil then return c[s.method](a, b) end
	if event == "__eq" then return false end
	error("operator " .. symbols[event] .. " cannot be applied to " .. M.str(a) .. (event == "__unm" and "" or " and " .. M.str(b)), 2)
end

local metamethods = {}
for event in pairs(symbols) do
	metamethods[event] = function(a, b) return M.operate(event, a, b) end
end

--- Makes Lua's operator for `event` work on instances of `cls`.
function M.overload(cls, event)
	local events = rawget(cls, "__events")
	if events == nil then
		events = {}
		cls.__events = events
		if rawget(cls, "prototype") ~= nil and cls.new ~= nil then
			-- instances have a metatable made by the host
			local new = cls.new
			cls.new = function(...)
				local o = new(...)
				local meta = getmetatable(o)
				if type(meta) == "table" then
					for e in pairs(events) do
						if rawget(meta, e) == nil then meta[e] = metamethods[e] end
					end
				end
				return o
			end
		end
	end
	events[event] = true
	if rawget(cls, "prototype") == nil then cls[event] = metamethods[event] end
end

--- Declares an operator of `cls`: `method` implements it for a right operand of type `right`
--- (nil for a prefix operator) and, for a static operator, a left operand of type `left`.
function M.operator(cls, event, method, right, left)
	local declared = rawget(cls, "__operators")
	if declared == nil then
		declared = {}
		cls.__operators = declared
	end
	declared[event] = declared[event] or {}
	declared[event][#declared[event] + 1] = { method = method, right = right, left = left }
	M.overload(cls, event)
end

--- `a == b` where a's class declares `operator ==` as `method`. It is only asked about two
--- different objects.
function M.eq(a, b, method)
	if rawequal(a, b) then return true end
	if a == nil or (type(b) ~= "table" and type(b) ~= "userdata") or b[method] == nil then return false end
	return a[method](a, b)
end

--- `a > b` and `a >= b`: b's operator < or <=, with a evaluated first.
function M.swapped(a, b, method)
	return b[method](b, a)
end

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
]], "@fizzle_runtime.lua"))
package.preload["TryCatch"] = assert(__load([[
local __fz = require("fizzle_runtime") local __def = {}

__def[1] = function() AppError = __fz.class("AppError")

	function AppError:__init(m)
		self.message = m end

	function AppError:toString()
		return "AppError: " .. self.message end end



__def[2] = function() NotFound = __fz.class("NotFound", AppError)
	function NotFound:__init(what)
		AppError.__init(self, what .. " not found") end end




__def[6] = function() do local __s, __k, __v = pcall(function()
		__fz.print("before")
		__fz.throw("boom") end)
	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) do local e = __e
			__fz.print("caught " .. __fz.str(e)) end end, __k) end if not __s then error(__k, 0) end end end



__def[3] = function() function find(key)
		if key == "x" then __fz.throw(NotFound.new(key)) end
		if key == "y" then __fz.throw(AppError.new("bad key")) end
		if key == "z" then __fz.throw(42) end
		return "value of " .. key end end


__def[7] = function() for _, k in __fz.iter(__fz.array({[0] = "a", "x", "y", "z"}, 4)) do
		do local __s, __k, __v = pcall(function()
			__fz.print(find(k)) end)
		if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, NotFound) then local e = __e
				__fz.print("missing: " .. e.message)
			elseif __fz.is(__e, AppError) then local e = __e
				__fz.print("app error: " .. __fz.str(e))
			else local e = __e
				__fz.print("other: " .. __fz.str(e)) end end, __k) end if not __s then error(__k, 0) end end end end




__def[8] = function() nothing = nil end
__def[9] = function() do local __s, __k, __v = pcall(function()
		__fz.print(__fz.get(nothing, "field", "get_field")) end)
	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, "String") then local e = __e
			__fz.print("wrong: runtime errors are not Strings")
		elseif __fz.is(__e, __fz.Error) then local e = __e
			__fz.print("runtime error caught: " .. __fz.str(__fz.is(e, __fz.RuntimeError)) .. " " .. __fz.str(e.message:contains("TryCatch.fz:50: attempt to index"))) else error(__raw, 0) end end, __k) end if not __s then error(__k, 0) end end end

__def[10] = function() do local __s, __k, __v = pcall(function()
		do local __s, __k, __v = pcall(function()
			local n = __fz.get(nothing, "count", "get_count") end)
		if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, AppError) then local e = __e
				__fz.print("wrong clause") else error(__raw, 0) end end, __k) end if not __s then error(__k, 0) end end end)

	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, __fz.RuntimeError) then local e = __e
			__fz.print("unmatched runtime error reaches the outer try") else error(__raw, 0) end end, __k) end if not __s then error(__k, 0) end end end

__def[11] = function() do local __s, __k, __v = pcall(function()
		__fz.print(__fz.get(nothing, "field", "get_field")) end)
	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) do local e = __e
			__fz.print("catch-all gets an Error: " .. __fz.str(__fz.is(e, __fz.Error))) end end, __k) end if not __s then error(__k, 0) end end end


__def[12] = function() do local __s, __k, __v = pcall(function()
		__fz.throw("plain") end)
	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, __fz.Error) then local e = __e
			__fz.print("wrong")
		elseif __fz.is(__e, "String") then local e = __e
			__fz.print("thrown string: " .. e) else error(__raw, 0) end end, __k) end if not __s then error(__k, 0) end end end



__def[4] = function() function withFinally(mode)
		do local __s, __k, __v = pcall(function()
			if mode == 0 then return 1, "returned" end
			if mode == 1 then __fz.throw("thrown") end end)
		if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, "String") then local e = __e
				return 1, "caught " .. e else error(__raw, 0) end end, __k) end

			__fz.print("  finally for mode " .. mode) if not __s then error(__k, 0) end if __k == 1 then return __v end end

		return "fell through" end end

__def[13] = function() __fz.print(withFinally(0)) end
__def[14] = function() __fz.print(withFinally(1)) end
__def[15] = function() __fz.print(withFinally(2)) end


__def[16] = function() do local __s, __k, __v = pcall(function()
		do local __s, __k, __v = pcall(function()
			__fz.throw(AppError.new("inner")) end)

			__fz.print("inner finally") if not __s then error(__k, 0) end end end)

	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, AppError) then local e = __e
			__fz.print("outer caught " .. e.message) else error(__raw, 0) end end, __k) end if not __s then error(__k, 0) end end end



__def[17] = function() do local __s, __k, __v = pcall(function()
		do local __s, __k, __v = pcall(function()
			__fz.throw("just a string") end)
		if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, AppError) then local e = __e
				__fz.print("wrong clause") else error(__raw, 0) end end, __k) end if not __s then error(__k, 0) end end end)

	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) if __fz.is(__e, "String") then local e = __e
			__fz.print("rethrown: " .. e) else error(__raw, 0) end end, __k) end if not __s then error(__k, 0) end end end



__def[18] = function() do local __s, __k, __v = pcall(function()
		do local __s, __k, __v = pcall(function()
			__fz.throw("first") end)
		if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) do local e = __e
				__fz.throw("second after " .. __fz.str(e)) end end, __k) end if not __s then error(__k, 0) end end end)

	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) do local e = __e
			__fz.print(e) end end, __k) end if not __s then error(__k, 0) end end end



__def[19] = function() seen = __fz.array({}, 0) end
__def[20] = function() do local i = 0 while i < 10 do local __brk1 = false repeat
				do local __s, __k, __v = pcall(function()
					if i == 1 then return 3 end
					if i == 4 then return 2 end
					seen:append(i) end)

					seen:append(-i) if not __s then error(__k, 0) end if __k == 2 then __brk1 = true break elseif __k == 3 then break end end until true if __brk1 then break end i = i + 1 end end end


__def[21] = function() __fz.print(seen) end


__def[5] = function() function firstEven(xs)
		for _, x in __fz.iter(xs) do
			do local __s, __k, __v = pcall(function()
				do local __s, __k, __v = pcall(function()
					if __fz.mod(x, 2) == 0 then return 1, x end end)
				if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) do local e = __e
						__fz.print("no") end end, __k) end if not __s then error(__k, 0) end if __k == 1 then return 1, __v end end end)


				__fz.print("  checked " .. x) if not __s then error(__k, 0) end if __k == 1 then return __v end end end


		return -1 end end

__def[22] = function() __fz.print(firstEven(__fz.array({[0] = 3, 5, 6, 7}, 4))) end


__def[23] = function() counter = 0 end
__def[24] = function() do local __s, __k, __v = pcall(function()
		counter = counter + 5 end)
	if not __s then __s, __k, __v = pcall(function(__raw) local __e = __fz.caught(__raw) do local e = __e end end, __k) end if not __s then error(__k, 0) end end end

__def[25] = function() __fz.print("counter " .. counter) end
for __i = 1, 25 do local __stop, __value = __def[__i]() if __stop then return __value end end
-- Generated by fizzle from TryCatch.fz. Do not edit.
]], "@TryCatch.fz"))
local __ok, __err = xpcall(function()
	require("TryCatch")
end, function(e) if type(e) ~= "string" then e = tostring(e) end return debug.traceback(e, 2) end)
if not __ok then error(__err, 0) end
