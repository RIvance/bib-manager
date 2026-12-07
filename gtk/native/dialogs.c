#include "bridge.h"

static void response(GObject *dialog, int code, gpointer data) {
  (void)dialog;
  *(int *)data = code;
}

static int wait_response(GObject *dialog, gboolean native) {
  int code = GTK_RESPONSE_NONE;
  gulong signal = g_signal_connect(dialog, "response", G_CALLBACK(response), &code);
  if (native) {
    gtk_native_dialog_show(GTK_NATIVE_DIALOG(dialog));
  } else {
    /* The caller reads the response and destroys the dialog after this loop. */
    gtk_window_set_hide_on_close(GTK_WINDOW(dialog), TRUE);
    gtk_window_present(GTK_WINDOW(dialog));
  }
  while (code == GTK_RESPONSE_NONE) {
    g_main_context_iteration(NULL, TRUE);
  }
  g_signal_handler_disconnect(dialog, signal);
  return code;
}

static lean_object *some(lean_object *value) {
  lean_object *r = lean_alloc_ctor(1, 1, 0);
  lean_ctor_set(r, 0, value);
  return r;
}

lean_object *lean_gtk_choose(b_lean_obj_arg parent, b_lean_obj_arg title, uint8_t kind, b_lean_obj_arg initial) {
  REQUIRE(w, parent, GTK_TYPE_WINDOW);
  const GtkFileChooserAction modes[] = {
    GTK_FILE_CHOOSER_ACTION_OPEN, GTK_FILE_CHOOSER_ACTION_SAVE, GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER
  };
  if (kind >= G_N_ELEMENTS(modes)) {
    return failure("Invalid file chooser mode");
  }
  GtkFileChooserAction mode = modes[kind];
  GtkFileChooserNative *d = gtk_file_chooser_native_new(str(title), GTK_WINDOW(w), mode, NULL, NULL);
  gtk_native_dialog_set_modal(GTK_NATIVE_DIALOG(d), TRUE);
  if (kind == 1 && *str(initial)) {
    gtk_file_chooser_set_current_name(GTK_FILE_CHOOSER(d), str(initial));
  }
  lean_object *r = ok(lean_box(0));
  if (wait_response(G_OBJECT(d), TRUE) == GTK_RESPONSE_ACCEPT) {
    GFile *f = gtk_file_chooser_get_file(GTK_FILE_CHOOSER(d));
    char *path = f ? g_file_get_path(f) : NULL;
    lean_dec(r);
    r = path ? ok(some(lean_mk_string(path))) : failure("Choose a local file or folder");
    g_free(path);
    g_clear_object(&f);
  }
  gtk_native_dialog_destroy(GTK_NATIVE_DIALOG(d));
  g_object_unref(d);
  return r;
}

lean_object *lean_gtk_message(b_lean_obj_arg parent, b_lean_obj_arg title, b_lean_obj_arg message, uint8_t confirm) {
  REQUIRE(w, parent, GTK_TYPE_WINDOW);
  GtkWidget *d = gtk_message_dialog_new(
    GTK_WINDOW(w), GTK_DIALOG_MODAL, confirm ? GTK_MESSAGE_QUESTION : GTK_MESSAGE_INFO, GTK_BUTTONS_NONE, "%s",
    str(title)
  );
  gtk_message_dialog_format_secondary_text(GTK_MESSAGE_DIALOG(d), "%s", str(message));
  if (confirm) {
    gtk_dialog_add_button(GTK_DIALOG(d), "Cancel", GTK_RESPONSE_CANCEL);
  }
  gtk_dialog_add_button(GTK_DIALOG(d), confirm ? "Continue" : "OK", GTK_RESPONSE_ACCEPT);
  int code = wait_response(G_OBJECT(d), FALSE);
  gtk_window_destroy(GTK_WINDOW(d));
  return ok(lean_box(code == GTK_RESPONSE_ACCEPT));
}

lean_object *lean_gtk_report(b_lean_obj_arg parent, b_lean_obj_arg title, b_lean_obj_arg body) {
  REQUIRE(w, parent, GTK_TYPE_WINDOW);
  GtkWidget *d = gtk_dialog_new_with_buttons(
    str(title), GTK_WINDOW(w), GTK_DIALOG_MODAL, "Close", GTK_RESPONSE_CLOSE, NULL
  );
  GtkWidget *view = gtk_text_view_new();
  gtk_text_view_set_editable(GTK_TEXT_VIEW(view), FALSE);
  gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(view), GTK_WRAP_WORD_CHAR);
  gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(view)), str(body), -1);
  GtkWidget *scroll = gtk_scrolled_window_new();
  gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), view);
  gtk_widget_set_vexpand(scroll, TRUE);
  gtk_box_append(GTK_BOX(gtk_dialog_get_content_area(GTK_DIALOG(d))), scroll);
  gtk_window_set_default_size(GTK_WINDOW(d), 600, 360);
  wait_response(G_OBJECT(d), FALSE);
  gtk_window_destroy(GTK_WINDOW(d));
  return unit();
}

