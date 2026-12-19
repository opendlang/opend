import std.process;
import std.file;

/+
	PACKAGE FETCHING

	opend fetch [--global] [spec]
		spec can be:
			git://thing - requires shell out to git
			http[s]://thing - downloads zip or tarball or whatever
			https://github.com - knows how to adjust the thing
			file:///path - extractors D source from it

	It checks for src/ or source/ for extracting, if present

	UPDATING THE COMPILER

	opend install update
+/

/+
	opend run
	opend test
	opend debug

	--opend-compiler=dmd/ldmd2
	--opend-dev=yes
	--opend-time=yes|no
+/

// rumor has it arm64 for apple can be better than aarch64 but i think they the same

/+
	BUILD OPTIONS
+/


// edit and test by module name instead of by file name

string[] testRunnerBuildArgs(string[] userArgs) {
	auto args = ["-g", "-oftest_runner", "-unittest", "-checkaction=context", "-version=OD_TestRunner", getBundledModulePath("odc.test_runner")];
	args ~= userArgs;
	return args;
}

__gshared string preferredCompiler;
__gshared bool devCompiler;
__gshared bool timeBuilds;

int main(string[] args) {
	// maybe override the normal config files
	// --opend-config-file
	// --opend-project-file
	try {
		import std.algorithm;
		string[] buildSpecificArgs;
		string[] otherOpendArgs;
		string[] allOtherArgs;
		foreach(arg; args) {
			if(arg.startsWith("--opend-to-build="))
				buildSpecificArgs ~= arg["--opend-to-build=".length .. $];
			else
			if(arg.startsWith("--opend-"))
				otherOpendArgs ~= arg["--opend-".length .. $];
			else
				allOtherArgs ~= arg;
		}
		foreach(arg; otherOpendArgs) {
			import std.string;
			auto equal = arg.indexOf("=");
			if(equal == -1)
				throw new Exception("opend arg without param: " ~ arg);
			auto name = arg[0 .. equal];
			auto value = arg[equal + 1 .. $];

			switch(name) {
				case "compiler":
					preferredCompiler = value;
				break;
				case "dev":
					devCompiler = true;
				break;
				case "time":
					timeBuilds = value == "yes";
				break;
				default:
					throw new Exception("unknown opend arg: " ~ name);
			}
		}


		if(allOtherArgs.length == 0) {
			return 1; // should never happen...
		} if(allOtherArgs.length == 1) {
			return Commands.run(null, buildSpecificArgs);
		} else switch(auto a = allOtherArgs[1]) {
			foreach(memberName; __traits(allMembers, Commands))
			static if(__traits(getProtection, __traits(getMember, Commands, memberName)) == "public")
				case memberName.trimLeadingUnderscore: {
					string[] argsToSend = allOtherArgs[2 .. $];
					if(a == "build" || a == "test" || a == "publish" || a == "testOnly" || a == "check" || a == "run")
						argsToSend = allOtherArgs[2 .. $];
					return __traits(getMember, Commands, memberName)(argsToSend, buildSpecificArgs);
				}
			case "-h", "--help":
				Commands.help(null, null);
				return 0;
			default:
				return Commands.build(allOtherArgs[1 .. $], buildSpecificArgs);
		}
	} catch (Throwable e) {
		import std.stdio;
		stderr.writeln(e.msg);
		return 1;
	}
}

int checkForCrash(int code, string program) {
	import std.stdio;
	version(Posix) {
		if(code < 0) {
			writeln(program, " killed by signal ", -code);
		}
	}
	version(Windows) {
		if(code > 255) {
			writefln(program, " exited with code %08x", code);
		}
	}
	return code;
}

struct Commands {
	static:

	/// Displays this information
	int help(string[] args, string[] extraBuildArgs) {
		import std.stdio, std.string;

		writeln("`opend [--opend-args...] command_or_filename [args...]`");

		writeln("Where opend-args include:");
		writeln("\t--opend-compiler=ldmd2     prefer the ldc-based compiler in all cases");
		writeln("\t--opend-to-build=flag      passes the given flag to the compiler when building");
		writeln("\t--opend-dev=yes            assumes opend source dev directory layout");

		writeln("And commands include:");

		foreach(memberName; __traits(allMembers, Commands))
		static if(__traits(getProtection, __traits(getMember, Commands, memberName)) == "public")
			static if(memberName != "sendToCompilerDriver")
				writefln("%9s\t%s", memberName.trimLeadingUnderscore, strip(__traits(docComment, __traits(getMember, Commands, memberName))));

		writefln("%9s\t%s", "anyfile.d", "Compiles the given file");
		return 0;
	}

	/// Does a debug build and immediately runs the program
	int run(string[] args, string[] extraBuildArgs) {
		import std.stdio, std.string;
		if(args.length == 0) {
			help(null, null);
			return 1;
		}

		args = extraBuildArgs ~ args;

		auto oe = getOutputExecutable(args);

		if(auto err = build(oe.buildArgs, null))
			return err;

		return spawnProcess([oe.exe] ~ oe.args, [
			"LD_LIBRARY_PATH": getRuntimeLibPath()
		]).wait.checkForCrash("generated program");
	}

