// try/catch/finally and throw

class AppError {
	public var message : String;
	constructor(m : String) {
		message = m;
	}
	func toString() : String {
		return "AppError: " + message;
	}
}

class NotFound extends AppError {
	constructor(what : String) {
		super(what + " not found");
	}
}

// catching a thrown string
try {
	print("before");
	throw "boom";
} catch (e) {
	print("caught " + e);
}

// typed catch clauses are tried in order; subclasses match their superclass
func find(key : String) : String {
	if (key == "x") throw new NotFound(key);
	if (key == "y") throw new AppError("bad key");
	if (key == "z") throw 42;
	return "value of " + key;
}

foreach (var k in ["a", "x", "y", "z"]) {
	try {
		print(find(k));
	} catch (e : NotFound) {
		print("missing: " + e.message);
	} catch (e : AppError) {
		print("app error: " + e);
	} catch (e : Any) {
		print("other: " + e);
	}
}

// Lua runtime errors are caught as RuntimeError, a subclass of Error
var nothing : Any = null;
try {
	print(nothing.field);
} catch (e : String) {
	print("wrong: runtime errors are not Strings");
} catch (e : Error) {
	print("runtime error caught: " + (e is RuntimeError) + " " + e.message.contains("TryCatch.mt:50: attempt to index"));
}
try {
	try {
		var n : Int = nothing.count;
	} catch (e : AppError) {
		print("wrong clause");
	}
} catch (e : RuntimeError) {
	print("unmatched runtime error reaches the outer try");
}
try {
	print(nothing.field);
} catch (e) {
	print("catch-all gets an Error: " + (e is Error));
}
// a thrown string is still a String
try {
	throw "plain";
} catch (e : Error) {
	print("wrong");
} catch (e : String) {
	print("thrown string: " + e);
}

// finally runs on every path
func withFinally(mode : Int) : String {
	try {
		if (mode == 0) return "returned";
		if (mode == 1) throw "thrown";
	} catch (e : String) {
		return "caught " + e;
	} finally {
		print("  finally for mode " + mode);
	}
	return "fell through";
}
print(withFinally(0));
print(withFinally(1));
print(withFinally(2));

// an uncaught error passes through finally and on to the outer try
try {
	try {
		throw new AppError("inner");
	} finally {
		print("inner finally");
	}
} catch (e : AppError) {
	print("outer caught " + e.message);
}

// a catch clause that doesn't match rethrows
try {
	try {
		throw "just a string";
	} catch (e : AppError) {
		print("wrong clause");
	}
} catch (e : String) {
	print("rethrown: " + e);
}

// rethrow from catch
try {
	try {
		throw "first";
	} catch (e) {
		throw "second after " + e;
	}
} catch (e) {
	print(e);
}

// break and continue inside try
var seen : Array<Int> = [];
for (var i : Int = 0; i < 10; i++) {
	try {
		if (i == 1) continue;
		if (i == 4) break;
		seen.append(i);
	} finally {
		seen.append(-i);
	}
}
print(seen);

// return from nested try inside a loop
func firstEven(xs : Array<Int>) : Int {
	foreach (var x in xs) {
		try {
			try {
				if (x % 2 == 0) return x;
			} catch (e) {
				print("no");
			}
		} finally {
			print("  checked " + x);
		}
	}
	return -1;
}
print(firstEven([3, 5, 6, 7]));

// locals from the enclosing scope can be changed inside try
var counter : Int = 0;
try {
	counter += 5;
} catch (e) {
}
print("counter " + counter);
