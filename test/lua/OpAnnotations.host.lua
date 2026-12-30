-- A class with plain methods and no metamethods, for OpAnnotations.fz.
local Num = {}
Num.__index = Num
function Num.new(n) return setmetatable({ n = n }, Num) end
function Num:plus(o) return Num.new(self.n + o.n) end
function Num:same(o) return self.n == o.n end
function Num:show() return "#" .. self.n end
package.preload["host.Num"] = function() return Num end
