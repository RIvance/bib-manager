import Lean.Data.Json

namespace Refs
open Lean

/-- Field values retain the BibLaTeX expression, including its delimiters. -/
structure Metadata where
  citationKey : String
  entryType : String
  fields : Json
  deriving Inhabited, BEq

instance : ToJson Metadata where
  toJson m := Json.mkObj [("citation_key", m.citationKey), ("entry_type", m.entryType), ("fields", m.fields)]

instance : FromJson Metadata where
  fromJson? j := do
    return ⟨← j.getObjValAs? String "citation_key", ← j.getObjValAs? String "entry_type", ← j.getObjVal? "fields"⟩

@[extern "refs_bib"] private opaque convert (input : @& String) (operation : UInt8) : IO String

def decodeJson [FromJson α] (s : String) : IO α :=
  IO.ofExcept (Json.parse s >>= fromJson?)

def parseBibliography (s : String) : IO (Array Metadata) := do
  decodeJson (← convert s 0)

structure ImportIssue where
  line : Nat
  message : String
  deriving FromJson

structure ImportReport where
  entries : Array Metadata
  issues : Array ImportIssue
  deriving FromJson

/-- Resolve shared string macros and diagnose individual records during bulk import. -/
def readImport (s : String) : IO ImportReport := do
  decodeJson (← convert s 3)

def serializeBibliography (entries : Array Metadata) : IO String :=
  convert (toJson entries).compress 1

/-- Validate the expressions and compute human-readable fields when saving to SQLite. -/
def describeEntries (entries : Array Metadata) : IO (Array Json) := do
  decodeJson (← convert (toJson entries).compress 2)

def fieldText (expression : String) : String :=
  if expression.startsWith "{" && expression.endsWith "}" then
    (expression.drop 1 |>.dropEnd 1).toString
  else expression

def Metadata.field (m : Metadata) (name : String) : String :=
  fieldText ((m.fields.getObjValAs? String name).toOption.getD "")

def Metadata.title (m : Metadata) : String :=
  let title := m.field "title"
  if title.isEmpty then m.citationKey else title

def Metadata.year (m : Metadata) : String :=
  let year := m.field "year"
  if year.isEmpty then ((m.field "date").take 4).toString else year

end Refs
