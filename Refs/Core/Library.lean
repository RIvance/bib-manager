import Refs.Core.Bibliography

namespace Refs
open Lean System

structure Library where
  directory : FilePath
  deriving Inhabited

structure Statement where
  sql : String
  parameters : Array String := #[]

abbrev Rows := Array (Array String)

@[extern "refs_sql"] private opaque execute (path : @& String) (batch : @& Array Statement) (write : Bool) : IO Rows
@[extern "refs_copy_file"] private opaque copyFile (source dest : @& String) : IO Unit
@[extern "refs_write_text"] private opaque writeText (path text : @& String) : IO Unit

def Library.database (lib : Library) := lib.directory / "leanrefs.sqlite"

private def Library.batch (lib : Library) (statements : Array Statement) (write := true) :=
  execute lib.database.toString statements write

private def checkedRows (columns : Nat) (rows : Rows) : IO (Array (Vector String columns)) :=
  rows.mapM fun row =>
    if h : row.size = columns then pure ⟨row, h⟩
    else throw (IO.userError s!"SQLite returned {row.size} columns, expected {columns}.")

private def Library.query (lib : Library) (columns : Nat) (sql : String) (args : Array String := #[]) := do
  checkedRows columns (← lib.batch #[⟨sql, args⟩] false)

private def Library.change (lib : Library) (sql : String) (args : Array String := #[]) : IO Unit :=
  discard <| lib.batch #[⟨sql, args⟩]

def Library.openDir (dir : FilePath) : IO Library := do
  IO.FS.createDirAll dir
  let lib : Library := ⟨← IO.FS.realPath dir⟩
  let schema := #[
    "CREATE TABLE IF NOT EXISTS refs(
       id TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))), key TEXT UNIQUE NOT NULL,
       metadata TEXT NOT NULL, trash INTEGER NOT NULL DEFAULT 0)",
    "CREATE TABLE IF NOT EXISTS collections(
       id TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))), name TEXT NOT NULL,
       parent TEXT REFERENCES collections ON DELETE CASCADE)",
    "CREATE UNIQUE INDEX IF NOT EXISTS collection_names ON collections(ifnull(parent,''),name)",
    "CREATE TABLE IF NOT EXISTS members(
       ref TEXT REFERENCES refs ON DELETE CASCADE, collection TEXT REFERENCES collections ON DELETE CASCADE,
       PRIMARY KEY(ref,collection))",
    "CREATE TABLE IF NOT EXISTS files(
       id TEXT PRIMARY KEY, ref TEXT NOT NULL REFERENCES refs ON DELETE CASCADE, name TEXT NOT NULL)",
    "CREATE TABLE IF NOT EXISTS preferred(
       ref TEXT PRIMARY KEY REFERENCES refs ON DELETE CASCADE,
       file TEXT NOT NULL REFERENCES files ON DELETE CASCADE)"
  ]
  discard <| lib.batch (schema.map fun sql => ⟨sql, #[]⟩)
  IO.FS.createDirAll (lib.directory / "attachments")
  return lib

inductive Scope
  | library
  | unfiled
  | trash
  | collection (id : String)
  deriving BEq, Inhabited

structure Reference where
  id : String
  metadata : Metadata
  display : Json
  deriving Inhabited

def Reference.title (r : Reference) :=
  (r.display.getObjValAs? String "title").toOption.getD r.metadata.title

def Reference.authors (r : Reference) : String := Id.run do
  let some authors := (r.display.getObjValAs? (Array Json) "authors").toOption | return r.metadata.field "author"
  let names := authors.map fun author => Id.run do
    let part := fun key => (author.getObjValAs? String key).toOption.getD ""
    let name := String.intercalate " " ([part "given_name", part "prefix", part "family_name"].filter (· != ""))
    return String.intercalate ", " ([name, part "suffix"].filter (· != ""))
  return if names.isEmpty then r.metadata.field "author" else String.intercalate "; " names.toList

def Reference.field (r : Reference) (key : String) : String :=
  let text := r.display.getObjVal? "field_texts" >>= fun fields => fields.getObjValAs? String key
  text.toOption.getD (r.metadata.field key)

def Library.references (lib : Library) (scope : Scope) (search := "") : IO (Array Reference) := do
  let (predicate, args) : String × Array String := match scope with
    | .library => ("trash=0", #[])
    | .trash => ("trash=1", #[])
    | .unfiled => ("trash=0 AND NOT EXISTS(SELECT 1 FROM members WHERE ref=refs.id)", #[])
    | .collection id => ("trash=0 AND id IN (SELECT ref FROM members WHERE collection=?)", #[id])
  let rows ← lib.query 2 ("SELECT id, metadata FROM refs WHERE " ++ predicate ++ " ORDER BY key COLLATE NOCASE") args
  let query := search.trimAscii.toString.toLower
  let mut result := #[]
  for row in rows do
    let stored ← IO.ofExcept (Json.parse row[1])
    let m : Metadata ← IO.ofExcept (fromJson? stored)
    if query.isEmpty || (toJson m).compress.toLower.contains query then
      result := result.push ⟨row[0], m, (stored.getObjVal? "structured").toOption.getD Json.null⟩
  return result

def Library.keys (lib : Library) : IO (Array String) := do
  return (← lib.query 1 "SELECT key FROM refs").map fun r => r[0]

private def Library.insertRows
  (lib : Library) (entries : Array Metadata) (scope : Scope) (skipDuplicates : Bool) : IO (Array String)
:= do
  let descriptions ← describeEntries entries
  unless entries.size == descriptions.size do throw (IO.userError "Unexpected number of BibLaTeX descriptions.")
  let conflict := if skipDuplicates then " ON CONFLICT(key) DO NOTHING" else ""
  let insert := "INSERT INTO refs(key,metadata) VALUES(?,?)" ++ conflict ++ " RETURNING key"
  let mut commands := #[]
  for (m, stored) in entries.zip descriptions do
    commands := commands.push ⟨insert, #[m.citationKey, stored.compress]⟩
    if let .collection id := scope then
      -- changes() counts the preceding reference insert, including zero on a key conflict.
      let membership := "INSERT INTO members SELECT id,? FROM refs WHERE key=? AND changes()=1"
      commands := commands.push ⟨membership, #[id, m.citationKey]⟩
  let rows ← checkedRows 1 (← lib.batch commands)
  return rows.map fun row => row[0]

def Library.insert (lib : Library) (entries : Array Metadata) (scope := Scope.library) : IO Unit :=
  discard <| lib.insertRows entries scope false

/-- Return the inserted keys. A key claimed while the import dialog was open is skipped. -/
def Library.insertImport (lib : Library) (entries : Array Metadata) (scope : Scope) : IO (Array String) :=
  lib.insertRows entries scope true

def Library.update (lib : Library) (id : String) (m : Metadata) : IO Unit := do
  let some stored := (← describeEntries #[m])[0]? | throw (IO.userError "Missing BibLaTeX description.")
  lib.change "UPDATE refs SET key=?,metadata=? WHERE id=? AND trash=0" #[m.citationKey, stored.compress, id]

def Library.trash (lib : Library) (id : String) (trashed : Bool) :=
  lib.change "UPDATE refs SET trash=? WHERE id=?" #[if trashed then "1" else "0", id]

structure Collection where
  id : String
  name : String
  path : String
  deriving Inhabited

def Library.collections (lib : Library) : IO (Array Collection) := do
  let rows ← lib.query 3 "WITH RECURSIVE tree(id,name,path) AS (
    SELECT id,name,name FROM collections WHERE parent IS NULL UNION ALL
    SELECT c.id,c.name,tree.path || ' / ' || c.name FROM collections c JOIN tree ON c.parent=tree.id
    ) SELECT id,name,path FROM tree ORDER BY path COLLATE NOCASE"
  return rows.map fun r => ⟨r[0], r[1], r[2]⟩

private def checkedName (name : String) : IO String := do
  let name := name.trimAscii.toString
  if name.isEmpty then throw (IO.userError "Enter a collection name.")
  return name

def Library.newCollection (lib : Library) (name : String) (parent := "") : IO Unit := do
  lib.change "INSERT INTO collections(name,parent) VALUES(?,nullif(?,''))" #[← checkedName name, parent]

def Library.renameCollection (lib : Library) (id name : String) : IO Unit := do
  lib.change "UPDATE collections SET name=? WHERE id=?" #[← checkedName name, id]

def Library.moveCollection (lib : Library) (id parent : String) : IO Unit := do
  let sql := "WITH RECURSIVE descendants(id) AS (
    SELECT ? UNION ALL SELECT c.id FROM collections c JOIN descendants d ON c.parent=d.id
    ) UPDATE collections SET parent=nullif(?,'') WHERE id=? AND ? NOT IN descendants RETURNING id"
  let rows ← lib.batch #[⟨sql, #[id, parent, id, parent]⟩]
  if rows.isEmpty then throw (IO.userError "A collection cannot be moved inside itself or its descendants.")

def Library.deleteCollection (lib : Library) (id : String) :=
  lib.change "DELETE FROM collections WHERE id=?" #[id]

def Library.memberships (lib : Library) (ref : String) : IO (Array String) := do
  return (← lib.query 1 "SELECT collection FROM members WHERE ref=?" #[ref]).map fun r => r[0]

def Library.setMembership (lib : Library) (ref collection : String) (member : Bool) :=
  lib.change (if member then "INSERT OR IGNORE INTO members VALUES(?,?)"
    else "DELETE FROM members WHERE ref=? AND collection=?") #[ref, collection]

def Library.fileReference (lib : Library) (ref : String) (scope : Scope) : IO Unit := do
  let restore : Statement := ⟨"UPDATE refs SET trash=0 WHERE id=?", #[ref]⟩
  match scope with
  | .trash => lib.trash ref true
  | .library => lib.trash ref false
  | .collection id =>
    discard <| lib.batch #[restore, ⟨"INSERT OR IGNORE INTO members VALUES(?,?)", #[ref, id]⟩]
  | .unfiled =>
    discard <| lib.batch #[restore, ⟨"DELETE FROM members WHERE ref=?", #[ref]⟩]

structure Attachment where
  id : String
  name : String
  deriving Inhabited

def Library.files (lib : Library) (ref : String) : IO (Array Attachment) := do
  let rows ← lib.query 2 "SELECT id,name FROM files WHERE ref=?
    ORDER BY id=(SELECT file FROM preferred WHERE ref=files.ref) DESC, rowid" #[ref]
  return rows.map fun r => ⟨r[0], r[1]⟩

def Library.prefer (lib : Library) (ref file : String) :=
  lib.change "INSERT OR REPLACE INTO preferred SELECT ref,id FROM files WHERE ref=? AND id=?" #[ref, file]

/-- Each attachment owns a directory. The original basename provides the MIME extension. -/
def Library.filePath (lib : Library) (file : Attachment) : IO FilePath := do
  unless
    file.id.length == 32 && file.id.toList.all Char.isHexDigit &&
    (FilePath.mk file.name).fileName == some file.name && ![".", "..", ""].contains file.name
  do
    throw (IO.userError "Invalid stored attachment path.")
  return lib.directory / "attachments" / file.id / file.name

def Library.attach (lib : Library) (ref : String) (source : FilePath) : IO Unit := do
  let some name := source.fileName | throw (IO.userError "Choose a file to attach.")
  let rows ← lib.query 1 "SELECT lower(hex(randomblob(16)))"
  let some row := rows[0]? | throw (IO.userError "SQLite did not return an attachment ID.")
  let file : Attachment := ⟨row[0], name⟩
  let dest ← lib.filePath file
  let folder := lib.directory / "attachments" / file.id
  IO.FS.createDir folder
  try
    copyFile source.toString dest.toString
    lib.change "INSERT INTO files(id,ref,name) VALUES(?,?,?)" #[file.id, ref, name]
  catch err =>
    IO.FS.removeDirAll folder
    throw err

private def Library.removeBytes (lib : Library) (file : Attachment) : IO Unit := do
  let path ← lib.filePath file
  if ← path.pathExists then IO.FS.removeFile path
  let dir := lib.directory / "attachments" / file.id
  if ← dir.pathExists then IO.FS.removeDir dir

def Library.detach (lib : Library) (ref : String) (file : Attachment) : IO Unit := do
  let removed ← lib.batch #[⟨"DELETE FROM files WHERE ref=? AND id=? RETURNING id,name", #[ref, file.id]⟩]
  for row in ← checkedRows 2 removed do lib.removeBytes ⟨row[0], row[1]⟩

def Library.purge (lib : Library) (id : String) : IO Unit := do
  let files ← lib.batch #[
    ⟨"SELECT id,name FROM files WHERE ref IN (SELECT id FROM refs WHERE id=? AND trash=1)", #[id]⟩,
    ⟨"DELETE FROM refs WHERE id=? AND trash=1", #[id]⟩
  ]
  for row in ← checkedRows 2 files do lib.removeBytes ⟨row[0], row[1]⟩

def Library.exportTo (lib : Library) (path : FilePath) (entries : Array Metadata) : IO Unit := do
  let some name := path.fileName | throw (IO.userError "Choose a bibliography filename.")
  let dest := (← IO.FS.realPath (path.parent.getD ".")) / name
  let reserved := ["leanrefs.sqlite", "leanrefs.sqlite-wal", "leanrefs.sqlite-shm", "leanrefs.sqlite-journal"]
  if (dest.parent == some lib.directory && reserved.contains name) ||
      (lib.directory / "attachments").components.isPrefixOf dest.components then
    throw (IO.userError "Choose a file outside the managed library data.")
  writeText dest.toString (← serializeBibliography entries)

@[extern "refs_snapshot"] private opaque snapshot (source dest : @& String) : IO Unit

/-- The destination must be a new child of an existing directory outside the library. -/
def Library.backup (lib : Library) (parent : FilePath) (name : String) : IO FilePath := do
  let parent ← IO.FS.realPath parent
  if lib.directory.components.isPrefixOf parent.components then
    throw (IO.userError "Choose a destination outside this library.")
  unless (FilePath.mk name).fileName == some name && ![".", "..", ""].contains name do
    throw (IO.userError "Enter a folder name.")
  let dest : Library := ⟨parent / name⟩
  IO.FS.createDir dest.directory
  try
    snapshot lib.database.toString dest.database.toString
    IO.FS.createDir (dest.directory / "attachments")
    let rows ← dest.query 2 "SELECT id,name FROM files"
    for row in rows do
      let file : Attachment := ⟨row[0], row[1]⟩
      let source ← lib.filePath file
      let target ← dest.filePath file
      IO.FS.createDir (dest.directory / "attachments" / file.id)
      copyFile source.toString target.toString
  catch err =>
    IO.FS.removeDirAll dest.directory
    throw err
  return dest.directory

end Refs
