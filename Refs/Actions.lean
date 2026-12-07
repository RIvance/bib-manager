import Refs.Window

namespace Refs
open Lean System

private def askName (window : Gtk.Window Message) (title label initial : String) : IO (Option String) := do
  return (← window.form title #v[(label, initial)]).map (·[0])

private def editReference (ui : Browser) (s : BrowserState) (old : Option Reference) : IO BrowserState := do
  let m := (old.map (·.metadata)).getD ⟨"", "article", Json.mkObj []⟩
  let names := #v["Citation Key", "Entry Type", "Title", "Authors", "Year"]
  let mut values := #v[m.citationKey, m.entryType, m.field "title", m.field "author", m.field "year"]
  repeat
    let title := if old.isSome then "Edit Reference" else "New Reference"
    let some input ← ui.window.form title (names.zip values) | return s
    values := input
    try
      let mut fields ← IO.ofExcept m.fields.getObj?
      for (name, text) in #["title", "author", "year"].zip (values.toArray.extract 2 5) do
        if text != m.field name then
          fields := if text.isEmpty then fields.erase name else fields.insert name (.str ("{" ++ text ++ "}"))
      let edited : Metadata := ⟨values[0].trimAscii.toString, values[1].trimAscii.toString, .obj fields⟩
      if let some previous := old then
        s.library.update previous.id edited
        return s
      s.library.insert #[edited] s.scope
      let rows ← s.library.references s.scope
      return { s with selected := ((rows.find? (·.metadata.citationKey == edited.citationKey)).map (·.id)).getD "" }
    catch err => ui.window.message "Could not save reference" err.toString
  return s

private def editBib (window : Gtk.Window Message) (lib : Library) (ref : Reference) : IO Unit := do
  let mut text ← serializeBibliography #[ref.metadata]
  repeat
    let some values ← window.form "Edit BibLaTeX" #v[("Entry", text)] (some 0) | return
    text := values[0]
    try
      let entries ← parseBibliography text
      let #[entry] := entries | throw (IO.userError "Enter exactly one reference.")
      lib.update ref.id entry
      return
    catch err => window.message "Could not save entry" err.toString

private def importEntries (ui : Browser) (s : BrowserState) (text : String) : IO Unit := do
  let report ← readImport text
  if report.entries.isEmpty && report.issues.isEmpty then throw (IO.userError "No bibliography entries found.")
  let mut issues := report.issues.map fun issue => s!"Line {issue.line} · {issue.message}"
  let mut keys := Std.HashSet.ofArray (← s.library.keys)
  let mut batch := #[]
  for entry in report.entries do
    let mut key := entry.citationKey
    if keys.contains key then
      repeat
        let some renamed ← askName ui.window s!"Duplicate citation key · {entry.title}"
          "New key (leave blank to skip)" key | return
        key := renamed.trimAscii.toString
        if key.isEmpty then
          issues := issues.push s!"{entry.citationKey} · Skipped duplicate"
          break
        unless keys.contains key do
          try
            discard <| serializeBibliography #[{ entry with citationKey := key }]
            break
          catch err => ui.window.message "Invalid replacement key" err.toString
    unless key.isEmpty do
      keys := keys.insert key
      batch := batch.push { entry with citationKey := key }
  let inserted := Std.HashSet.ofArray (← s.library.insertImport batch s.scope)
  for entry in batch do
    unless inserted.contains entry.citationKey do
      issues := issues.push s!"{entry.citationKey} · Key was added to the library during import"
  unless issues.isEmpty do
    ui.window.report s!"Imported {inserted.size} · Skipped {issues.size}" (String.intercalate "\n" issues.toList)

private def exportEntries (ui : Browser) (s : BrowserState) (one : Option Reference) : IO Unit := do
  let entries ← match one with
    | some ref => pure #[ref.metadata]
    | none => Array.map Reference.metadata <$> s.library.references s.scope
  let suggested := (one.map (·.metadata.citationKey)).getD s.scopeTitle
  let some path ← ui.window.choose "Export Bibliography" .saveFile (suggested ++ ".bib") | return
  s.library.exportTo path entries

private def libraryAction (ui : Browser) (s : BrowserState) (action : LibraryAction) : IO BrowserState := do
  let window := ui.window
  if action == .openFolder then
    let some path ← window.choose "Open Library Folder" .folder | return s
    let lib : Library := ⟨path⟩
    unless ← lib.database.pathExists do throw (IO.userError "This folder contains no LeanRefs library.")
    return { s with library := ← Library.openDir path, scope := .library, selected := "" }
  let backup := action == .backup
  let title := if backup then "Back Up Library" else "New Library"
  let some parent ← window.choose (title ++ " · Choose Parent Folder") .folder | return s
  let some folder ← askName window title "Folder name" (if backup then "Library Backup" else "Untitled Library")
    | return s
  if backup then
    let path ← s.library.backup parent folder
    window.message "Backup complete" path.toString
    return s
  unless (FilePath.mk folder).fileName == some folder && ![".", "..", ""].contains folder do
    throw (IO.userError "Enter a folder name.")
  let directory := parent / folder
  IO.FS.createDir directory
  return { s with library := ← Library.openDir directory, scope := .library, selected := "" }

private def collectionAction (ui : Browser) (s : BrowserState) (action : CollectionAction) : IO BrowserState := do
  let parent := match s.scope with | .collection id => id | _ => ""
  match action with
  | .create =>
    if let some name ← askName ui.window "New Collection" "Name" "" then s.library.newCollection name parent
  | .rename =>
    if let some name ← askName ui.window "Rename Collection" "Name" s.scopeTitle then
      s.library.renameCollection parent name
  | .move destination => s.library.moveCollection parent destination
  | .delete =>
    let detail := s!"Delete {s.scopeTitle} and its subcollections? References stay in the library."
    if ← ui.window.confirm "Delete collection?" detail then
      s.library.deleteCollection parent
      return { s with scope := .library }
  return s

private def referenceAction
  (ui : Browser) (s : BrowserState) (ref : Reference) (action : ReferenceAction) : IO BrowserState
:= do
  let lib := s.library
  let window := ui.window
  match action with
  | .edit => return ← editReference ui s (some ref)
  | .editBib => editBib window lib ref
  | .copyKey => window.copy ref.metadata.citationKey
  | .copyBib => window.copy (← serializeBibliography #[ref.metadata])
  | .exportOne => exportEntries ui s (some ref)
  | .restore => lib.trash ref.id false
  | .trash => lib.trash ref.id true
  | .purge =>
    if ← window.confirm "Delete permanently?" s!"Delete {ref.title} and its managed attachments?" then lib.purge ref.id
  | .attach =>
    if let some path ← window.choose "Attach File" .openFile then lib.attach ref.id path
  | .openPreferred =>
    if let some file := (← lib.files ref.id)[0]? then window.openFile (← lib.filePath file)
  | .membership id => lib.setMembership ref.id id (!(← lib.memberships ref.id).contains id)
  | .prefer id => lib.prefer ref.id id
  | .openFile id =>
    if let some file := (← lib.files ref.id).find? (·.id == id) then window.openFile (← lib.filePath file)
  | .detach id =>
    if let some file := (← lib.files ref.id).find? (·.id == id) then
      if ← window.confirm "Detach file?" s!"Remove the managed copy of {file.name}?" then lib.detach ref.id file
  return s

private def requireActive (scope : Scope) : IO Unit := do
  if scope == .trash then throw (IO.userError "Choose the library or a collection outside the Trash.")

def Browser.dispatch (ui : Browser) (s : BrowserState) (message : Message) : IO BrowserState := do
  match message with
  | .quit => return s
  | .selectReference id =>
    let next := { s with selected := id }
    ui.showSelection next
    return next
  | .focusSearch =>
    ui.searchEntry.focus
    return s
  | .toggleNavigator =>
    ui.navigator.setVisible (!s.showsNavigator)
    return { s with showsNavigator := !s.showsNavigator }
  | .toggleInspector =>
    ui.inspectorPanel.setVisible (!s.showsInspector)
    return { s with showsInspector := !s.showsInspector }
  | .selectScope key =>
    if key.isEmpty then return s
    return ← ui.refresh { s with scope := Scope.fromKey key, selected := "" }
  | .search text => return ← ui.refresh { s with search := text }
  | .library action => return ← ui.refresh (← libraryAction ui s action)
  | .collection action => return ← ui.refresh (← collectionAction ui s action)
  | .reference id action =>
    let some ref := s.references.find? (·.id == id) | return s
    return ← ui.refresh (← referenceAction ui s ref action)
  | .fileReference ref key =>
    let dest := Scope.fromKey key
    if dest == .unfiled then
      unless ← ui.window.confirm "Move to Unfiled Items?" "Remove this reference from all its collections?" do return s
    s.library.fileReference ref dest
  | .dropFile area path row =>
    let scope := if area == .navigator then (row.map Scope.fromKey).getD s.scope else s.scope
    requireActive scope
    if path.extension.map String.toLower == some "bib" then
      importEntries ui { s with scope } (← IO.FS.readFile path)
    else if area == .references && s.references.any (fun ref => some ref.id == row) then
      if let some id := row then s.library.attach id path
    else throw (IO.userError "Drop an attachment on a reference, or import a .bib file.")
  | .exportScope => exportEntries ui s none
  | .newReference =>
    requireActive s.scope
    return ← ui.refresh (← editReference ui s none)
  | .importFile =>
    requireActive s.scope
    if let some path ← ui.window.choose "Import Bibliography" .openFile then
      importEntries ui s (← IO.FS.readFile path)
  | .paste =>
    requireActive s.scope
    if let some input ← ui.window.form "Paste Bibliography" #v[("BibLaTeX", "")] (some 0) then
      importEntries ui s input[0]
  ui.refresh s

end Refs
