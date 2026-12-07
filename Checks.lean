import Refs.Actions

open Refs System

/-! These programs must fail at elaboration, before reaching the GTK runtime. -/
section
variable (box : Gtk.Box Message) (table : Gtk.Table Message 4)
#guard_msgs(drop info) in
#check_failure Gtk.Window.present box
#guard_msgs(drop info) in
#check_failure (0 : Gtk.Box Message)
#guard_msgs(drop info) in
#check_failure table.replace #[⟨"ref", #v["only one column"]⟩]
#guard_msgs(drop info) in
#check_failure box.button "Quit" "quit"
#guard_msgs(drop info) in
#check_failure box.table #v["Title"] Message.search (fun _ => "untyped")
#guard_msgs(drop info) in
#check_failure (fun (window : Gtk.Window Unit) => window.form "Edit" #v[("Title", "")] (some (1 : Fin 2)))
end

private def check (condition : Bool) (message : String) : IO Unit := do
  unless condition do throw (IO.userError message)

private def expectFailure (action : IO α) : IO Unit := do
  let failed ← try
    discard action
    pure false
  catch _ => pure true
  check failed "Expected the operation to fail."

private def fixture :=
  "@string{topic = \"Logic\"}\n@book{church, title=topic # { and {Types}}, author={Church}, year=1940, custom={α}}"

