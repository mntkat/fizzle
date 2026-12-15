-- Stand-ins for classes compiled from Haxe, for ForeignClasses.fz, in Haxe's layout:
-- Class.prototype, Class.super (constructor), Class.new, statics on the class.
-- NativeBase and NativeObject are globals (as Sunaba's are); BaseClass is a module.
NativeBase = { __name__ = "NativeBase" }
NativeBase.prototype = { __class__ = NativeBase }
function NativeBase.prototype:getClass() return self.classname end
function NativeBase.prototype:isClass(name) return self.classname == name end
NativeBase.callStatic = function(c, m) return "NativeBase.callStatic " .. c .. "." .. m end

NativeObject = { __name__ = "NativeObject", __super__ = NativeBase }
NativeObject.prototype = setmetatable({ __class__ = NativeObject }, { __index = NativeBase.prototype })
NativeObject.super = function(self, classname, args)
	self.classname = classname
	self.hadArgs = args ~= nil
	self._name = "unnamed"
end
NativeObject.new = function(...) local o = setmetatable({}, { __index = NativeObject.prototype }) NativeObject.super(o, ...) return o end
function NativeObject.prototype:get_name() return self._name end
function NativeObject.prototype:set_name(v) self._name = v return v end
function NativeObject.prototype:get_size() return #self._name end
function NativeObject.prototype:free() print("freed " .. self.classname) end
NativeObject.callStatic = function(c, m) return "NativeObject.callStatic " .. c .. "." .. m end
NativeObject.getService = function(c) return NativeObject.new(c) end
NativeObject.count = 0

local BaseClass = { __name__ = "host.BaseClass" }
BaseClass.prototype = { __class__ = BaseClass }
BaseClass.super = function(self, label) self._label = label end
BaseClass.new = function(...) local o = setmetatable({}, { __index = BaseClass.prototype }) BaseClass.super(o, ...) return o end
function BaseClass.prototype:hello() return "hello from BaseClass" end
function BaseClass.prototype:get_label() return self._label end
package.preload["host.BaseClass"] = function() return BaseClass end