	/// Builds the code and runs its unittests
	int test(string[] args, string[] extraBuildArgs) {
		// Check if user wants advanced test runner features
		if(args.length > 0) {
			switch(args[0]) {
				case "list":
					return testList(args[1..$]);
				case "filter":
					return testFilter(args[1..$]);
				case "run":
					return testRun(args[1..$]);
				case "--help", "-h":
					// Delegate to test runner's help system to avoid duplication
					auto oe = getOutputExecutable(testRunnerBuildArgs([]));

					if(auto err = build(oe.buildArgs, extraBuildArgs))
						return err;

					return spawnProcess([oe.exe, "help"], [
						"LD_LIBRARY_PATH": getRuntimeLibPath()
					]).wait.checkForCrash("test runner");
				case "help":
					// Also handle "opend test help"
					goto case "--help";
				default:
					// Fall through to normal test execution
					break;
			}
		}

		// Original test behavior - run all tests
		return run(["-g", "-unittest", "-main", "-checkaction=context"] ~ extraBuildArgs ~ args, null);
	}

	private int testList(string[] args) {
		// Build executable with test runner embedded (no -main since test_runner.d has its own)
		auto oe = getOutputExecutable(testRunnerBuildArgs(args));

		if(auto err = build(oe.buildArgs, null))
			return err;

		return spawnProcess([oe.exe, "list"] ~ oe.args, [
			"LD_LIBRARY_PATH": getRuntimeLibPath()
		]).wait.checkForCrash("test runner");
	}

	private int testFilter(string[] args) {
		if(args.length == 0) {
			import std.stdio;
			stderr.writeln("Error: Please specify a filter pattern.");
			stderr.writeln("Usage: opend test filter <pattern>");
			stderr.writeln("Example: opend test filter \"Math*\"");
			return 1;
		}

		// Build executable with test runner embedded (no -main since test_runner.d has its own)
		auto oe = getOutputExecutable(testRunnerBuildArgs(args[1..$]));

		if(auto err = build(oe.buildArgs, null))
			return err;

		return spawnProcess([oe.exe, "filter", args[0]] ~ oe.args, [
			"LD_LIBRARY_PATH": getRuntimeLibPath()
		]).wait.checkForCrash("test runner");
	}

	private int testRun(string[] args) {
		if(args.length == 0) {
			import std.stdio;
			stderr.writeln("Error: Please specify a test name.");
			stderr.writeln("Usage: opend test run <test_name>");
			return 1;
		}

		// Build executable with test runner embedded (no -main since test_runner.d has its own)
		auto oe = getOutputExecutable(testRunnerBuildArgs(args[1..$]));

		if(auto err = build(oe.buildArgs, null))
			return err;

		return spawnProcess([oe.exe, "run", args[0]] ~ oe.args, [
			"LD_LIBRARY_PATH": getRuntimeLibPath()
		]).wait.checkForCrash("test runner");
	}

	/// Builds the code and runs unittests but only for files explicitly listed, not auto-imported files
	int testOnly(string[] args, string[] extraBuildArgs) {
		return run(["-g", "-unittest=explicit", "-main", "-checkaction=context"] ~ extraBuildArgs ~ args, null);
	}

	/// Performs quick syntax and semantic tests, without performing code generation.
	int check(string[] args, string[] extraBuildArgs) {
		return build(args ~ ["-o-"], extraBuildArgs);
	}

	/// Performs quick syntax and semantic tests, without performing code generation, for Windows, Mac, and Linux at once.
	int crossCheck(string[] args, string[] extraBuildArgs) {
		int ret = 0;
		import std.parallelism;
		foreach(t; parallel(["linux", "mac", "windows"]))
			ret |= build(args ~ ["-o-", "--target=" ~ t], extraBuildArgs);
		return ret;
	}

	/// Does a debug build with the given arguments
	int build(string[] args, string[] extraBuildArgs) {
		// FIXME: support -gnone?
		// FIXME: pull info out of the cache to get the right libs and -i modifiers out
		import core.time;
		auto start = MonoTime.currTime;
		int ret = sendToCompilerDriver(["-g", "-i"] ~ extraBuildArgs ~ args, "dmd");
		if(timeBuilds && ret == 0) {
			// FIXME: ideally would see a breakdown via a split at the beginning of codegen
			// FIXME: would also like to know the peak memory use of the compiler
			import std.stdio;
			stderr.writeln("Build complete in ", (MonoTime.currTime - start).total!"msecs", "ms");
		}
		return ret;
	}

	/// Does an optimized build with the given arguments
	int publish(string[] args, string[] extraBuildArgs) {
		return sendToCompilerDriver(["-i", "-O2"] ~ extraBuildArgs ~ args, "ldmd2");
	}

