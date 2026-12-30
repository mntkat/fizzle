-- A class laid out as Haxe lays them out, for Operators.fz.
local Item = { __name__ = "host.Item" }
Item.prototype = { __class__ = Item }
Item.super = function(self) end
Item.new = function() return setmetatable({}, { __index = Item.prototype }) end
package.preload["host.Item"] = function() return Item end

-- A class with Lua metamethods, like Sunaba's native ones.
local Num, meta = {}, {}
meta.__index = Num
local function num(n) return setmetatable({ n = n }, meta) end
local function value(v) return type(v) == "table" and v.n or v end
Num.new = num
function Num:show() return "#" .. self.n end
meta.__add = function(a, b) return num(a.n + b.n) end
meta.__mul = function(a, b) return num(value(a) * value(b)) end
meta.__mod = function(a, b) return num(a.n % b.n) end
meta.__unm = function(a) return num(-a.n) end
meta.__eq = function(a, b) return a.n == b.n end
meta.__lt = function(a, b) return a.n < b.n end
package.preload["host.Num"] = function() return Num end
