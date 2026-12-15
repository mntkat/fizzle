package moontalk.sema;

/**
 * File access for the compiler. Uses `sys` on native targets and `io.open` when the compiler
 * itself runs in Lua. Hosts with their own file system (a game engine, a sandbox) can set
 * `reader` to supply file contents instead.
 */
class FileIO {
	/** If set, used instead of the default: returns a file's contents, or null if it doesn't exist. */
	public static var reader:Null<String->Null<String>> = null;

	public static function read(path:String):Null<String> {
		if (reader != null)
			return reader(path);
		#if (sys && !lua)
		return sys.FileSystem.exists(path) && !sys.FileSystem.isDirectory(path) ? sys.io.File.getContent(path) : null;
		#elseif lua
		return untyped __lua__("(function(p) local f = io.open(p, 'rb') if f == nil then return nil end local s = f:read('*a') f:close() return s end)({0})",
			path);
		#else
		return null;
		#end
	}

	/** Absolute form of `path` where the platform can tell; otherwise just normalized. */
	public static function fullPath(path:String):String {
		#if (sys && !lua)
		if (reader == null && sys.FileSystem.exists(path))
			return Paths.normalize(sys.FileSystem.fullPath(path));
		#end
		return Paths.normalize(path);
	}

	public static function cwd():String {
		#if (sys && !lua)
		return Paths.normalize(Sys.getCwd());
		#else
		return "";
		#end
	}
}
