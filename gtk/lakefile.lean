import Lake
open Lake DSL System

package gtk

extern_lib gtkWidgets pkg := do
  let flags ← IO.Process.run { cmd := "pkg-config", args := #["--cflags", "gtk4"] }
  let gtkFlags := (flags.splitToList Char.isWhitespace).toArray.filter (· != "")
  let includes := #["-I" ++ (← getLeanIncludeDir).toString] ++ gtkFlags
  let mut objects := #[]
  for name in #["gtk", "dialogs"] do
    let source ← inputFile (pkg.dir / "native" / (name ++ ".c")) true
    let output := pkg.buildDir / "native" / (name ++ ".o")
    let object ← buildO output source includes #["-fPIC", "-O2", "-Wno-deprecated-declarations"] "cc" do
      addLeanTrace
      for header in #["bridge.h", "lean_io.h"] do
        addTrace (← fetchFileTrace (pkg.dir / "native" / header) true)
      return .nil
    objects := objects.push object
  buildStaticLib (pkg.staticLibDir / nameToStaticLib "gtkWidgets") objects

@[default_target]
lean_lib Gtk
