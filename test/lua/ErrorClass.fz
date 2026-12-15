// the built-in Error class
class NotFound extends Error {
	public var key : String;
	constructor(k : String) {
		super(k + " not found");
		key = k;
	}
}
class Timeout extends Error { }

try { throw new Error("plain"); } catch (e : Error) { print(e.message + " | " + e); }
try { throw new NotFound("moon"); } catch (e : Error) { print(e.message + " | " + e + " | " + (e is NotFound)); }
try { throw new Timeout(); } catch (e : Timeout) { print("[" + e.message + "] " + e); }
try { throw new Std.Error("qualified"); } catch (e : NotFound) { print("wrong"); } catch (e) { print(e); }
var err : Error = new NotFound("k");
print(err.message, err is Error);
