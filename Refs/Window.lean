import Gtk
import Refs.Message
import Refs.Core.Library

namespace Refs
open Lean

structure Browser where
  window : Gtk.Window Message
  searchEntry : Gtk.SearchEntry Message
  navigator : Gtk.Box Message
  scopes : Gtk.Table Message 1
  collectionMenu : Gtk.Box Message
  heading : Gtk.Box Message
  table : Gtk.Table Message 4
  summary : Gtk.Box Message
  inspectorPanel : Gtk.Box Message
  inspector : Gtk.Box Message

structure BrowserState where
  library : Library
  scope : Scope := .library
  search : String := ""
  selected : String := ""
  references : Array Reference := #[]
  collections : Array Collection := #[]
  showsInspector : Bool := true
  showsNavigator : Bool := true

def BrowserState.selection (s : BrowserState) :=
  s.references.find? fun r => r.id == s.selected

def Scope.key : Scope → String
  | .library => "library"
  | .unfiled => "unfiled"
  | .trash => "trash"
  | .collection id => id

def Scope.fromKey : String → Scope
  | "library" => .library
  | "unfiled" => .unfiled
  | "trash" => .trash
  | id => .collection id

def BrowserState.scopeTitle (s : BrowserState) : String :=
  match s.scope with
  | .library => "Library"
  | .unfiled => "Unfiled Items"
  | .trash => "Trash"
  | .collection id => (s.collections.find? (·.id == id)).map (·.name) |>.getD "Collection"

def Browser.create (window : Gtk.Window Message) (root : Gtk.Box Message) : IO Browser := do
  let toolbar ← root.row 6 8
  let file ← toolbar.menu "File"
  file.button "New Library…" (.library .create)
  file.button "Open Library…" (.library .openFolder)
  file.button "Back Up Library…" (.library .backup)
  file.button "Paste Bibliography…" .paste
  file.button "Quit" .quit
  toolbar.button "Navigator" .toggleNavigator
  toolbar.button "New Reference…" .newReference
  toolbar.button "Import…" .importFile
  toolbar.button "Export…" .exportScope
  let searchEntry ← toolbar.search "Search References" .search
  toolbar.button "Inspector" .toggleInspector
  let (navigator, detail) ← root.split 210
  let (center, inspectorPanel) ← detail.split 650
  let sideHeader ← navigator.column 0 8
  sideHeader.label "Library" "heading"
  let scopes ← navigator.table #v["Collections"] .selectScope .selectScope false
  let sideActions ← navigator.column 0 6
  let collections ← sideActions.menu "Collections"
  let heading ← center.column 2 10
  let table ← center.table #v["Title", "Author", "Year", "Citation Key"] .selectReference
    (fun id => .reference id .openPreferred)
  table.dragTo scopes .fileReference
  table.acceptFiles (.dropFile .references)
  scopes.acceptFiles (.dropFile .navigator)
  let summary ← center.column 0 6
  let inspector ← inspectorPanel.scroll
  let shortcuts : Array (String × Message) := #[
    ("<Control>f", .focusSearch), ("<Control><Shift>n", .newReference), ("<Control>o", (.library .openFolder)),
    ("<Control>i", .importFile), ("<Control>q", .quit)
  ]
  for (keys, action) in shortcuts do window.shortcut keys action
  return ⟨window, searchEntry, navigator, scopes, collections, heading, table, summary, inspectorPanel, inspector⟩

def Browser.showSelection (ui : Browser) (s : BrowserState) : IO Unit := do
  let panel := ui.inspector
  panel.clear
  let some ref := s.selection | panel.label "No Reference Selected" "dim-label"
  let m := ref.metadata
  panel.label ref.title "title-2"
  panel.label m.entryType "dim-label"
  if s.scope == .trash then
    panel.button "Restore" (.reference ref.id .restore)
    panel.button "Delete Permanently…" (.reference ref.id .purge)
  else
    panel.button "Edit Reference…" (.reference ref.id .edit)
    let actions ← panel.menu "Reference Actions"
    actions.button "Edit BibLaTeX…" (.reference ref.id .editBib)
    actions.button "Copy Citation Key" (.reference ref.id .copyKey)
    actions.button "Copy Bibliography" (.reference ref.id .copyBib)
    actions.button "Export Reference…" (.reference ref.id .exportOne)
    actions.button "Move to Trash" (.reference ref.id .trash)
  panel.label "Citation Key" "heading"
  panel.label m.citationKey
  let fields ← IO.ofExcept m.fields.getObj?
  for (key, _) in fields.toList do
    if key != "title" then
      panel.label (if key == "author" then "Authors" else key.capitalize) "heading"
      panel.label (if key == "author" then ref.authors else ref.field key)
  panel.label "Collections" "heading"
  let members ← s.library.memberships ref.id
  for c in s.collections do
    if members.contains c.id then panel.label c.path
  if s.scope != .trash && !s.collections.isEmpty then
    let manage ← panel.menu "Change Collections"
    for c in s.collections do
      let member := members.contains c.id
      manage.button ((if member then "Remove from " else "Add to ") ++ c.path) (.reference ref.id (.membership c.id))
  panel.label "Attachments" "heading"
  let attachments ← s.library.files ref.id
  for file in attachments do
    panel.button file.name (.reference ref.id (.openFile file.id))
    if s.scope != .trash then
      let actions ← panel.menu "Attachment Actions"
      if attachments[0]?.map (·.id) != some file.id then
        actions.button "Make Preferred" (.reference ref.id (.prefer file.id))
      actions.button "Detach…" (.reference ref.id (.detach file.id))
  if s.scope != .trash then panel.button "Attach File…" (.reference ref.id .attach)

def Browser.refresh (ui : Browser) (s : BrowserState) : IO BrowserState := do
  let collections ← s.library.collections
  let references ← s.library.references s.scope s.search
  let selected := if references.any (·.id == s.selected) then s.selected else ""
  let s := { s with collections, references, selected }
  ui.collectionMenu.clear
  ui.collectionMenu.button "New Collection…" (.collection .create)
  if let .collection id := s.scope then
    ui.collectionMenu.button "Rename Collection…" (.collection .rename)
    let move ← ui.collectionMenu.menu "Move Collection"
    move.button "Library" (.collection (.move ""))
    for c in collections do
      if c.id != id then move.button c.path (.collection (.move c.id))
    ui.collectionMenu.button "Delete Collection…" (.collection .delete)
  let scopes : Array (Gtk.TableRow 1) := #[
    ⟨"library", #v["Library"]⟩, ⟨"unfiled", #v["Unfiled Items"]⟩, ⟨"trash", #v["Trash"]⟩
  ]
  ui.scopes.replace (scopes ++ collections.map fun c => ⟨c.id, #v[c.path]⟩) s.scope.key
  ui.heading.clear
  ui.heading.label s.scopeTitle "title-2"
  ui.heading.label (s.library.directory.fileName.getD s.library.directory.toString) "dim-label"
  ui.table.replace (references.map fun r =>
    let m := r.metadata
    ⟨r.id, #v[r.title, r.authors, m.year, m.citationKey]⟩) selected
  ui.summary.clear
  let count := references.size
  let label := if s.search.isEmpty then
    if count == 0 then "No References" else if count == 1 then "1 Reference" else s!"{count} References"
  else s!"{count} {if count == 1 then "result" else "results"} in {s.scopeTitle}"
  ui.summary.label label "dim-label"
  ui.showSelection s
  return s

end Refs
