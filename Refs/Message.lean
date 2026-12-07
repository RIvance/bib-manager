import Init.System.FilePath

namespace Refs

inductive LibraryAction where
  | create
  | openFolder
  | backup
  deriving BEq

inductive CollectionAction where
  | create
  | rename
  | delete
  | move (parent : String)
  deriving BEq

inductive ReferenceAction where
  | edit
  | editBib
  | copyKey
  | copyBib
  | exportOne
  | trash
  | restore
  | purge
  | attach
  | openPreferred
  | membership (collection : String)
  | openFile (id : String)
  | detach (id : String)
  | prefer (id : String)

inductive DropArea where
  | navigator
  | references
  deriving BEq

inductive Message where
  | quit
  | library (action : LibraryAction)
  | collection (action : CollectionAction)
  | reference (id : String) (action : ReferenceAction)
  | newReference
  | importFile
  | paste
  | exportScope
  | selectScope (key : String)
  | selectReference (id : String)
  | search (text : String)
  | focusSearch
  | toggleNavigator
  | toggleInspector
  | fileReference (ref collection : String)
  | dropFile (area : DropArea) (path : System.FilePath) (row : Option String)

end Refs