	private int sendToCompilerDriver(string[] args, string preferredCompiler = null) {
		if(.preferredCompiler !is null)
			preferredCompiler = .preferredCompiler;
		version(OSX) version(AArch64) if(preferredCompiler == "dmd") preferredCompiler = "ldmd2";

		// extract --target
		string[] argsToKeep;
		argsToKeep.reserve(args.length);

		int warnAboutXpack(string which) {
			foreach(arg; args)
				if(arg == "-o-")
					return 0;
			import std.path, std.file;
			if(!std.file.exists(getXpackPath() ~ "opend-latest-" ~ which)) {
				import std.stdio;
				stderr.writeln("Error: the support files for this target is not found.");
				stderr.writeln("Try `opend install " ~ which ~ "` first");
				return 1;
			}
			return 0;
		}

		int processIcon(string filenames) {
			// see hipreme's things for mac: https://github.com/MrcSnm/redub/blob/main/source/redub/extensions/bundle.d
			// and linux is an appimage thing somewhere in rebub too

			// FIXME: error if target is not windows prolly here instead of in the compiler
			// https://devblogs.microsoft.com/oldnewthing/20120720-00/?p=7083
			// gotta create a Windows resource file. this means:
			/+
				1) if it is a png, convert to ico. ico can be used directly. other formats not supported by simplifiying choice
				2) concat this into a .res file (can skip if unnecessary via timestamps or something but it cheap enough tbh. user can aksi use the .res externally directly if they want)
					2a) res file just has a header https://learn.microsoft.com/en-us/windows/win32/menurc/resourceheader
					2b) other resource file features maybe usable later but for now just doing the one,
				3) pass this file to the linker
			+/
			// see also https://tmpvar.com/articles/png2res/

			// for mac see: https://developer.apple.com/library/archive/documentation/CoreFoundation/Conceptual/CFBundles/BundleTypes/BundleTypes.html#//apple_ref/doc/uid/10000123i-CH101-SW16

			import std.string;

			static struct Ico {
				const(ubyte)[] icoBytes;
				ubyte imageWidth;
				ubyte imageHeight;
			}
			Ico[] icos;

			foreach(filename; filenames.split(",")) {
				auto idx = lastIndexOf(filename, ".");
				auto ext = idx == -1 ? null : filename[idx .. $].toLower;

				static import std.file;
				import arsd.png;

				switch(ext) {
					case ".png":
						Ico ico;
						ico.icoBytes = cast(ubyte[]) std.file.read(filename);
						auto hdr = getHeader(readPng(ico.icoBytes));
						if(hdr.width > 256 || hdr.height > 256) {
							import std.stdio;
							stderr.writeln("Error: only files 256x256 or smaller supported as exe icons");
							return 1;
						}
						ico.imageWidth = cast(ubyte) hdr.width;
						ico.imageHeight = cast(ubyte) hdr.height;

						icos ~= ico;
					break;
					default:
						import std.stdio;
						stderr.writeln("Error: only .png files supported for --icon");
						return 1;
				}
			}

			if(icos.length < 1 || icos.length > 255) {
				import std.stdio;
				stderr.writeln("Error: you need to provide a reasonable number of icon variants");
				return 1;
			}

			ubyte[] resBytes;

			static struct ResourceHeader {
				align(1):
				uint dataSize;
				uint headerSize;
				ushort typeFirst;
				ushort typeSecond;
				ushort nameFirst;
				ushort nameSecond;
				uint dataVersion;
				ushort memoryFlags;
				ushort languageId;
				uint Version;
				uint characteristics;
			}
			static assert(ResourceHeader.sizeof == 32);

			// create the .res file header  (id #1, type 0, etc)
			resBytes.length = 32;
			resBytes[0 .. 32] = 0;
			resBytes[4] = 0x20;
			resBytes[0x08] = 0xff;
			resBytes[0x09] = 0xff;
			resBytes[0x0c] = 0xff;
			resBytes[0x0d] = 0xff;

			// add the icon data first
			foreach(ushort icoIdx, ico; icos) {
				ResourceHeader rh;
				rh.dataSize = cast(int) ico.icoBytes.length;
				rh.headerSize = cast(int) ResourceHeader.sizeof;
				rh.typeFirst = 0xffff; // indicating typeSecond is an integer instead of this being a 16 bit string
				rh.typeSecond = 3; // RT_ICON
				rh.nameFirst = 0xffff; // indicate integral
				rh.nameSecond = cast(ushort)(2 + icoIdx); // arbitrary ID number to match what we did above
				rh.dataVersion = 0;
				rh.memoryFlags = 0x1010; // MOVABLE (0x10) | DISCARDABLE (0x1000)
				rh.languageId = 0x0409; // English (United States)
				rh.Version = 0;
				rh.characteristics = 0;

				resBytes ~= cast(ubyte[]) ((&rh)[0 .. 1]);
				resBytes ~= ico.icoBytes;
				while(resBytes.length % 4)
					resBytes ~= 0; // pad to DWORD boundary
			}

			// and the icon group directory must follow the data
			static struct GRPICONDIR {
				align(1):
				ushort idReserved;
				ushort idType;
				ushort idCount;
			}
			static struct GRPICONDIRENTRY {
				align(1):
				ubyte bWidth;
				ubyte bHeight;
				ubyte bColorCount;
				ubyte bReserved;
				ushort wPlanes;
				ushort wBitCount;
				uint dwBytesInRes;
				ushort nId;
			}
			// should be 20 bytes for an icon dir with a single entry, do
			// a GRPICONDIR immediately followed by however many GRPICONDIRENTRYs for it

			GRPICONDIR gid;
			gid.idType = 1; // icon
			gid.idCount = cast(ushort) icos.length;

			ResourceHeader rhDir;
			rhDir.dataSize = cast(int) GRPICONDIR.sizeof + cast(int) GRPICONDIRENTRY.sizeof * gid.idCount;
			rhDir.headerSize = cast(int) ResourceHeader.sizeof;
			rhDir.typeFirst = 0xffff;
			rhDir.typeSecond = 0x0e; // RT_GROUP_ICON
			rhDir.nameFirst = 0xffff;
			rhDir.nameSecond = 1; // want the lowest id number possible, so 1, so it becomes the main exe icon
			rhDir.dataVersion = 0;
			rhDir.memoryFlags = 0x1010; // MOVABLE (0x10) | DISCARDABLE (0x1000)
			rhDir.languageId = 0x0409; // English (United States)
			rhDir.Version = 0;
			rhDir.characteristics = 0;

			GRPICONDIRENTRY[] gides;
			foreach(ushort icoIdx, ico; icos) {
				GRPICONDIRENTRY gide;
				gide.bWidth = ico.imageWidth;
				gide.bHeight = ico.imageHeight;
				gide.wPlanes = 1;
				gide.dwBytesInRes = cast(int) ico.icoBytes.length;
				gide.nId = cast(ushort)(2 + icoIdx); // auto-assign some unused id numbers for each piece of icon data
				gides ~= gide;
			}

			resBytes ~= cast(ubyte[]) ((&rhDir)[0 .. 1]);
			resBytes ~= cast(ubyte[]) ((&gid)[0 .. 1]);
			resBytes ~= cast(ubyte[]) gides[];

			while(resBytes.length % 4)
				resBytes ~= 0; // pad to DWORD boundary

			auto resName = filenames ~ ".res";
			std.file.write(resName, resBytes);
			argsToKeep ~= resName;
			return 0;
		}

		int translateTarget(string target) {
			import std.string;

			string os;
			string platform;
			string cpu;
			string detail;

			string[] moreArgs;

			string implicitTarget;
			version(Windows)
				implicitTarget = "windows";

			string currentTargetOs() {
				return os.length ? os : implicitTarget;
			}

			foreach(part; target.toLower.split("-")) {
				switch(part) {
					case "gui":
						if(currentTargetOs == "windows") {
							moreArgs ~= "-L/subsystem:windows";
							moreArgs ~= "-L/entry:mainCRTStartup";
						}
					break;
					case "windows":
					case "win64":
						cpu = "x86_64";
						os = "windows";
						detail = "msvc";
						if(auto r = warnAboutXpack("xpack-win64"))
							return r;
					break;
					case "mac":
					case "macos":
						if(cpu is null)
							cpu = "x86_64,aarch64";
						os = "apple";
						detail = "darwin";
					break;
					case "ipad":
					case "iphone":
						if(cpu is null)
							cpu = "aarch64,x86_64";
						os = "apple";
						detail = "ios";
					break;
					case "android":
						if(cpu is null)
							cpu = "aarch64,x86_64";
						os = "linux";
						detail = "android";
					break;
					// FIXME: i should add some bsd stuff too
					case "linux":
						if(cpu is null)
							cpu = "x86_64";
						os = "linux";
						detail = "gnu";
					break;
					case "gnu.2.17":
					case "compat":
					case "compatible":
						// pick a glibc that is more likely to be compatible when distributed
						if(auto r = warnAboutXpack("xpack-zig"))
							return r;

						if(cpu is null)
							cpu = "x86_64";
						os = "linux";
						detail = "gnu.2.17";
					break;
					case "arm":
					case "aarch64":
						cpu = "aarch64";
					break;
					case "amd64":
					case "x86_64":
					case "intel":
						cpu = "x86_64";
					break;
					case "rpi":
						// shortcut for raspberry pi: linux-aarch64-gnu.2.17 via zigcc
						if(auto r = warnAboutXpack("xpack-rpi"))
							return r;
						os = "linux";
						cpu = "aarch64";
						detail = "gnu.2.17";
					break;
					case "wasm":
					case "webassembly":
						cpu = "wasm32";
						if(os is null)
							os = "emscripten";
					break;
					case "musl":
						if(cpu is null)
							cpu = "x86_64";
						if(os is null)
							os = "linux";
						detail = "musl";
					break;
					case "emscripten":
						if(auto r = warnAboutXpack("xpack-emscripten"))
							return r;
						os = "emscripten";
						if(cpu is null) cpu = "wasm32";
					break;
					case "wasi":
						detail = "wasi";
						if(cpu is null) cpu = "wasm32";
					break;
					case "none":
						os = "unknown";
						detail = "none";
					break;
					case "x86":
						import std.stdio;
						stderr.writeln("32 bit not supported right now by opend, contact us to ask for it. Try amd64 instead.\n");
						return 1;
					case "win32":
						import std.stdio;
						stderr.writeln("32 bit not supported right now by opend, contact us to ask for it. Try win64 instead.\n");
						return 1;
					default:
						import std.stdio;
						stderr.writeln("Unknown part ", part, " try using -mtriple instead.");
						return 1;
				}
			}

			string triple;
			void addPart(string w) {
				if(w.length) {
					if(triple.length)
						triple ~= "-";
					triple ~= w;
				}
			}

			auto comma = cpu.indexOf(",");
			if(comma != -1)
				cpu = cpu[0 .. comma]; // FIXME: should actually spawn two instances

			addPart(cpu);
			addPart(platform);
			addPart(os);
			addPart(detail);

			argsToKeep ~= "--mtriple=" ~ triple;

			if(moreArgs !is null)
				argsToKeep ~= moreArgs;

			if(preferredCompiler.length == 0 || preferredCompiler == "dmd")
				preferredCompiler = "ldmd2";

			return 0;
		}

		bool nextIsTarget;
		bool verbose;
		import std.algorithm;
		import std.string;
		foreach(arg; args) {
			if(nextIsTarget) {
				nextIsTarget = false;
				if(auto err = translateTarget(arg)) return err;
			} else if(arg == "--target" || arg == "-target") {
				nextIsTarget = true;
			} else if(arg.startsWith("--target=")) {
				if(auto err = translateTarget(arg["--target=".length .. $])) return err;
			} else if(arg.startsWith("--icon=")) {
				if(auto err = processIcon(arg["--icon=".length .. $])) return err;
			} else if(arg.indexOf("-mtriple") != -1) {
				preferredCompiler = "ldmd2";
			} else if(arg == "-v") {
				argsToKeep ~= arg;
				verbose = true;
			} else
				argsToKeep ~= arg;
		}
		args = argsToKeep;

		if(verbose) {
			import std.stdio;
			stderr.writeln(preferredCompiler, " ", args);
		}
		switch(preferredCompiler) {
			case "dmd":
				return dmd(args, null);
			case "ldmd2":
				return ldmd2(args, null);
			case "ldc2":
				return ldc2(args, null);
			default:
				goto case "ldmd2";
		}
	}

	// publish-source which puts the dependencies together?
	// locate-module which spits out the path to a particular module
	// fetch-dependencies
	// needs to keep the whole directory of source but figure out where it is an d put it in the correct place.

	// if i do a server thing i need to be able to migrate it between attached displays

	/// Pre-compiles with the given arguments so future calls to `build` can use the cached library
	version(none)
	int precompile(string[] args, string[] extraBuildArgs) {
		// any modules present in the precompile need to be written to the cache, knowing which output file they went into
		// FIXME
		return 1;
	}

	/// Watches for changes to its source and attempts to automatically recompile and restart the application (if compatible)
	int watch(string[] args, string[] extraBuildArgs) {
		/+
			Want to:
				* start the watch server
				* run the compiler, with it aware of the watch server... -makedeps=filename
				* the compiler tells it every file it read while building
				* on change of those files, the watch server terminates the running program (via SIGTERM on linux, how on Windows? GenerateConsoleCtrlEvent?), recompiles, and restarts
				* additionally, programs can register some other events such as to refresh the browser, reload css, etc.

			EVENTS:
				post file list
		+/

		args = extraBuildArgs ~ args;

		auto oe = getOutputExecutable(args);
		auto depsFile = oe.exe ~ ".deps";

		import arsd.core;

		ExternalProcess runningProgram;
		DirectoryWatcher recompileWatcher;
		bool recompilePending;

		int recompile() {

			if(recompileWatcher) {
				recompileWatcher.dispose();
			}


			if(auto err = build(oe.buildArgs, ["-makedeps=" ~ depsFile])) {
				return err;
			}

			// dmd only put out the makedeps file if it succeeded so at least one build must actually succeed for us to get started
			auto deps = std.file.readText(depsFile);
			import std.string;
			FilePath[] fileList;
			foreach(line; deps.splitLines()) {
				if(line.length > 1 && line[$-1 .. $] == "\\")
					line = line[0 .. $-2];
				if(line.length > 2 && line[0 .. 2] == "  ")
					line = line[2 .. $];
				else
					continue; // the output file here i don't care about and it is the only one not indented

				fileList ~= FilePath(line);
			}
			if(runningProgram) {
				version(Posix) {
					import core.sys.posix.signal;
					kill(runningProgram.pid, SIGTERM);
				} else version(Windows) {
					import core.sys.windows.windows;
					GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, GetProcessId(runningProgram.handle));
					// could also EnumWindows and GetWindowThreadProcessId then like PostMessage WM_CLOSE to them
				}
				//runningProgram.dispose();
			}

			recompilePending = false;
			recompileWatcher = new DirectoryWatcher(fileList, (fn, op) {
				if(recompilePending)
					return;
				recompilePending = true;
				//writeln("recompiling because of: ", fn);
				import core.time;
				// brief pause so if there's other events they will all get consolidated
				auto timer = new UserModeTimer(50.msecs, () { recompile(); }, false);
				//getThisThreadEventLoop.onNextTick(() { recompile(); });
			});

		// when the change event comes in, wait 100ms (just in case several files are being saved by a script) then start the recompile.
		// then at runtime, watch the assets and template directories to auto-refresh the page

			import arsd.process;
			import arsd.shell;
			auto process = new ExternalProcess(
				FilePath(oe.exe),
				toNativeProcessArguments([oe.exe] ~ oe.args)
			);
			runningProgram = process;
			process.overrideStdin = inheritableStdin.duplicate;
			process.overrideStdout = inheritableStdout.duplicate;
			process.overrideStderr = inheritableStderr.duplicate;
			process.setEnvironmentWithModifications([
				"LD_LIBRARY_PATH": getRuntimeLibPath(),
				"OPEND_WATCH": "true", // FIXME?
			]);
			process.oncomplete = (ignored) {
				auto result = process.waitForCompletion();
				checkForCrash(result.status, "generated program");
				// what do we do now?
			};

			process.start();
			return 0;
		}

		if(auto ret = recompile())
			return ret;

		/+
		return spawnProcess([oe.exe] ~ oe.args, [
			"LD_LIBRARY_PATH": getRuntimeLibPath()
		]).wait.checkForCrash("generated program");
		+/

		getThisThreadEventLoop.run();


		// FIXME
		return 1;
	}

	/// Performs a publish build then calls a user-defined deployment on the generated artifact
	version(none)
	int deploy(string[] args, string[] extraBuildArgs) {
		// FIXME
		return 1;
	}

	/// Passes args to the compiler, then opens a debugger to run the generated file. -- ONLY SHELLS TO GDB RIGHT NOW
	int _debug(string[] args, string[] extraBuildArgs) {
		args = extraBuildArgs ~ args;

		auto oe = getOutputExecutable(args);

		if(auto err = build(oe.buildArgs, null))
			return err;

		return spawnProcess(["gdb", "--args", oe.exe] ~ oe.args, [
			"LD_LIBRARY_PATH": getRuntimeLibPath()
		]).wait.checkForCrash("generated program");
	}

	/// Forwards arguments directly to the OpenD dmd driver
	int dmd(string[] args, string[] extraBuildArgs) {
		if(devCompiler) {
			string osFolder;
			version(linux)
				osFolder = "linux";
			else version(Windows)
				osFolder = "windows";
			else version(OSX)
				osFolder = "osx";
			else version(FreeBSD)
				osFolder = "freebsd";

			return spawnProcess([getCompilerPath("../generated/"~osFolder~"/release/64/dmd")] ~  args, null).wait.checkForCrash("dmd-dev");
		} else {
			return spawnProcess([getCompilerPath("dmd")] ~  args, null).wait.checkForCrash("dmd");
		}
	}

	/// Forwards arguments directly to the OpenD ldmd2 driver
	int ldmd2(string[] args, string[] extraBuildArgs) {
		if(devCompiler) {
			return spawnProcess([getCompilerPath("../ldc-build/bin/ldmd2")] ~  args, null).wait.checkForCrash("ldmd2-dev");
		} else {
			return spawnProcess([getCompilerPath("ldmd2")] ~  args, null).wait.checkForCrash("ldmd2");
		}
	}

	/// Forwards arguments directly to the OpenD ldc2 driver
	int ldc2(string[] args, string[] extraBuildArgs) {
		if(devCompiler) {
			return spawnProcess([getCompilerPath("../ldc-build/bin/ldc2")] ~  args, null).wait.checkForCrash("ldc2-dev");
		} else {
			return spawnProcess([getCompilerPath("ldc2")] ~  args, null).wait.checkForCrash("ldc2");
		}
	}

	/// Installs optional components or updates to opend
	int install(string[] args, string[] extraBuildArgs) {

		// FIXME: remove any --opend-to-build= stuff before args[0]

		// create the ../xpacks directory

		static import std.file;
		if(!std.file.exists(getXpackPath()))
			std.file.mkdir(getXpackPath());

		switch(args[0]) {
			case "update":
				// get the new update, if available, then repeat other xpack installs
				return 1;
			case "xpack-android":
				// can extract the libs from the android downloads
				// you must also install the ndk
				return 1;
			case "xpack-emscripten":
				// https://github.com/opendlang/opend/releases/download/CI/opend-latest-xpack-emscripten.tar.xz
				// you must also install the emsdk

				downloadXpack("xpack-emscripten");


				// brianush suggests:
				// -sSTANDALONE_WASM -sEXPORTED_FUNCTIONS="[\"__start\"]"

				string ext = "";
				version(Windows)
					ext = ".bat";

				// phobos is compiled but puts out some warnings so gonna reenable it with -i and not link the phobos
				// tbh might be a good idea to do that for other platforms too
				installConfig(`
					"^wasm(32|64)-.*-emscripten":
					{
						lib-dirs = [
							"%%ldcbinarypath%%/../xpacks/opend-latest-xpack-emscripten/lib",
						];

						switches = [
							"-defaultlib=druntime-ldc",
							"--linker=emcc`~ext~`",
							"-i=std",
							"-i=.",
						];
					};
				`);

				import std.stdio;
				writeln("Installation complete, build with `opend --target=emscripten <other args>`");
				writeln("You will need the emsdk. Install that separately and follow its instructions to activate it before trying to build D code because opend will use emcc to finish the link step.");
				writeln("https://emscripten.org/docs/getting_started/downloads.html");

				return 0;
			case "xpack-win64":
				// https://github.com/opendlang/opend/releases/download/CI/opend-latest-xpack-win64.tar.xz
				downloadXpack("xpack-win64");
				installConfig(`
					"x86_64-.*-windows-msvc":
					{
						lib-dirs = [
							"%%ldcbinarypath%%/../xpacks/opend-latest-xpack-win64/lib",
						];
					};
				`);

				import std.stdio;
				writeln("Installation complete, build with `opend --target=win64 <other args>`");

				return 0;
			case "xpack-zig":
				// FIXME: need zig
				// can make the appropriate zigcc for it

				version(linux) {} else {
					import std.stdio;
					stderr.writeln("Cross-compiling to linux-compat from non-linux systems not supported at this time.");
					return 1;
				}

				auto pathToZig = args.length > 1 ? args[1] : "zig";

				string ext = "";
				version(Windows)
					ext = ".bat";

				auto dir = getXpackPath() ~ "opend-latest-xpack-zig";
				std.file.mkdir(dir);

				version(Posix) {
					auto filename = dir ~ "/zigcc";
					std.file.write(filename, "#!/bin/bash\n" ~ pathToZig ~ " cc \"$@\" -target x86_64-linux-gnu.2.17");

					std.file.setAttributes(filename, 0x1ED /* 0o755 */ );
				}

				installConfig(`
					"x86_64-.*-linux-gnu.2.17":
					{
						switches = [
							"-defaultlib=phobos2-ldc,druntime-ldc",
							"-L-lunwind",
							"--gcc=%%ldcbinarypath%%/../xpacks/opend-latest-xpack-zig/zigcc`~ext~`",
						];

						// default switches appended after all explicit command-line switches
						post-switches = [
							"-I%%ldcbinarypath%%/../import",
						];
						// default directories to be searched for libraries when linking
						lib-dirs = [
							"%%ldcbinarypath%%/../lib",
						];
						// default rpath when linking against the shared default libs
						rpath = "%%ldcbinarypath%%/../lib";
					};
				`);


				import std.stdio;
				writeln("Installation complete, build with `opend --target=linux-compat <other args>`");
				return 0;
			case "xpack-rpi":
				// FIXME: need zig
				// can make the appropriate zigcc for it

				string ext = "";
				version(Windows)
					ext = ".bat";

				downloadXpack("xpack-rpi");

				auto pathToZig = args.length > 1 ? args[1] : "zig";

				version(Posix) {
					auto dir = getXpackPath() ~ "opend-latest-xpack-rpi";

					auto filename = dir ~ "/zigcc";
					std.file.write(filename, "#!/bin/bash\n" ~ pathToZig ~ " cc \"$@\" -target aarch64-linux-gnu.2.17");

					std.file.setAttributes(filename, 0x1ED /* 0o755 */ );
				}

				installConfig(`
					"aarch64-.*-linux-gnu.2.17":
					{
						lib-dirs = [
							"%%ldcbinarypath%%/../xpacks/opend-latest-xpack-rpi/lib",
						];

						switches = [
							"-defaultlib=phobos2-ldc,druntime-ldc",
							"-L-lunwind",
							"--gcc=%%ldcbinarypath%%/../xpacks/opend-latest-xpack-rpi/zigcc`~ext~`",
						];

						post-switches = [
							"-I%%ldcbinarypath%%/../import",
						];
					};
				`);

				import std.stdio;
				writeln("Installation complete, build with `opend --target=rpi <other args>`");
			return 0;
			default:
				import std.stdio;
				stderr.writeln("Unknown thing");
				return 1;

			// maybe should do xpack-freestanding-{amd64,aarch64}
			// xpack-linux-aarch64, xpack-linux-musl
		}
	}
}