private def libraryChecks (root : FilePath) : IO Unit := do
  let lib ← Library.openDir (root / "library")
  let entries ← parseBibliography fixture
  lib.insert entries
  let ref := (← lib.references .library)[0]!
  check (ref.metadata.title == "Logic and {Types}") "Macro expansion failed."
  let encoded ← serializeBibliography #[ref.metadata]
  check ((← parseBibliography encoded) == entries) "Round trip lost BibLaTeX fields."
  expectFailure (parseBibliography "@book{broken,")
  let renamed := { ref.metadata with citationKey := "church40" }
  lib.update ref.id renamed
  check ((← lib.references .unfiled "CHURCH40")[0]!.id == ref.id) "Edit or search changed identity."
  expectFailure (lib.insert #[{ renamed with citationKey := "new" }, renamed])
  check ((← lib.keys) == #["church40"]) "Conflicting import committed a partial batch."
  lib.newCollection "Logic"
  let parent := (← lib.collections)[0]!
  lib.newCollection "Types" parent.id
  let child := (← lib.collections)[1]!
  expectFailure (lib.moveCollection parent.id child.id)
  lib.moveCollection child.id ""
  lib.moveCollection child.id parent.id
  lib.renameCollection child.id "Type Theory"
  lib.setMembership ref.id child.id true
  check ((← lib.references (.collection child.id)).size == 1) "Missing collection membership."
  check ((← lib.references .unfiled).isEmpty) "Filed reference still listed as unfiled."
  let source := root / "paper.pdf"
  IO.FS.writeFile source "managed bytes"
  lib.attach ref.id source
  IO.FS.removeFile source
  let file := (← lib.files ref.id)[0]!
  check ((← IO.FS.readFile (← lib.filePath file)) == "managed bytes") "Missing managed copy."
  expectFailure (lib.attach ref.id source)
  check ((← (lib.directory / "attachments").readDir).size == 1) "Failed attachment left a directory."
  let backupPath ← lib.backup root "Backup"
  let backup ← Library.openDir backupPath
  check ((← backup.references .library)[0]!.metadata == renamed) "Backup metadata mismatch."
  check ((← IO.FS.readFile (← backup.filePath file)) == "managed bytes") "Backup lost an attachment."
  expectFailure (lib.backup root "Backup")
  expectFailure (lib.backup lib.directory "recursive")
  lib.exportTo (root / "roundtrip.bib") #[renamed]
  check ((← parseBibliography (← IO.FS.readFile (root / "roundtrip.bib"))) == #[renamed]) "Exported file mismatch."
  expectFailure (lib.exportTo lib.database #[renamed])
  IO.FS.writeFile source "second file"
  lib.attach ref.id source
  let second := (← lib.files ref.id)[1]!
  lib.prefer ref.id second.id
  check ((← lib.files ref.id)[0]!.id == second.id) "Preferred attachment did not move to the front."
  lib.trash ref.id true
  check ((← lib.references .library).isEmpty && (← lib.references .trash).size == 1) "Trash scope mismatch."
  lib.trash ref.id false
  check ((← lib.references (.collection child.id)).size == 1) "Restore lost memberships."
  lib.deleteCollection parent.id
  check ((← lib.collections).isEmpty && (← lib.references .unfiled).size == 1) "Nested collection deletion failed."
  let reopened ← Library.openDir lib.directory
  check ((← reopened.references .library)[0]!.id == ref.id) "Reference did not survive reopening."
  lib.trash ref.id true
  lib.purge ref.id
  check ((← lib.references .trash).isEmpty && !(← (← lib.filePath file).pathExists)) "Purge left data behind."
  backup.detach ref.id file
  check ((← backup.files ref.id).isEmpty && !(← (← backup.filePath file).pathExists)) "Detach failed."

private def importChecks (root : FilePath) : IO Unit := do
  let lib ← Library.openDir (root / "import")
  lib.insert (← parseBibliography "@book{existing, title={Original}}")
  lib.newCollection "Imports"
  let collection := (← lib.collections)[0]!
  let source := String.intercalate "\n" [
    "@misc{first, title=topic}", "@book{broken, title {bad}}", "@book{existing, title={Replacement}}",
    "@book{missing, title=undefined}", "@string{topic = {Recovered}}", "@book{last, custom={λ}}"
  ]
  expectFailure (parseBibliography source)
  let report ← readImport source
  check (report.issues.map (·.line) == #[2, 4]) "Wrong source lines in the import report."
  let scope := Scope.collection collection.id
  check ((← lib.insertImport report.entries scope) == #["first", "last"]) "Unexpected imported keys."
  let reopened ← Library.openDir lib.directory
  let filed ← reopened.references scope
  check (filed.map (·.metadata.title) == #["Recovered", "last"]) "Recovered references or membership lost."
  check (filed[1]!.metadata.field "custom" == "λ") "Recovery lost an unknown field."
  let prior ← reopened.references .unfiled
  check (prior.map (·.metadata.title) == #["Original"]) "Import overwrote or filed an existing reference."
  let invalid ← readImport "@book{bad, title=unknown}"
  check (invalid.entries.isEmpty && invalid.issues.size == 1) "All-invalid input lost its diagnostic."

private def widgetChecks (root : FilePath) : IO Unit := do
  let lib ← Library.openDir (root / "ui")
  lib.insert (← parseBibliography fixture)
  let stale ← Gtk.withWindow "Widget checks" 1000 650 fun window box => do
    let ui ← Browser.create window box
    let s ← ui.refresh { library := lib }
    window.present
    let ref := s.references[0]!
    let s ← ui.dispatch s (.selectReference ref.id)
    check (s.selected == ref.id) "Selection did not update the inspector."
    let s ← ui.dispatch s (.search "missing")
    check (s.selected.isEmpty && s.references.isEmpty) "Search retained an invisible selection."
    let s ← ui.dispatch s .toggleInspector
    check (!s.showsInspector) "Inspector stayed open."
    let scratch ← box.column
    let table ← scratch.table #v["Title"] .selectReference .selectReference
    table.replace #[⟨"a", #v["A"]⟩]
    scratch.clear
    expectFailure (table.replace #[])
    return scratch
  expectFailure stale.clear

def main (args : List String) : IO Unit := IO.FS.withTempDir fun root => do
  libraryChecks root
  importChecks root
  IO.println "Library, BibLaTeX, attachment and backup checks passed."
  if args == ["--gtk"] then
    widgetChecks root
    IO.println "GTK window, selection, search and handle checks passed."
