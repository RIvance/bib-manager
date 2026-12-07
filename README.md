# LeanRefs

LeanRefs is a standalone Linux reference manager written in Lean 4 and GTK4. Its three-pane window follows TinyRefs. The navigator selects a library scope, the center table searches and sorts references, and the inspector edits metadata, collections and attachments.

## Build and run

From this directory on Linux with Nix flakes enabled, build and launch LeanRefs with:

```sh
nix run .
```

Use `nix build` to produce `./result/bin/leanrefs`. Use `nix develop` for a shell with the pinned Lean toolchain and the native dependencies for `make`. The existing `nix-shell` workflow is also available.

Supply a folder to open a different library or create one there. Without an argument, the app opens `$XDG_DATA_HOME/leanrefs`, falling back to `~/.local/share/leanrefs`.

The build uses the Lean version in `lean-toolchain`, GTK 4.8 or later, SQLite, pkg-config, a C toolchain and Cargo. On a Linux distribution with these development packages installed, run `make` directly. The Makefile builds the BibLaTeX codec and SQLite bridge, then invokes Lake. Lake builds the GTK binding as a local package.

## Working with a library

- Use **New Reference** to enter metadata. **Reference Actions → Edit BibLaTeX** edits every field, including custom fields. **Import**, paste and file drops keep valid records when another record is malformed. The import report lists skipped records with source line numbers and reasons. Shared string macros remain available across the file. For duplicate keys, enter a replacement, leave the field blank to skip the entry, or cancel the import.
- Search the current scope with **Ctrl+F** and click a column header to sort. **Export** writes the entire current scope. **Reference Actions → Export Reference** writes the selected entry.
- Create nested collections from the navigator. Drag a reference onto a collection or change its memberships in the inspector. Trash, restore and permanent deletion are separate actions.
- Drop a local file onto a reference or choose **Attach File**. Double-click a reference to open its preferred attachment in the desktop file viewer. **Attachment Actions** changes the preferred file or detaches a copy.
- The **File** menu creates, opens and backs up libraries. Each folder contains `leanrefs.sqlite` and managed files in `attachments/`. The database schema is specific to LeanRefs. Use BibLaTeX to exchange references with TinyRefs.

## GTK interface

The reusable binding lives in the local Lake package `gtk/`. Lean code imports `Gtk` and defines an inductive message type for its window. Each widget carries its kind and message type. A table with four columns accepts rows containing a `Vector String 4`. A form with five fields returns a vector of five values, and its optional multiline field uses `Fin 5`.

GTK owns the widget tree. Lean handles contain opaque weak references. The bridge checks thread affinity and widget lifetime before calling GTK. GTK signals enqueue the registered message constructors and their arguments. The Lean event loop processes them after the native signal returns.

`Refs/Core/` owns library operations. `Refs/Window.lean` builds the window, and `Refs/Actions.lean` handles its messages. The bundled BibLaTeX codec derives from TinyRefs and carries its license in `native/biblatex/LICENSE`.

## Tests

Run `nix flake check` to build the package and run the Lean, Rust and headless GTK checks. To run the checks individually:

```sh
nix-shell --run 'make test'
nix-shell -p xvfb-run --run 'GDK_BACKEND=x11 GSK_RENDERER=cairo xvfb-run -a .lake/build/bin/checks --gtk'
nix-shell --run 'cargo test --locked --manifest-path native/biblatex/Cargo.toml'
```

The Lean suite checks the widget type constraints during compilation and exercises the reference workflows against temporary SQLite libraries. The GTK checks also open a window, change its selection and search, and exercise widget invalidation.