// clang-format off
lean_object *lean_gtk_form(
  b_lean_obj_arg parent, b_lean_obj_arg title,
  b_lean_obj_arg labels, b_lean_obj_arg values, uint32_t multiline
) {
  // clang-format on
  REQUIRE(w, parent, GTK_TYPE_WINDOW);
  size_t n = lean_array_size(labels);
  if (!n || n != lean_array_size(values)) {
    return failure("Invalid form fields");
  }
  GtkWidget *d = gtk_dialog_new_with_buttons(
    str(title), GTK_WINDOW(w), GTK_DIALOG_MODAL, "Cancel", GTK_RESPONSE_CANCEL, "OK", GTK_RESPONSE_ACCEPT, NULL
  );
  gtk_dialog_set_default_response(GTK_DIALOG(d), GTK_RESPONSE_ACCEPT);
  gtk_window_set_default_size(GTK_WINDOW(d), 500, -1);
  GtkWidget *grid = gtk_grid_new();
  gtk_grid_set_row_spacing(GTK_GRID(grid), 8);
  gtk_grid_set_column_spacing(GTK_GRID(grid), 12);
  gtk_widget_set_margin_top(grid, 16);
  gtk_widget_set_margin_bottom(grid, 16);
  gtk_widget_set_margin_start(grid, 16);
  gtk_widget_set_margin_end(grid, 16);
  gtk_box_append(GTK_BOX(gtk_dialog_get_content_area(GTK_DIALOG(d))), grid);
  GtkWidget **inputs = g_new(GtkWidget *, n);
  for (size_t i = 0; i < n; i++) {
    GtkWidget *label = gtk_label_new(str(item(labels, i)));
    gtk_label_set_xalign(GTK_LABEL(label), 0);
    gtk_grid_attach(GTK_GRID(grid), label, 0, i, 1, 1);
    GtkWidget *cell;
    if (i == multiline) {
      inputs[i] = gtk_text_view_new();
      gtk_text_view_set_wrap_mode(GTK_TEXT_VIEW(inputs[i]), GTK_WRAP_WORD_CHAR);
      gtk_text_buffer_set_text(gtk_text_view_get_buffer(GTK_TEXT_VIEW(inputs[i])), str(item(values, i)), -1);
      cell = gtk_scrolled_window_new();
      gtk_widget_set_size_request(cell, 340, 150);
      gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(cell), inputs[i]);
    } else {
      cell = inputs[i] = gtk_entry_new();
      gtk_editable_set_text(GTK_EDITABLE(cell), str(item(values, i)));
      gtk_entry_set_activates_default(GTK_ENTRY(cell), TRUE);
    }
    gtk_accessible_update_relation(GTK_ACCESSIBLE(inputs[i]), GTK_ACCESSIBLE_RELATION_LABELLED_BY, label, NULL, -1);
    gtk_widget_set_hexpand(cell, TRUE);
    gtk_grid_attach(GTK_GRID(grid), cell, 1, i, 1, 1);
  }
  gtk_widget_grab_focus(inputs[0]);
  lean_object *result = lean_box(0);
  if (wait_response(G_OBJECT(d), FALSE) == GTK_RESPONSE_ACCEPT) {
    lean_object *a = lean_mk_empty_array();
    for (size_t i = 0; i < n; i++) {
      if (i == multiline) {
        GtkTextBuffer *b = gtk_text_view_get_buffer(GTK_TEXT_VIEW(inputs[i]));
        GtkTextIter start, end;
        gtk_text_buffer_get_bounds(b, &start, &end);
        char *text = gtk_text_buffer_get_text(b, &start, &end, TRUE);
        a = lean_array_push(a, lean_mk_string(text));
        g_free(text);
      } else {
        a = lean_array_push(a, lean_mk_string(gtk_editable_get_text(GTK_EDITABLE(inputs[i]))));
      }
    }
    result = some(a);
  }
  gtk_window_destroy(GTK_WINDOW(d));
  g_free(inputs);
  return ok(result);
}

lean_object *lean_gtk_launch(b_lean_obj_arg parent, b_lean_obj_arg path) {
  REQUIRE(w, parent, GTK_TYPE_WINDOW);
  GFile *f = g_file_new_for_path(str(path));
  char *uri = g_file_get_uri(f);
  GError *err = NULL;
  gboolean success = g_app_info_launch_default_for_uri(uri, NULL, &err);
  g_free(uri);
  g_object_unref(f);
  if (success) {
    return unit();
  }
  lean_object *r = failure(err->message);
  g_error_free(err);
  return r;
}

lean_object *lean_gtk_copy(b_lean_obj_arg parent, b_lean_obj_arg text) {
  REQUIRE(w, parent, GTK_TYPE_WINDOW);
  gdk_clipboard_set_text(gtk_widget_get_clipboard(w), str(text));
  return unit();
}
