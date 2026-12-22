# Authoring notes

This plugin is multi-file. `plugin.lua` declares the toolchain and the three tasks; `lib/manifest`
validates the `[toolchains.cmake]` block into a spec, with `lib/targets` reading the target list,
`lib/run_targets` the run targets and `lib/values` checking each value; `lib/generate` renders that spec into
`CMakeLists.txt`; `lib/cmakes` holds the pinned archive table. Only `lib/manifest` reads
`context.config` or `context.toolchain`.

## What this plugin owns

One generated `CMakeLists.txt` under `build/daukle/cmake/`, and nothing in your tree. A repository
using this toolchain holds `daukle.toml` and `src/` and no build file of its own. Do not edit the
generated file: every `sync` overwrites it.

The modelled surface is **one or more targets**: one named after the project by default, or the
list in `targets`. `configureArgs`, `buildArgs` and `runArgs` are the escape hatch for everything
the keys below do not reach, and they are passed through verbatim.

## The toolchain block

```toml
[toolchains.cmake]
version = "4.4"
```

| key | default | what it does |
| --- | --- | --- |
| `version` | required | which pinned CMake to provision. **`"4.4"` or `"3.31"`**; see below for why there are two |
| `language` | `"c"` | `"c"`, `"c++"`, or `["c", "c++"]` for a project that compiles both; see below |
| `minimumRequired` | `"3.20"` | the project's own `cmake_minimum_required`, a version or a range such as `"3.10...3.21"`, which decides the policies CMake builds under; below 3.5 is refused on CMake 4 |
| `kind` | `"executable"` | `"executable"` or `"library"` |
| `sources` | per language | globs, relative to the project, resolved with `CONFIGURE_DEPENDS`. `c` defaults to `["src/*.c"]`, `c++` to `["src/*.cpp", "src/*.cc", "src/*.cxx"]`, both to all four |
| `includes` | none | directories added as `PRIVATE` include paths: a project directory, or `{ build = "include" }` for one in the build |
| `defines` | none | compile definitions |
| `standard` | none | the language standard, e.g. `17`; per language in a project of both |
| `systemIncludes` | none | directories added as `PRIVATE` `SYSTEM` include paths, whose headers raise no warnings; `{ build = "..." }` as in `includes` |
| `compileOptions`, `linkOptions` | none | flags for the compiler and the linker, passed as written |
| `features` | none | CMake compile features, e.g. `["c_std_11"]` |
| `extensions` | CMake's | `true` or `false`, the compiler's language extensions; per language in a project of both |
| `outputName` | the target's name | the file name CMake writes, which `cmake:run` starts |
| `visibility`, `inlinesHidden` | CMake's | the symbol visibility preset (`"default"`, `"hidden"`, `"protected"`, `"internal"`) and whether inline functions are hidden |
| `positionIndependent` | CMake's | `true` or `false`, `POSITION_INDEPENDENT_CODE`: whether a static or object library's code can be linked into a shared one |
| `dependsOn` | none | targets this one is built after, `add_dependencies`, for an order no link gives, such as a program that loads a module |
| `unityBuild`, `unityBatchSize`, `unitySkipped` | CMake's | whether CMake compiles the target's sources in batches of one translation unit each, how many sources a batch holds, and which files it compiles on their own; see below |
| `libraryType` | none | on a library, `"static"`, `"shared"`, `"module"` or `"object"`; `"interface"` only under `targets` |
| `buildType` | `"Debug"` | the CMake build type |
| `generator` | none | passed to `-G`; see the generator note below |
| `compiler` | none | a `daukle/c` clang version, e.g. `"21"`. Provisions that compiler AND Ninja and drives the build with both; see below |
| `systemLinks` | none | libraries the HOST provides, e.g. `["m", "pthread"]`; see below. Moves onto each target when `targets` is declared |
| `configureArgs`, `buildArgs` | none | passed through verbatim to CMake's configure and build steps; see below |
| `runArgs` | none | your program's argv under `cmake:run` and `cmake:run-<name>`, verbatim; see below |
| `findPackages` | none | packages CMake finds on the HOST with `find_package`; see Dependencies |
| `fetched` | none | third-party CMake projects the build fetches by `url` and `sha256` and builds with it; see Dependencies |
| `tests` | none | a list of tests that `cmake:test` runs through ctest; see Tasks |
| `writtenFiles` | none | files the build writes into its build directory when it configures; see below |
| `runTargets` | none | CMake targets that run an executable the build produces, each with a task; see Tasks |
| `testArgs` | none | passed to ctest after its own flags, e.g. `["-R", "unit", "-j", "4"]` |
| `targets` | none | a list of targets; see below. Declaring it moves every target key above onto each target |
| `default` | the only executable | which executable `cmake:run` means, when there is more than one |

### More than one target

A CMake project's job is to build several things that link to each other, so this plugin models N
of them rather than one. With no `targets` key, the project is one target named after the project
id, which is what it has always been.

```toml
[toolchains.cmake]
version = "4.4"

  [[toolchains.cmake.targets]]
  name    = "greet"
  kind    = "library"
  sources = ["src/lib/*.c"]

  [[toolchains.cmake.targets]]
  name    = "app"
  sources = ["src/app/*.c"]
  links   = ["greet"]
```

