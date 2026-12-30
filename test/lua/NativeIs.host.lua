-- Classes whose objects are userdata, as a C++ host's are, and the host's isnative hook.
local classes = setmetatable({}, { __mode = "k" })
local function define(name)
	local cls = {}
	cls.new = function(x)
		local o = newproxy(true)
		getmetatable(o).__index = { getX = function() return x end }
		classes[o] = cls
		return o
	end
	package.preload[name] = function()
		require("fizzle_runtime").isnative = function(v, c) return classes[v] == c end
		return cls
	end
end
define("host.Vector")
define("host.Color")
