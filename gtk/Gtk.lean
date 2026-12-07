/-! Typed GTK4 widgets and messages for a single-window event loop. -/
namespace Gtk

inductive Kind where
  | window
  | box
  | search
  | table (columns : Nat)

private opaque widgetType (message : Type) (kind : Kind) : NonemptyType

/-- A GTK-owned widget. Its kind and the application's message type are indices.
The native value holds a weak reference. Removing a widget invalidates its handle. -/
def Widget (message : Type) (kind : Kind) : Type := (widgetType message kind).type

abbrev Window (message : Type) := Widget message .window
abbrev Box (message : Type) := Widget message .box
abbrev SearchEntry (message : Type) := Widget message .search
abbrev Table (message : Type) (columns : Nat) := Widget message (.table columns)

private abbrev Handler (message : Type) := String → String → message

private structure Pending (message : Type) where
  decode : Handler message
  value : String
  target : String

@[extern "lean_gtk_window"] private opaque openWindow (title : @& String) (width height : UInt32) : IO (Window msg)
@[extern "lean_gtk_root"] private opaque rootBox (window : @& Window msg) : IO (Box msg)
@[extern "lean_gtk_destroy"] private opaque closeWindow (window : @& Window msg) : IO Unit
@[extern "lean_gtk_present"] opaque Window.present (window : @& Window msg) : IO Unit
@[extern "lean_gtk_next"] private opaque next (window : @& Window msg) : IO (Option (Pending msg))
@[extern "lean_gtk_box"] private opaque newBox (parent : @& Box msg) (vertical : Bool) (gap pad : UInt32) : IO (Box msg)
@[extern "lean_gtk_scroll"] opaque Box.scroll (parent : @& Box msg) : IO (Box msg)
@[extern "lean_gtk_split"] opaque Box.split (parent : @& Box msg) (position : UInt32) : IO (Box msg × Box msg)
@[extern "lean_gtk_visible"] opaque Box.setVisible (box : @& Box msg) (visible : Bool) : IO Unit
@[extern "lean_gtk_clear"] opaque Box.clear (box : @& Box msg) : IO Unit
@[extern "lean_gtk_label"] opaque Box.label (parent : @& Box msg) (text : @& String) (style : @& String := "") : IO Unit
@[extern "lean_gtk_menu"] opaque Box.menu (parent : @& Box msg) (title : @& String) : IO (Box msg)
@[extern "lean_gtk_focus"] opaque SearchEntry.focus (entry : @& SearchEntry msg) : IO Unit

@[extern "lean_gtk_button"] private opaque buttonImpl
  (box : @& Box msg) (title : @& String) (f : @& Handler msg) : IO Unit
@[extern "lean_gtk_search"] private opaque searchImpl
  (box : @& Box msg) (placeholder : @& String) (f : @& Handler msg) : IO (SearchEntry msg)
@[extern "lean_gtk_shortcut"] private opaque shortcutImpl
  (window : @& Window msg) (keys : @& String) (f : @& Handler msg) : IO Unit
@[extern "lean_gtk_table"] private opaque tableImpl {n : @& Nat}
  (box : @& Box msg) (titles : @& Vector String n) (select activate : @& Handler msg) (headers : Bool) :
  IO (Table msg n)
@[extern "lean_gtk_rows"] private opaque replaceRows {n : @& Nat}
  (table : @& Table msg n) (rows : @& Array (Array String)) (selection : @& String) : IO Unit
@[extern "lean_gtk_drag_to"] private opaque dragImpl {n m : @& Nat}
  (source : @& Table msg n) (dest : @& Table msg m) (f : @& Handler msg) : IO Unit
@[extern "lean_gtk_accept_files"] private opaque dropImpl {n : @& Nat}
  (table : @& Table msg n) (f : @& Handler msg) : IO Unit