void installConfig(string configInfo) {
	import std.file, std.path;
	std.file.append(buildPath([dirName(thisExePath()), "../etc/ldc2.conf"]), configInfo);
}

string getCompilerPath(string compiler) {
	import std.file, std.path;
	version(Windows)
		string exeExtension = ".exe";
	else
		string exeExtension = "";
	return buildPath([dirName(thisExePath()), setExtension(compiler, exeExtension)]);
}


string getBundledModulePath(string moduleName) {
	import std.file, std.path;
	import std.string;
	return buildPath([dirName(thisExePath()), "../import/" ~ moduleName.replace(".", "/") ~ ".d"]);

}

string getRuntimeLibPath() {
	import std.file, std.path;
	return buildPath([dirName(thisExePath()), "../lib/"]);
}

string getXpackPath() {
	import std.file, std.path;
	return buildPath([dirName(thisExePath()), "../xpacks/"]);
}


struct OutputExecutable {
	string exe;
	string[] args;
	string[] buildArgs;
}

OutputExecutable getOutputExecutable(string[] args) {
	// FIXME: make sure we have the actual output name here... maybe should ask the compiler itself
	size_t splitter = args.length;
	size_t buildArgsSplitter = args.length;
	string first;
	string name;
	string extension;
	bool nameExplicitlyGiven = false;
	version(Windows)
		extension = ".exe";

	import std.path;

	foreach(idx, arg; args) {
		if(arg == "--") {
			buildArgsSplitter = idx;
			splitter = idx + 1;
			break;
		}
		if(arg.length > 1 && arg[0] == '-') {
			if(arg.length > 3 && arg[0 .. 3] == "-of") {
				name = baseName(arg[3 .. $]);
				extension = null;
				nameExplicitlyGiven = true;
				break;
			}
			if(arg == "-lib") {
				version(Windows)
					extension = ".lib";
				else
					extension = ".a";
			}
			if(arg == "-shared") {
				version(Windows)
					extension = ".dll";
				else version(OSX)
					extension = ".dylib";
				else
					extension = ".so";
			}
			continue;
		} else {
			import std.path;
			if(first is null) {
				// baseName just matches what dmd does even tho it kinda sux
				first = arg.stripExtension.baseName;
			}
		}
	}

	if(!nameExplicitlyGiven)
		name = first ~ extension;

	import std.path;
	return OutputExecutable(buildPath(".", name), args[splitter .. $], args[0 .. buildArgsSplitter]);
}

