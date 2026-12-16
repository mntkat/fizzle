-- A stand-in for a Haxe class with generic methods, for Generics.fz, in Haxe's layout.
-- getComponent<T>(type : Class<T>) : T gets the class table itself, as Haxe code does.
local Entity = { __name__ = "host.Entity" }
Entity.prototype = { __class__ = Entity }
Entity.super = function(self) self.components = {} end
Entity.new = function(...) local o = setmetatable({}, { __index = Entity.prototype }) Entity.super(o, ...) return o end
function Entity.prototype:addComponent(type)
	local c = type.new()
	self.components[#self.components + 1] = c
	return c
end
function Entity.prototype:getComponent(type)
	for _, c in ipairs(self.components) do
		local mt = getmetatable(c)
		local proto = mt and mt.__index
		while proto do
			if proto == type.prototype then return c end
			local pmt = getmetatable(proto)
			proto = pmt and pmt.__index
		end
	end
	return nil
end
Entity.handlers = {}
Entity.registerHandler = function(type, handler) Entity.handlers[type] = handler end
Entity.dispatch = function(msg)
	local h = Entity.handlers[msg.__class__ or getmetatable(msg).__index.__class__]
	if h then h(msg) end
end
package.preload["host.Entity"] = function() return Entity end

local Component = { __name__ = "host.Component" }
Component.prototype = { __class__ = Component }
Component.super = function(self) self._owner = "nobody" end
Component.new = function(...) local o = setmetatable({}, { __index = Component.prototype }) Component.super(o, ...) return o end
function Component.prototype:get_owner() return self._owner end
function Component.prototype:set_owner(v) self._owner = v return v end
package.preload["host.Component"] = function() return Component end