/-- Release the widget tree on the GTK thread, including when the application raises an IO error. -/
def withWindow (title : String) (width height : UInt32) (run : Window msg → Box msg → IO α) : IO α := do
  let window ← openWindow title width height
  try run window (← rootBox window) finally closeWindow window

/-- Dispatch on the Lean side of the event loop. Closing the window yields none. -/
def Window.nextMessage (window : Window msg) : IO (Option msg) := do
  return (← next window).map fun event => event.decode event.value event.target

def Box.row (box : Box msg) (gap pad : UInt32 := 0) := newBox box false gap pad
def Box.column (box : Box msg) (gap pad : UInt32 := 0) := newBox box true gap pad

def Box.button (box : Box msg) (title : String) (clicked : msg) :=
  buttonImpl box title fun _ _ => clicked

def Box.search (box : Box msg) (placeholder : String) (changed : String → msg) :=
  searchImpl box placeholder fun text _ => changed text

def Window.shortcut (window : Window msg) (keys : String) (pressed : msg) :=
  shortcutImpl window keys fun _ _ => pressed

def Box.table
  (box : Box msg) (titles : Vector String n) (select activate : String → msg) (headers := true) : IO (Table msg n)
:= tableImpl box titles (fun key _ => select key) (fun key _ => activate key) headers

structure TableRow (columns : Nat) where
  key : String
  cells : Vector String columns

def Table.replace (table : Table msg n) (rows : Array (TableRow n)) (selectedKey := "") :=
  replaceRows table (rows.map fun row => #[row.key] ++ row.cells.toArray) selectedKey

def Table.dragTo (source : Table msg n) (dest : Table msg m) (drop : String → String → msg) :=
  dragImpl source dest drop

def Table.acceptFiles (table : Table msg n) (drop : System.FilePath → Option String → msg) :=
  dropImpl table fun path key => drop path (if key.isEmpty then none else some key)

inductive FileMode where
  | openFile
  | saveFile
  | folder

@[extern "lean_gtk_choose"] private opaque chooseImpl
  (window : @& Window msg) (title : @& String) (mode : UInt8) (suggested : @& String) : IO (Option String)
@[extern "lean_gtk_form"] private opaque formImpl
  (window : @& Window msg) (title : @& String) (labels values : @& Array String) (multiline : UInt32) :
  IO (Option (Array String))
@[extern "lean_gtk_message"] private opaque messageImpl
  (window : @& Window msg) (title body : @& String) (confirm : Bool) : IO Bool
@[extern "lean_gtk_launch"] private opaque launchImpl (window : @& Window msg) (path : @& String) : IO Unit
@[extern "lean_gtk_copy"] opaque Window.copy (window : @& Window msg) (text : @& String) : IO Unit

def Window.choose
  (window : Window msg) (title : String) (mode : FileMode) (suggested := "") : IO (Option System.FilePath)
:= do
  let tag := match mode with | .openFile => 0 | .saveFile => 1 | .folder => 2
  return (← chooseImpl window title tag suggested).map System.FilePath.mk

def Window.form
  (window : Window msg) (title : String) (fields : Vector (String × String) n) (multiline : Option (Fin n) := none) :
  IO (Option (Vector String n))
:= do
  let index := multiline.map (fun i => i.val.toUInt32) |>.getD 0xffffffff
  let some values ← formImpl window title (fields.toArray.map Prod.fst) (fields.toArray.map Prod.snd) index
    | return none
  if h : values.size = n then return some ⟨values, h⟩
  throw (IO.userError "GTK returned an unexpected number of form fields.")

def Window.message (window : Window msg) (title body : String) : IO Unit :=
  discard <| messageImpl window title body false

/-- Show a scrollable, selectable plain-text report. -/
@[extern "lean_gtk_report"] opaque Window.report (window : @& Window msg) (title body : @& String) : IO Unit

def Window.confirm (window : Window msg) (title body : String) := messageImpl window title body true
def Window.openFile (window : Window msg) (path : System.FilePath) := launchImpl window path.toString

end Gtk