A target owns `name`, `kind`, `sources`, `standard`, `extensions`, `outputName`, `visibility`, `inlinesHidden`,
`positionIndependent`, `dependsOn`, `unityBuild`, `unityBatchSize`, `unitySkipped`, `systemLinks`,
`languageCompileOptions` and the usage requirements `includes`, `systemIncludes`, `defines`, `links`,
`compileOptions`, `linkOptions` and `features`, and a library also `libraryType` and the `public*` and `interface*`
form of each usage requirement; everything else stays project wide.
**A project-wide `sources` beside `targets` is refused** rather than silently applying to none of them.

**`includes`, `defines` and `links` are `PRIVATE`: they build the target and reach nothing that
links it.** The `public*` keys are CMake's `PUBLIC` (the target and everything linking it) and the
`interface*` keys its `INTERFACE` (only what links it), so a library's header directory in
`publicIncludes` reaches the executable that links the library. They are refused on an
executable, which nothing links, and on the one-target shape, which has nothing to link it.
`publicLinks` and `interfaceLinks` take the same names, and get the same check, as `links`.

**`compileOptions` and `linkOptions` are flags for the compiler and the linker**, rendered quoted
under `target_compile_options` and `target_link_options`, with `public*` and `interface*` forms that
follow the same rules as the other usage requirements; the private two also work on the one-target
shape. CMake drops a repeated option, so a flag with a separate argument is written as one
`SHELL:` entry, such as `"SHELL:-include config.h"`. A flag is passed as written, so one that only
some compilers know is the project's choice to make.

**`systemIncludes` are include directories CMake marks `SYSTEM`**, so a compiler does not warn
about the headers in them, which is what a vendored dependency's directory wants. **`features`
are CMake's compile features**, such as `cxx_std_17` or `c_std_11`, which ask for the standard
that provides them rather than setting one; `interfaceFeatures` on a header-only library is how it
says which standard its headers need. **`extensions`** turns the compiler's language extensions
on or off (`C_EXTENSIONS`, `CXX_EXTENSIONS`). **`outputName`** names the file CMake writes for the
target, a plain file name with no directory, and `cmake:run` starts an executable by that name.
**`visibility`** sets `<LANG>_VISIBILITY_PRESET` for every language of the project and **`inlinesHidden`** sets
`VISIBILITY_INLINES_HIDDEN`; a compiler without visibility flags, such as MSVC, ignores both, as CMake does.
**`dependsOn`** names targets the manifest declares that are built before this one, rendered `add_dependencies`;
it links nothing, and a name the manifest does not declare is refused.

