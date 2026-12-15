package fizzle.lua;

/** The Lua runtime library (runtime.lua), embedded at compile time. */
class LuaRuntime {
	/** Module name generated code passes to `require`. */
	public static inline final MODULE_NAME = "fizzle_runtime";

	#if !macro
	public static final SOURCE:String = load();
	#end

	static macro function load() {
		final path = haxe.macro.Context.resolvePath("fizzle/lua/runtime.lua");
		haxe.macro.Context.registerModuleDependency(haxe.macro.Context.getLocalModule(), path);
		return macro $v{sys.io.File.getContent(path)};
	}
}