void downloadXpack(string which) {
	import arsd.archive;

	import std.net.curl;

	import core.thread.fiber;

	ubyte[] availableData;

	string url = "https://github.com/opendlang/opend/releases/download/CI/opend-latest-" ~ which ~ ".tar.xz";
	string destination = getXpackPath();
	bool done;

	void processor() {
		TarFileHeader tfh;
		long size;
		ubyte[512] tarBuffer;

		import std.stdio;
		File file;
		long currentFileSize;
		bool skippingFile;

		decompressLzma(
			(in ubyte[] chunk) => cast(void) processTar(&tfh, &size, chunk,
				(header, isNewFile, fileFinished, data) {
					if(isNewFile) {
						if(header.type == TarFileType.normal)
							skippingFile = false;
						else
							skippingFile = true;

						if(!skippingFile) {
							import std.stdio; writeln("inflating xpack file ", header.filename);
							import std.path, std.file;
							mkdirRecurse(dirName(buildPath(destination, header.filename)));
							file = File(buildPath(destination, header.filename), "wb");
							currentFileSize = header.size;
						} else {
						}
					}
					if(!skippingFile)
						file.rawWrite(data);
					if(fileFinished) {
						if(!skippingFile)
							file.close();
						skippingFile = false;
					}
				}),
			(ubyte[] buffer) {
				try_again:
				auto canUse = buffer.length < availableData.length ? buffer.length : availableData.length;
				if(canUse) {
					buffer[0 .. canUse] = availableData[0 .. canUse];
					availableData = availableData[canUse .. $];
					return buffer[0 .. canUse];
				} else {
					Fiber.yield();
					goto try_again;
				}
			},
			tarBuffer[]
		);

		done = true;
	}

	auto fiber = new Fiber(&processor, 1 * 1024 * 1024 /* reserve 1 MB stack */);

	import std.stdio;
	writeln("Downloading...");

	auto http = HTTP(url);
	http.onReceive = (ubyte[] data) {
		availableData = data;
		if(!done)
			fiber.call();
		return data.length;
	};
	http.perform();

}

string trimLeadingUnderscore(string s) {
	if(s[0] == '_')
		return s[1..$];
	return s;
}

