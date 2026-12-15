-- Stand-in for a Haxe class with properties, for Properties.fz. Haxe compiles
-- `public var label(get, set):String` to get_label/set_label methods and leaves the field nil,
-- and a static property to functions on the class table, called without self.
local Widget = { __name__ = "sunaba.Widget" }
Widget.prototype = { __class__ = Widget }
local WidgetMeta = { __index = Widget.prototype }
Widget.super = function(self) self._label = "widget"; self.plain = 1 end
Widget.new = function(...) local o = setmetatable({}, WidgetMeta) Widget.super(o, ...) return o end
function Widget.prototype:get_label() return "<" .. self._label .. ">" end
function Widget.prototype:set_label(v) self._label = string.upper(v) end
function Widget.prototype:get_parent() return Widget.new() end
local current
Widget.get_current = function() return current end
Widget.set_current = function(w) current = w end
Widget.get_made = function() return 7 end   -- a static getter with no field behind it
package.preload["sunaba.Widget"] = function() return Widget end
