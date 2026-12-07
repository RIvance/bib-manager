#pragma once
#include "lean_io.h"
#include <gtk/gtk.h>

/* Every FFI input object is borrowed for the call. Every result transfers one
 * owned Lean IO result. Strings handed to GTK are copied by the receiving API.
 * Opaque handles contain weak GObject references resolved on the GTK thread.
 * Signal handlers are retained until disconnection and for each queued event.
 * GTK owns children through their parents. Destroying the window releases them. */
GtkWidget *lean_gtk_widget(b_lean_obj_arg handle, GType type);

#define REQUIRE(var, handle, type) \
  GtkWidget *var = lean_gtk_widget(handle, type); \
  if (!var) { \
    return failure("GTK widget is unavailable or used on the wrong thread"); \
  }
