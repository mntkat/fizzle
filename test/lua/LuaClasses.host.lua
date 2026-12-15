-- Stand-in for classes compiled from Haxe (such as Sunaba's API), for LuaClasses.fz:
-- the same layout: Class.prototype, Class.super (constructor), Class.new, statics.
local Node = { __name__ = "sunaba.Node" }
Node.prototype = { __class__ = Node }
local NodeMeta = { __index = Node.prototype }
Node.super = function(self, name) self.name = name or "node"; self.children = 0 end
Node.new = function(...) local o = setmetatable({}, NodeMeta) Node.super(o, ...) return o end
function Node.prototype:addChild(c) self.children = self.children + 1 end
function Node.prototype:describe() return self.name .. " with " .. self.children .. " children" end
function Node.prototype:ready() end
Node.create = function(name) return Node.new(name) end   -- a static
local App = { __name__ = "sunaba.App", __super__ = Node }
App.prototype = setmetatable({ __class__ = App }, { __index = Node.prototype })
App.super = function(self) Node.super(self, "app") self:ready() end
App.new = function(...) local o = setmetatable({}, { __index = App.prototype }) App.super(o, ...) return o end
package.preload["sunaba.Node"] = function() return Node end
package.preload["sunaba.App"] = function() return App end