**`unityBuild = true`** sets `UNITY_BUILD`, so CMake writes sources that each `#include` a batch of the target's
own and compiles those instead; `false` sets it `OFF`. **`unityBatchSize`** sets `UNITY_BUILD_BATCH_SIZE`, a whole
number of sources per batch (CMake's default is 8, and 0 puts every source in one batch). **`unitySkipped`** lists
project files, not globs, that get `SKIP_UNITY_BUILD_INCLUSION` and so compile on their own. Both are refused
without `unityBuild = true`. A batch takes the sources in the order the target lists them, so a unity target's
`sources` keep the manifest's order, each glob matched in turn. Two sources that each define a `static` of one
name collide in one batch, which is the project's to avoid, as it is in CMake.

**A library's `libraryType` is `static`, `shared`, `module` or `object`**, rendered as that
`add_library` keyword; without it no keyword is written and `BUILD_SHARED_LIBS` decides. A shared or
module library is placed beside the executables, because on Windows its DLL is a runtime output the
loader looks for there. Linking a `module` library is refused, since CMake loads one at run time and
cannot link it. On Windows a shared library exports nothing unless its code says so, so a project
without `__declspec(dllexport)` passes `-DCMAKE_WINDOWS_EXPORT_ALL_SYMBOLS=ON` in `configureArgs`.

**An `interface` library is a header-only one: it compiles nothing and is described only by what
reaches its consumers.** It renders as `add_library(<name> INTERFACE)` and takes `interfaceIncludes`,
`interfaceDefines` and `interfaceLinks`; `sources`, `standard`, `systemLinks` and the private and
`public*` keys are refused, since CMake refuses them on a target it does not build. It has no
`cmake:<name>` task, because CMake gives it no build target, and it is refused on the one-target
shape, which has no `interface*` keys. A target that links it gets its includes, its definitions and
its own links.

**`links` names another declared target or a package the resolver fetches, and anything else is
refused where the manifest is read.** CMake reports an unknown link as a missing library at LINK
time with no mention of the manifest, which is a long way from the typo.

**A library the host provides goes in `systemLinks`**, which is a separate key so that the check
above stays a check: `m`, `rt`, `pthread`, `winhttp` or `D3D11.lib` is not something this manifest
can verify, so it is written to the link line as named, after `links`, with the same `PRIVATE`
visibility. On the one-target shape `systemLinks` is project wide, beside the fetched packages that
target already links.

- An entry holds only letters, digits, `_`, `.`, `+`, `-`, `/` and `:`, because it lands
  **unquoted** on `target_link_libraries`, where a space, a parenthesis, `#`, `$`, `;` or a quote
  would end it or rewrite it. A flag such as `-pthread` and an absolute path both fit.
- A `target_link_libraries` keyword (`PRIVATE`, `PUBLIC`, `INTERFACE`, `debug`, `optimized`,
  `general`, `LINK_PRIVATE`, `LINK_PUBLIC`, `LINK_INTERFACE_LIBRARIES`) is refused, since CMake
  would read it as a keyword rather than a library.
- A name the manifest declares or fetches is refused there and belongs in `links`, so nothing
  escapes the typo check by being moved to the other key.

**A target name becomes part of a task name**, so it holds only letters, digits, `.`, `_` and `-`,
may not be `build`, `run` or `configure`, and two targets whose names differ only in case are
refused by name.

**Every target gets its own tasks**: `cmake:<name>` builds that one, and `cmake:run-<name>` runs it
when it is an executable. **The task name is lowercased and the CMake target is not**, so a target
called `Greeter` is built by `cmake:greeter` and is still `Greeter` inside CMake. The mapping is
lossy in that direction only, which is why two targets differing only in case are refused.

They are registered when the plugin loads, from the manifest daukle was started from, which needs
a daukle carrying `daukle.manifest`. Against an older core the plugin fails at load with
`daukle.manifest was not declared in uses`, which is a confusing message for a correct refusal:
the fix is a newer daukle, not a `uses` entry.

**`cmake:run` needs to know which binary.** With one executable it is that one. With several, set
`default`, and without it `cmake:run` refuses and names the candidates. `cmake:build` builds
everything either way, and `cmake:run-<name>` runs one without choosing a favourite.

**A target declared only in a `daukle.lua` overlay gets no task.** A plugin chunk loads before
overlays are applied, so it sees the primary manifest alone. The target still builds, under
`cmake:build`; what it does not get is a name of its own.

**And a project whose ONLY manifest is `daukle.lua` gets no per-target task at all**, keeping
`cmake:configure`, `cmake:build` and `cmake:run`. Core accepts such a project by falling back to
the overlay when no primary exists, so `daukle.manifest` names a Lua file, and `daukle.parse`
refuses to run an executable format. Nothing a chunk can reach sees a Lua-declared config, so the
alternative to this boundary is not more tasks but a crash: **parsing it unguarded was fatal on
every command**, which is how `1.4.0` shipped and what `1.4.1` fixes.

### C and C++ in one project

`language = ["c", "c++"]` renders `project(... LANGUAGES C CXX)`, and a target may then hold sources
of both. A one-item list is refused: write the string. In such a project `standard` and `extensions`
are tables keyed by language, either key optional, and a single value is refused, because it would
not say which language it means:

```toml
[toolchains.cmake]
version = "4.4"
language = ["c", "c++"]

  [[toolchains.cmake.targets]]
  name = "core"
  kind = "library"
  sources = ["src/*.c", "src/*.cpp"]
  standard = { c = "11", "c++" = "17" }
  extensions = { c = false }
  languageCompileOptions = { c = ["-Wshadow"], "c++" = ["-Wextra-semi"] }
```

**`languageCompileOptions` are a target's private compile options per language**, each rendered as
`"$<$<COMPILE_LANGUAGE:C>:<option>>"` (`CXX` for `"c++"`), C's first, after its `compileOptions`. An
option may not carry `>`, which would end that expression. The key exists only in a project of both
languages; a one-language project writes `compileOptions`. **A define, undefine or include
(`-D`, `/D`, `-U`, `/U`, `-I`, `/I`) is refused there**, and declared in `defines` or `includes`
instead: the Visual Studio generator turns one into a setting of the whole target, so a C-only define
would reach no C source. The migrator blocks a project whose per-language flags hold one.

### Files the build writes

`writtenFiles` lists files the generated build writes into its own build directory at configure
time, before any target, which is how a header a target includes from `{ build = "include" }` gets
there. Each entry is a `path` in the build directory and a `text`, a string or a list of parts, where
a part is a string, `{ root = "build" }` for the build directory or `{ root = "project" }` for the
project's own directory:

```toml
  [[toolchains.cmake.writtenFiles]]
  path = "include/info.h"
  text = ['#define DATA_DIR "', { root = "build" }, '/data"', "\n"]
```

A root part is spelled at configure time, so the text holds the right path on every host and in
every build directory. Each entry renders one `file(WRITE)`, its literal parts as bracket arguments,
so a text may hold any character; the project root is resolved first into an absolute path without
`..`. The `path` may not climb out of the build, name the build root or end in `/`, and two entries
may not write one path.

### Two CMake lines, and they are a behaviour boundary rather than old and new

**CMake 4 refuses a project whose `cmake_minimum_required` is below 3.5.** Measured 2026-10-06
against the provisioned binaries, not read in a changelog:

| floor | CMake 4.4.3 | CMake 3.31 |
| --- | --- | --- |
| `2.8`, `3.4` | **exit 1, `CMake Error at CMakeLists.txt:1 (cmake_minimum_required)`** | accepted |
| `3.5` | accepted, with a deprecation warning | accepted, warning |
| `3.10` and above | accepted | accepted |

The 23 `CMakeLists.txt` files under `F:/Documents/GitHub` declare floors from **2.8 to 4.3**, so a
plugin pinning 4.4 alone cannot build the oldest **at all**. `3.31` is the last 3.x line and is
there for exactly those. **Declare `4.4` unless your floor is below 3.5.**

**An old CMake cannot drive a new compiler, and that cuts the other way.** CMake 3.31 predates
**Visual Studio 18 2026** and carries no generator for it, so on a host whose only toolchain is that
one it configures nothing: `CMAKE_C_COMPILER not set, after EnableLanguage`. Found on the
`windows-latest` runner, where 4.4 succeeds against the same installation. **On such a host, pair
`version = "3.31"` with `compiler`**, which provisions a clang and drives it with Ninja and so
needs no Visual Studio at all. That is what this repository's own `builds-on-the-pinned-cmake-3`
case does, for that reason rather than for convenience.

`version` is a pinned `major.minor`, and **a range is refused**. `">=4.0"` and `"^4.4"` are both
errors: this plugin ships a table of exact releases with their published digests, and matching a
range would mean resolving a version it has no digest for.

Paths in `sources` and `includes` may not climb out of the project, and an include `{ build = "..." }`
may not climb out of the build. An absolute path, a path holding `..`, and a backslash are all refused.

**A key this toolchain does not know is refused, not ignored.** `buildtype` instead of `buildType`
would otherwise build the wrong thing in silence.

**Anything interpolated into the generated file is refused if it carries a CMake metacharacter**
(`"`, `\`, `$`, `)`, `;`, or a newline). That covers `sources`, `includes`, `defines` and
`standard`, plus a dependency's `url` and `sha256`; `systemLinks` has the stricter rule above. It
deliberately does **not** cover `configureArgs`, `buildArgs` or `runArgs`: those reach the process
as argv and never enter the generated file, which is exactly why they are the escape hatch for
anything the rule refuses.

**`runArgs` are your program's argv, verbatim.** `cmake:run` and `cmake:run-<name>` exec the
executable the build produced directly, through `daukle.built`, with `runArgs` as its arguments and
nothing in between: no shell, no CMake, and never a generated file. A space, `$`, `;` or a quote
reaches the program exactly as written in the manifest. This needs a daukle carrying
`daukle.built`; an older core refuses the plugin at load, naming the verb.

**A program that exits non-zero fails the task**, with `the program "<name>" exited with code <n>`.

**Every executable is written to `build/daukle/cmake/_b/bin/`**, whatever the generator, which is
how the run task knows the binary's path: the generated file sets `RUNTIME_OUTPUT_DIRECTORY` on
each executable target, with a generator expression so that a multi-config generator such as Visual
Studio does not append `Debug/` or `Release/`. A target property beats the
`CMAKE_RUNTIME_OUTPUT_DIRECTORY` variable, so **a `configureArgs` entry setting that variable is
refused** in a project with an executable, rather than silently ignored. A project of libraries
alone keeps it.

## What you must have installed

**By default, CMake is provisioned and a compiler and a build tool are not.**

- On Linux and macOS, **`make` must be installed**, along with a C or C++ compiler.
- On Windows, a Visual Studio installation is enough; CMake's default generator finds MSVC unaided.

**`compiler` removes both prerequisites**, and the section below is what it costs.

**Do not set `generator = "Ninja"` on Windows while using the HOST's compiler**, expecting it to
work outside a developer prompt. Ninja then drives MSVC, which needs the environment
`vcvarsall.bat` produces, a plugin cannot produce it, and CMake's default generator does not need
it. **That is true of MSVC and not of Windows**: with `compiler` set, Ninja drives a provisioned
clang that needs no such environment, which was measured in a plain shell with no Visual Studio
present. This is why the plugin names no generator unless you name one, or unless `compiler` does.

## `compiler`, which provisions the whole toolchain

```toml
[toolchains.cmake]
version = "4.4"
compiler = "21"
```

Nothing else needs to be installed. The plugin provisions CMake, the clang that `daukle/c` pins,
and Ninja, then configures with `-G Ninja`, `CMAKE_MAKE_PROGRAM` and `CMAKE_C_COMPILER`.

**The three are one decision and the key does not let you take them apart.** A provisioned compiler
is unreachable without a generator that honours `CMAKE_C_COMPILER`, and every such generator needs
a build program the host does not have. So:

- **`generator` alongside `compiler` is refused**, rather than one silently winning. CMake's Visual
  Studio generator **ignores `CMAKE_C_COMPILER` entirely**: pointing it at a compiler that does not
  exist still configures, builds and runs, with MSVC and no warning. That measurement is the reason
  this key exists in this shape.
- **`language = "c++"`, or a list holding it, alongside `compiler` is refused.** The provisioned
  `clang++` links `libc++` and `libunwind` out of the toolchain's own directory inside daukle's cache, so the binary it
  produces does not start anywhere else. `-static` fixes it and changes what your artifact is,
  which is your decision and not this plugin's to take quietly.

**What it costs.** The clang archive is large (roughly 1.4 GiB expanded on Windows), cached per
digest. On Windows the compiler is **MinGW ABI** (`x86_64-w64-windows-gnu`), so its output does not
link against anything MSVC produced; the C binaries it makes import only `KERNEL32.dll` and the
Universal CRT, both of which ship with Windows.

**This plugin now requires `daukle/c`**, whose asset is fetched for every consumer whether or not
`compiler` is set, the same way `daukle/lifecycle` already is. The alias is **`cc` and not `c`**:
core refuses a one-letter alias, because a letter before a colon is a Windows drive letter and
`daukle.require("c:...")` could never reach it.

**Ninja's digests are COMPUTED, not transcribed.** ninja-build publishes no checksum beside its
assets, so `lib/drivers` is a weaker pin than `lib/cmakes`: it is only as good as the download it
came from. Retake it from the forge, never from a working tree.

A positive case cannot name a real generator, because which ones exist differs per platform.
`names-a-generator-cmake-cannot-create` covers the `-G` emission instead: only CMake's own
generator lookup says "Could not create named generator", so the refusal proves the value reached
the command line.

## The compiler is CMake's choice, and daukle reports nothing about it

daukle's tool report lists what `daukle.provision` or `daukle.tool` resolved. The compiler is
neither: CMake finds it, and a plugin cannot print. So a CMake build's report names the CMake it
provisioned and says nothing about the compiler that did the work. That is a deliberate narrowing,
not a defect, and it is the reason `cc` rather than this plugin is where reporting gets solved.

## Two things you will meet

**`cmake:run` runs your program from the CMake binary directory**, `build/daukle/cmake/_b`, not
from your project root and not from the derived directory. A program writing `ran.txt` writes it
there. That was where the generated run targets launched it, and the run task kept it when it
started exec'ing the program itself, so no relative path a program writes moved.

**Bumping the pinned CMake does not require `daukle clean`.** Measured on 2026-09-29 by building
with 4.4.3, repinning to 4.4.2 and rebuilding into the same `_b/`: CMake noticed the new
`CMAKE_COMMAND`, reconfigured silently, and the cache moved to the new version with no warning and
no error. That was a patch bump on the Visual Studio generator on Windows; a major bump or a
generator change was not measured, so if a rebuild after a bump behaves oddly, `daukle clean` is
still the first thing to try.

## Dependencies

A project declares them under `[toolchains.cmake.dependencies]`, each resolved through a
`[sources]` entry, and a resolved module's `cmake` block becomes one `FetchContent_Declare` plus one
`FetchContent_MakeAvailable`, and all of them become a single `target_link_libraries`.

```toml
  [modules.ir.cmake]
  package = "basekit-ir"
  url = "https://example.test/ir.tar.gz"
  sha256 = "..."
```

**`sha256` is required.** This plugin writes a file you are told not to read, so an unverified
download would be invisible. It must be exactly 64 hex digits, `package` must be usable as a
CMake target name, and `url` may carry no CMake metacharacter: all three land in the same
generated statement, so validating only one of them would close one field of three.

`target_link_libraries` uses the `package` name as the target name, which assumes the fetched
project exports a target called that. `links-a-dependency-it-fetches` verifies it end to end: the
archive is built and digested by the case's own `setup.sh`, so the fetch, the digest check, the
subbuild, the link and the include propagation are all real, and `cmake:run` executes the result
rather than asserting a file. `links-a-resolved-dependency` keeps its unfetchable fixture url and
remains the byte-exact generation case.

**The project's own `version` is CMake's `project(VERSION)`**, so `PROJECT_VERSION` and its
components are set for anything the build reads them from. Core accepts only `major.minor.patch`,
which is already a version CMake takes, so it is written as declared.


**A package the HOST provides is found with `findPackages`**, CMake's `find_package`, always
`REQUIRED`:

```toml
[[toolchains.cmake.findPackages]]
name       = "Boost"
version    = "1.80"
components = ["filesystem"]
targets    = ["Boost::filesystem"]
```

`targets` names the imported targets the package provides, and `links`, `publicLinks` and
`interfaceLinks` may name those, so a link to one is checked like any other. They are declared
because which targets a package provides is known only once CMake has found it. On the one-target
shape the target links every one, as it links every fetched package. **Nothing is provisioned**:
the package must be installed where CMake looks, so a project using one builds only on a host that
has it, and a missing package fails `cmake:configure` with CMake's own message.

**A third-party CMake project the build downloads is listed in `fetched`**, which is not a daukle
module and needs no `[sources]` entry:

```toml
[[toolchains.cmake.fetched]]
name    = "absl"
url     = "https://github.com/abseil/abseil-cpp/archive/refs/tags/20250512.1.tar.gz"
sha256  = "..."
targets = ["absl::base", "absl::strings"]

  [toolchains.cmake.fetched.variables]
  ABSL_PROPAGATE_CXX_STD = "ON"

  [toolchains.cmake.fetched.cacheVariables]
  ABSL_ENABLE_INSTALL = { value = "ON", type = "BOOL" }
```

Every entry's `FetchContent_Declare(<name> URL ... URL_HASH SHA256=...)` is written first, so a
project a fetched one would fetch by the same name takes this declaration. Then each entry, in the order the
list gives, renders as its own `block()`: its `cacheVariables` as `set(<name> "<value>" CACHE <type> "" FORCE)`,
its `variables` as `set(<name> "<value>")`, both sorted by name, and its own
`FetchContent_MakeAvailable(<name>)`. The block keeps a normal variable from every project target and every
other entry; a cache variable set with `FORCE` outlives it, as it did in the original. The entries come
after `dependencies` and before `findPackages`. `include(FetchContent)` is written once, shared with
`dependencies`. `name` is the CMake project name, of letters, digits, `_`, `-` and `.`; `sha256` is
required and 64 hex digits, as for `dependencies`; the url may carry no CMake metacharacter; a value
lands in one quoted argument, so it may hold `;` and a generator expression but no quote, backslash,
newline or variable reference; and a cache `type` is `BOOL`, `STRING`, `PATH` or `FILEPATH`. A name set in
both `variables` and `cacheVariables` is refused, because which one the fetched project reads would
then depend on its policies. `targets` names the targets the fetched project declares, which `links`,
`publicLinks` and `interfaceLinks` may name, for the reason `findPackages` declares its own: they are
known only once CMake has configured it. On the one-target shape the target links every one.
`builds-against-a-fetched-project` fetches a local archive its `setup.sh` builds and digests, sets one
variable of each kind, and runs the result.

**A fetched project inherits the directory settings in force where it is made available**, which an entry
gives in `directory`:

```toml
  [toolchains.cmake.fetched.directory]
  includes       = [{ build = "." }, "src"]
  compileOptions = ["-Wno-deprecated"]
  defines        = ["HAVE_ZLIB", { name = "DATA", path = "data/table.txt" }]
  linkOptions    = ["-Wl,--as-needed"]
```

Each list takes the forms a target's key of the same name takes. Inside the entry's block, after its
variables, they render as `include_directories(...)`, `add_compile_options(...)`,
`add_compile_definitions(...)` and `add_link_options(...)`, in that order, then the
`FetchContent_MakeAvailable`, and after it each directory property one of them added to
(`INCLUDE_DIRECTORIES`, `COMPILE_OPTIONS`, `COMPILE_DEFINITIONS`, `LINK_OPTIONS`) is set back to what it was
before: a block scopes variables and not directory properties, and a project target, declared later, must not
inherit what only the fetched project did. An empty `directory` table is refused, and so is an include outside
the project and the build. `builds-a-fetched-project-with-a-directory-include` builds a fetched library that
reaches a header and a define only through `directory`, and an executable after it that fails to compile if
either leaked to it.

## Tasks

`cmake:configure`, `cmake:build` (depends on configure), `cmake:run` and `cmake:test` (each
depends on build). `cmake:run` on a `kind = "library"` project is an error, not a no-op, and so is
`cmake:test` on a project that declares no `tests`.

**A test runs an executable target with arguments**, and `cmake:test` runs every one through the
pinned CMake's own ctest, against the build directory, printing a failing test's output:

```toml
[[toolchains.cmake.tests]]
name   = "unit"
target = "checks"
args   = ["--fast"]
```

A test argument is a string passed as written, `{ path = "data/in.txt" }` for a project file,
`{ build = "tests/out/" }` for a path in the build directory, which the generated build spells from
its own root (a trailing `/` is kept), or `{ target = "plugin" }` for the file a target of the manifest
builds, rendered `$<TARGET_FILE:plugin>`, which names it on every generator; an object library builds no
one file, so it is refused. Neither path may climb out
with `..`. Each table may carry a `prefix`, text written before the place in one argument, such as
`{ prefix = "-DTOOL=", target = "tool" }`.

**A test may run the CMake that builds the project instead of a target**, with `program = "cmake"` in
place of `target`, rendered `${CMAKE_COMMAND}`; this is how a CMake script or a `-E` command is run as a test:

```toml
[[toolchains.cmake.tests]]
name    = "layouts"
program = "cmake"
args    = [{ prefix = "-DTOOL=", target = "layouts" }, "-P", { path = "test/check.cmake" }]
```

A test's `name` holds letters, digits, `.`, `_` and `-`, and two tests may not share one. A test
may also set `workingDirectory` (a directory in the project, or `{ build = "tests" }` for a
directory of the build, which the generated build creates; ctest's default is the build
directory), `labels` (words that `testArgs = ["-L", "fast"]` selects by), `timeout` (whole
seconds), `willFail` (the test passes when the program fails), `runSerial` (ctest runs it alone),
`passRegularExpression` and `failRegularExpression` (lists of expressions over the output that pass or fail it,
CMake's `PASS_REGULAR_EXPRESSION` and `FAIL_REGULAR_EXPRESSION`, each holding anything but a newline, `;`
included; one with an unmatched `[` or `]`, or a backslash at its end, is refused unless it stands last, because
CMake joins it to the next), `skipReturnCode` (an exit code from 0 to 255
that ctest reports as skipped) and `environment`, a table of variables the
program runs with, such as `environment = { MODE = "fast" }`, rendered as ctest's `ENVIRONMENT`; a value may not
hold `;` or another CMake metacharacter. A target
called `test` already owns the task `cmake:test`, so a project with one keeps it and gets no test
task, and declaring `tests` beside it is refused until the target is renamed.

**A run target is a CMake target that runs an executable target**, with arguments and a working
directory in the forms a test takes, rendered as `add_custom_target(<name> COMMAND $<TARGET_FILE:<target>>
<args> DEPENDS <target> [WORKING_DIRECTORY ...] VERBATIM)`:

```toml
[[toolchains.cmake.runTargets]]
name             = "run-checks"
target           = "checks"
args             = [{ path = "data/in.txt" }]
workingDirectory = { build = "runs" }
```

Without `workingDirectory` it runs in the build directory. Each gets the task `cmake:<name>`, which
builds the run target and so builds and runs its program. **One named `run-<target>` takes that
target's own `cmake:run-<target>`**, which then runs the program with the run target's arguments
rather than `runArgs`: it is the project's own word for running it, and the two would otherwise
claim one name. A run target's `name` holds letters, digits, `.`, `_` and `-`, may not be a target's
name in any case, nor `build`, `run`, `configure`, `test` or `plan`, nor a target CMake declares itself
(`all`, `clean`, `help`, `install`, `package`, `ALL_BUILD`, `ZERO_CHECK`, `RUN_TESTS` and the like, and with
`dashboard` a `Nightly`, `Experimental` or `Continuous` one), and two may not share one.

`cmake:build`, `cmake:run` and `cmake:test` are named through `daukle/lifecycle`, which this plugin requires
and which checks each declaration against the contract its name promises. `cmake:configure` is
not a lifecycle name and stays a literal: it is this toolchain's own step, not a standard one.

**A base and its dependents release in lockstep.** The `requires` entry for `daukle/lifecycle`
is a url and a sha256, so there is no range and no resolution: any lifecycle release that
changes `lib/names` needs a new release of THIS plugin to adopt it. That is the price of a
transitive pin and it is deliberate.

**No task declares `partOf`.** No plugin in this org declares `build`, and a `partOf` naming an
undeclared task is an error naming both, which would make this plugin unusable standalone. Wire it
up yourself:

```toml
[tasks.build]
dependsOn = ["cmake:build"]
```

Both the configure-time `-DCMAKE_BUILD_TYPE` and `--config` at build are always passed, and
exactly one takes effect: a single-config generator honours the first and ignores the second, a
multi-config generator does the reverse.

## Tests

`test/cases.sh` runs every directory under `test/cases/` against a real daukle, because this
plugin's output is a generated file daukle writes and a real CMake consumes, and a stub of either
would be testing the stub.

- a case with `expected/` must sync cleanly and match every file in it, byte for byte
- a case with `expect-error.txt` must fail with a message carrying that clause
- a case with `task.txt` runs that task, and asserts `produces.txt` or `expect-task-error.txt`
- every success case is synced **twice** and must match after both
- a case whose `expected/` is empty is a failure, not a pass
- a case with `setup.sh` runs it in the sandbox first, so a manifest can carry a digest of
  something the case builds at test time rather than one committed beside it; a `migrate` case's may exit
  77 where the host cannot make what the case needs, which counts as a skip
- a case with a `migrate` marker holds a CMake project instead of a manifest: it runs `daukle migrate`
  against the plugin served from a local catalog and asserts `expect-exit.txt` (0 migrated and
  proved, 3 blocked, 4 the proof failed), `expect-output.txt`, and `expect-manifest.txt`, whose
  paragraphs must each appear within one table of the written `daukle.toml` (a `!` line must not);
  `after-migrate` then runs each listed task on the migrated project and checks
  `expect-after-output.txt`; on Windows `expect-exit.windows.txt` and `expect-output.windows.txt` stand in
  for the files they name, where CMake gives a target files it has on no other host

A fixture a case digests must be written **outside** the sandbox, because daukle refuses a
generated file that carries the project root and the url lands in `CMakeLists.txt` verbatim. The
root is matched as a substring, so a name merely suffixed with the sandbox's still carries it.

```sh
DAUKLE=/path/to/daukle sh test/cases.sh
```

The task cases provision a real CMake and need a compiler on the host, so they run by default only
on Linux. Elsewhere they are opt-in:

```sh
DAUKLE=/path/to/daukle DAUKLE_CMAKE_E2E=1 sh test/cases.sh
```

**Read the skip count, not only the failure count.** A skip that is invisible in a summary is a
green run that tested nothing.

`.gitattributes` pins `* -text`, and it is load bearing rather than tidy. daukle writes LF on every
platform, so a checkout under `core.autocrlf=true` rewrites the fixtures and the byte-exact cases
fail on Windows for a reason that has nothing to do with the plugin.

## Migration

`daukle migrate` turns a CMake project into a `[toolchains.cmake]` block and deletes its CMake files
once the result is proved (`D-280`; the design is `docs`' `superpowers/specs/2026-11-11-cmake-migrator-design.md`).

1. **It reads the project once.** CMake 4.4 configures the project's own `CMakeLists.txt` into
   `build/daukle/<instance>/migrate-read` with a file API query, which reports every target as
   evaluated, after each `add_subdirectory`, `option`, `if`, function and `foreach` has run. A
   project declaring tests is also built there, because a multi-config generator names a test's
   program only once it is built. The project's own CMake files run here, and again only when step 4 needs to
   know how a test behaved before.
2. **It translates** each target into a `targets` entry with its effective sources, includes,
   defines and compile options, all `PRIVATE`, CMake's own default flags left out; a link to an
   imported target becomes a `findPackages` entry, an interface library is folded into the targets
   that use it, and `add_test` entries become `tests`. A dependency `add_dependencies` adds on a
   target it carries becomes `dependsOn`, an argument that is a target's file becomes `{ target }`
   (with the `<word>=` before it as its `prefix`), and a test running CMake itself becomes
   `program = "cmake"` when it runs a project script with `-P` or one of CMake's `-E` commands that start
   no other program. The floor is the root file's own
   `cmake_minimum_required`, and the version is always `4.4`.
3. **It proves the build is the same** through core: both builds are described as a plan of their targets and
   tests, and core compares the two byte for byte, naming the lines that differ.
4. **It proves the project still works in a clean copy**, before anything moves (`lib/clean_copy.lua`, the task
   `cmake:plan.clean-copy`, which only a migration runs). A new directory in the system's temporary one gets what the
   project keeps: in a git tree the files git tracks, as they are on disk, and otherwise every file but those of a
   build; never the CMake files that move aside, and nothing of the old build or of daukle's own directory but the
   generated `CMakeLists.txt`. When git is missing or does not answer for a project that has a `.git`, every file is
   copied and a line says so. A source the manifest names and the copy lacks ends the migration, since `file(GLOB)`
   would pass over it. That copy is configured and built, and every test of the manifest runs there, in the order the
   project declares them. When one fails, every test of the old build runs too, because one may need what an earlier
   one left; one that passed there ends the migration with exit `4`, named with what it could not find, and nothing
   moves. The copy is deleted either way, and one a killed migration left goes with the next. No option skips this.
   **So a migration runs the project's tests, and after a failure a second time in the project's own old build**: a
   test that changes something outside its folder does it then as well. The generated build is built in the copy alone,
   so what is added is one run of the tests.

The old CMake files then move to `build/daukle/migrate/old`.

**Every `option` is frozen** at the value the read configured with, and **install rules are not
migrated**; both are printed as `daukle migrate: migrator cmake: ...` lines and do not block
(`D-280`, 2026-11-11). **It blocks**, naming the file and the target, on a generated source, a
source or include outside the project or written by a configure, a
`UTILITY` target, a `FetchContent` target, per-source settings, a value holding a character this
plugin refuses, a `VERSION` or `SOVERSION` of a shared library or program, a command a target runs around its
build (`add_custom_command(TARGET)`), an interface library declared outside the project, and a test property it
does not declare (`RESOURCE_LOCK`, `PROCESSORS` and the rest).

**A test or run target is carried only when the migration understands everything it names**; what it does not
understand blocks, naming the test, the thing and what to do. Each argument, environment value and working
directory is compared with what the old build held after its configure, with the CMake files that move aside, with
where the targets are built, and with the paths of this machine. Each CMake script a test runs is read together
with every script it includes or runs, and it must start no project, need no file that moves aside, and start no
program the migration cannot follow. A tool of the machine has no form in the manifest, so a test that needs one
blocks until it finds the tool itself.

**The answer can differ from one machine to the next.** Whether a text such as `/data/v1` is a path is asked of the
machine that migrates: it blocks where `/data` exists and is carried as text where it does not. A value that is no
path, such as a host name or a user's name a variable took from the machine, is carried as it was here.

**What neither the reading nor the clean copy shows**: a run target, which nothing runs; a project without tests, of
which only the build is proved; a test that expects a failure and now gets it for another reason; and, outside a git
tree, a file the configure writes into the source tree.

**A CMake file of another repository is never moved aside.** A directory above one that holds a `.git` of its own, or
a link that leads out of the project, blocks once by name, because such a directory cannot yet be carried as a
dependency. The project's own `.git` does not count.

Exit codes: `0` migrated and proved, `3` blocked, `4` not proved, `1` the read failed. After a `4` nothing has moved and
`daukle.toml` is left to look at; delete it before trying again.

## Limits

CMake picks the compiler unless `compiler` provisions one, and the generated `CMakeLists.txt`
prints which on every configure, id, version and path (`D-186`). CMake prints its own
identification line only when it first detects the compiler, measured on 4.4: a second configure
from the same cache prints none, which `names-the-compiler-on-a-cached-configure` proves with the
harness's `rerun` marker.

**One generated file, so no `add_subdirectory`.** A large CMake project is organised as a
`CMakeLists.txt` per directory and this generates one. Targets are flat.

**No loop.** daukle core's own build adds one test executable per source file with a CMake
`foreach`; expressing that here is one declared target per binary. Buildable in shape, verbose in
practice.

**No install, export or package.** Unmodelled and unmeasured.

**Two CMake lines are pinned, not every release.** The e2e cases provision one; `test/pins.sh`
covers every row of every release against the `cmake-<version>-SHA-256.txt` Kitware publishes, and
**fails when a release does not parse to exactly six host rows** rather than skipping what it could
not read.
