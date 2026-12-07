import Refs.Actions

open System Refs

private def defaultLibrary : IO FilePath := do
  if let some dir ← IO.getEnv "XDG_DATA_HOME" then
    if !dir.isEmpty then return FilePath.mk dir / "leanrefs"
  let some home ← IO.getEnv "HOME" | throw (IO.userError "Set HOME or supply a library folder.")
  return FilePath.mk home / ".local" / "share" / "leanrefs"

def main (args : List String) : IO UInt32 := do
  if args == ["--help"] then
    IO.println "Usage: leanrefs [LIBRARY_FOLDER]"
    return 0
  let dir ← match args with
    | [] => defaultLibrary
    | [path] => pure (FilePath.mk path)
    | _ => throw (IO.userError "Usage: leanrefs [LIBRARY_FOLDER]")
  let library ← Library.openDir dir
  Gtk.withWindow "LeanRefs" 1220 740 fun window root => do
    let ui ← Browser.create window root
    let mut state ← ui.refresh { library }
    window.present
    repeat
      let some message ← window.nextMessage | break
      if let .quit := message then break
      try state ← ui.dispatch state message
      catch err => window.message "LeanRefs" err.toString
  return 0
