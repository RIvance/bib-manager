#include "bridge.h"
#include <string.h>

typedef struct {
  lean_object *handler;
  char *value, *target;
} Event;

static lean_external_class *widget_class;
static GtkWindow *window;
static GQueue events = G_QUEUE_INIT;
static gboolean updating;

/* Lean runs main on a runtime thread. On Linux the GTK thread is the one
 * that initializes GTK and iterates its main context. Retain its identity. */
static gpointer ui_thread;

static gboolean on_ui_thread(void) {
  return g_atomic_pointer_get(&ui_thread) == g_thread_self();
}

/* The external payload contains no Lean objects. Its finalizer may run on a
 * Lean worker and only clears a thread-safe GLib weak reference. */
static void release_widget(void *data) {
  g_weak_ref_clear(data);
  g_free(data);
}

static void visit_widget(void *data, b_lean_obj_arg visitor) {
  (void)data;
  (void)visitor;
}

static lean_object *weak_widget(GtkWidget *widget) {
  GWeakRef *ref = g_new(GWeakRef, 1);
  g_weak_ref_init(ref, widget);
  return lean_alloc_external(widget_class, ref);
}

GtkWidget *lean_gtk_widget(b_lean_obj_arg handle, GType type) {
  if (!on_ui_thread() || !window || lean_is_scalar(handle) || !lean_is_external(handle) ||
      lean_get_external_class(handle) != widget_class) {
    return NULL;
  }
  GtkWidget *w = g_weak_ref_get(lean_get_external_data(handle));
  if (!w) {
    return NULL;
  }
  gboolean valid = g_type_check_instance_is_a((GTypeInstance *)w, type) &&
    (w == GTK_WIDGET(window) || gtk_widget_get_root(w) == GTK_ROOT(window));
  /* The window tree owns every validated widget throughout this synchronous call. */
  g_object_unref(w);
  return valid ? w : NULL;
}

static lean_object *handle(GtkWidget *w) {
  return ok(weak_widget(w));
}

static void release_lean(gpointer value) {
  lean_dec((lean_object *)value);
}

static void retain_on(GObject *object, const char *key, b_lean_obj_arg value) {
  lean_inc(value);
  g_object_set_data_full(object, key, value, release_lean);
}

static void emit_at(lean_object *handler, const char *value, const char *target) {
  if (updating) {
    return;
  }
  Event *event = g_new(Event, 1);
  event->handler = handler;
  if (handler) {
    lean_inc(handler);
  }
  event->value = g_strdup(value ? value : "");
  event->target = g_strdup(target ? target : "");
  g_queue_push_tail(&events, event);
}

static void emit(lean_object *handler, const char *value) {
  emit_at(handler, value, NULL);
}

static void free_event(Event *e) {
  if (e->handler) {
    lean_dec(e->handler);
  }
  g_free(e->value);
  g_free(e->target);
  g_free(e);
}

static gboolean closing(GtkWindow *w, gpointer data) {
  (void)w;
  (void)data;
  emit(NULL, "");
  return TRUE;
}

lean_object *lean_gtk_window(b_lean_obj_arg title, uint32_t width, uint32_t height) {
  GThread *self = g_thread_self();
  if (g_atomic_pointer_compare_and_exchange(&ui_thread, NULL, self)) {
    g_thread_ref(self);
  }
  if (!on_ui_thread() || window) {
    return failure("Open one window at a time on the GTK initialization thread");
  }
  if (!g_get_application_name()) {
    g_set_application_name(str(title));
  }
  if (!gtk_init_check()) {
    return failure("GTK could not connect to a display");
  }
  if (!widget_class) {
    widget_class = lean_register_external_class(release_widget, visit_widget);
  }
  window = GTK_WINDOW(gtk_window_new());
  gtk_window_set_title(window, str(title));
  gtk_window_set_default_size(window, width, height);
  g_signal_connect(window, "close-request", G_CALLBACK(closing), NULL);
  return handle(GTK_WIDGET(window));
}

lean_object *lean_gtk_root(b_lean_obj_arg id) {
  REQUIRE(w, id, GTK_TYPE_WINDOW);
  if (gtk_window_get_child(GTK_WINDOW(w))) {
    return failure("Window already has content");
  }
  GtkWidget *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
  gtk_window_set_child(GTK_WINDOW(w), box);
  return handle(box);
}

lean_object *lean_gtk_present(b_lean_obj_arg id) {
  REQUIRE(w, id, GTK_TYPE_WINDOW);
  gtk_window_present(GTK_WINDOW(w));
  return unit();
}

lean_object *lean_gtk_destroy(b_lean_obj_arg id) {
  REQUIRE(w, id, GTK_TYPE_WINDOW);
  updating = TRUE;
  gtk_window_destroy(GTK_WINDOW(w));
  window = NULL;
  g_queue_clear_full(&events, (GDestroyNotify)free_event);
  updating = FALSE;
  return unit();
}

lean_object *lean_gtk_next(b_lean_obj_arg id) {
  REQUIRE(w, id, GTK_TYPE_WINDOW);
  while (g_queue_is_empty(&events)) {
    g_main_context_iteration(NULL, TRUE);
  }
  Event *e = g_queue_pop_head(&events);
  if (!e->handler) {
    free_event(e);
    return ok(lean_box(0));
  }
  lean_object *result = lean_alloc_ctor(0, 3, 0);
  lean_ctor_set(result, 0, e->handler);
  e->handler = NULL; /* transfer the queued handler */
  lean_ctor_set(result, 1, lean_mk_string(e->value));
  lean_ctor_set(result, 2, lean_mk_string(e->target));
  free_event(e);
  lean_object *option = lean_alloc_ctor(1, 1, 0);
  lean_ctor_set(option, 0, result);
  return ok(option);
}

static void padded(GtkWidget *w, uint32_t n) {
  gtk_widget_set_margin_top(w, n);
  gtk_widget_set_margin_bottom(w, n);
  gtk_widget_set_margin_start(w, n);
  gtk_widget_set_margin_end(w, n);
}

lean_object *lean_gtk_box(b_lean_obj_arg parent, uint8_t vertical, uint32_t spacing, uint32_t pad) {
  REQUIRE(p, parent, GTK_TYPE_BOX);
  GtkWidget *w = gtk_box_new(vertical ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL, spacing);
  gtk_box_append(GTK_BOX(p), w);
  padded(w, pad);
  return handle(w);
}

lean_object *lean_gtk_scroll(b_lean_obj_arg parent) {
  REQUIRE(p, parent, GTK_TYPE_BOX);
  GtkWidget *scroll = gtk_scrolled_window_new();
  gtk_widget_set_vexpand(scroll, TRUE);
  gtk_widget_set_hexpand(scroll, TRUE);
  GtkWidget *content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8);
  gtk_scrolled_window_set_policy(GTK_SCROLLED_WINDOW(scroll), GTK_POLICY_NEVER, GTK_POLICY_AUTOMATIC);
  gtk_widget_set_size_request(scroll, 200, -1);
  gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), content);
  gtk_box_append(GTK_BOX(p), scroll);
  padded(content, 12);
  return handle(content);
}

lean_object *lean_gtk_split(b_lean_obj_arg parent, uint32_t position) {
  REQUIRE(p, parent, GTK_TYPE_BOX);
  GtkWidget *s = gtk_paned_new(GTK_ORIENTATION_HORIZONTAL);
  gtk_widget_set_hexpand(s, TRUE);
  gtk_widget_set_vexpand(s, TRUE);
  GtkWidget *left = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
  GtkWidget *right = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
  gtk_paned_set_start_child(GTK_PANED(s), left);
  gtk_paned_set_end_child(GTK_PANED(s), right);
  gtk_paned_set_shrink_start_child(GTK_PANED(s), FALSE);
  gtk_paned_set_shrink_end_child(GTK_PANED(s), FALSE);
  gtk_paned_set_position(GTK_PANED(s), position);
  gtk_box_append(GTK_BOX(p), s);
  lean_object *pair = lean_alloc_ctor(0, 2, 0);
  lean_ctor_set(pair, 0, weak_widget(left));
  lean_ctor_set(pair, 1, weak_widget(right));
  return ok(pair);
}

lean_object *lean_gtk_visible(b_lean_obj_arg id, uint8_t visible) {
  REQUIRE(w, id, GTK_TYPE_WIDGET);
  gtk_widget_set_visible(w, visible);
  return unit();
}

lean_object *lean_gtk_clear(b_lean_obj_arg id) {
  REQUIRE(p, id, GTK_TYPE_BOX);
  GtkWidget *child;
  while ((child = gtk_widget_get_first_child(p))) {
    gtk_box_remove(GTK_BOX(p), child);
  }
  return unit();
}

lean_object *lean_gtk_label(b_lean_obj_arg parent, b_lean_obj_arg text, b_lean_obj_arg css) {
  REQUIRE(p, parent, GTK_TYPE_BOX);
  GtkWidget *w = gtk_label_new(str(text));
  gtk_label_set_xalign(GTK_LABEL(w), 0);
  gtk_label_set_wrap(GTK_LABEL(w), TRUE);
  gtk_label_set_selectable(GTK_LABEL(w), TRUE);
  if (*str(css)) {
    gtk_widget_add_css_class(w, str(css));
  }
  gtk_box_append(GTK_BOX(p), w);
  return unit();
}

static lean_object *action(gpointer w) {
  return g_object_get_data(G_OBJECT(w), "lean-action");
}

static void tag(GtkWidget *w, b_lean_obj_arg s) {
  retain_on(G_OBJECT(w), "lean-action", s);
}

static void clicked(GtkButton *b, gpointer unused) {
  (void)unused;
  emit(action(b), "");
  GtkWidget *popover = gtk_widget_get_ancestor(GTK_WIDGET(b), GTK_TYPE_POPOVER);
  if (popover) {
    gtk_popover_popdown(GTK_POPOVER(popover));
  }
}

static void changed(GtkEditable *w, gpointer unused) {
  (void)unused;
  emit(action(w), gtk_editable_get_text(w));
}

lean_object *lean_gtk_button(b_lean_obj_arg parent, b_lean_obj_arg title, b_lean_obj_arg name) {
  REQUIRE(p, parent, GTK_TYPE_BOX);
  GtkWidget *b = gtk_button_new_with_label(str(title));
  tag(b, name);
  g_signal_connect(b, "clicked", G_CALLBACK(clicked), NULL);
  gtk_box_append(GTK_BOX(p), b);
  return unit();
}

lean_object *lean_gtk_search(b_lean_obj_arg parent, b_lean_obj_arg placeholder, b_lean_obj_arg name) {
  REQUIRE(p, parent, GTK_TYPE_BOX);
  GtkWidget *w = gtk_search_entry_new();
  tag(w, name);
  g_object_set(w, "placeholder-text", str(placeholder), NULL);
  gtk_widget_set_hexpand(w, TRUE);
  g_signal_connect(w, "search-changed", G_CALLBACK(changed), NULL);
  gtk_box_append(GTK_BOX(p), w);
  return handle(w);
}

static char *selected(GtkTreeView *view) {
  GtkTreeIter it;
  GtkTreeModel *model;
  char *id = NULL;
  if (gtk_tree_selection_get_selected(gtk_tree_view_get_selection(view), &model, &it)) {
    gtk_tree_model_get(model, &it, 0, &id, -1);
  }
  return id;
}

static void selection(GtkTreeSelection *s, gpointer data) {
  (void)s;
  char *id = selected(data);
  emit(action(data), id);
  g_free(id);
}

static void activate(GtkTreeView *v, GtkTreePath *path, GtkTreeViewColumn *col, gpointer unused) {
  (void)col;
  (void)unused;
  GtkTreeIter it;
  char *id = NULL;
  GtkTreeModel *m = gtk_tree_view_get_model(v);
  if (gtk_tree_model_get_iter(m, &it, path)) {
    gtk_tree_model_get(m, &it, 0, &id, -1);
  }
  emit(g_object_get_data(G_OBJECT(v), "lean-activate"), id);
  g_free(id);
}

lean_object *lean_gtk_table(
  b_lean_obj_arg columns, b_lean_obj_arg parent, b_lean_obj_arg titles, b_lean_obj_arg name, b_lean_obj_arg on_activate,
  uint8_t headers
) {
  (void)columns;
  REQUIRE(p, parent, GTK_TYPE_BOX);
  size_t n = lean_array_size(titles);
  if (!n || n > 64) {
    return failure("A table needs 1 to 64 columns");
  }
  GType types[65];
  for (size_t i = 0; i <= n; i++) {
    types[i] = G_TYPE_STRING;
  }
  GtkListStore *store = gtk_list_store_newv(n + 1, types);
  GtkWidget *w = gtk_tree_view_new_with_model(GTK_TREE_MODEL(store));
  g_object_unref(store);
  tag(w, name);
  retain_on(G_OBJECT(w), "lean-activate", on_activate);
  gtk_tree_view_set_headers_visible(GTK_TREE_VIEW(w), headers);
  gtk_tree_view_set_enable_search(GTK_TREE_VIEW(w), FALSE);
  gtk_tree_view_set_search_column(GTK_TREE_VIEW(w), -1);
  for (size_t i = 0; i < n; i++) {
    GtkCellRenderer *r = gtk_cell_renderer_text_new();
    g_object_set(r, "ellipsize", PANGO_ELLIPSIZE_END, NULL);
    GtkTreeViewColumn *c = gtk_tree_view_column_new_with_attributes(str(item(titles, i)), r, "text", (int)i + 1, NULL);
    gtk_tree_view_column_set_resizable(c, TRUE);
    gtk_tree_view_column_set_expand(c, i == 0 || (i == 1 && n > 2));
    if (headers) {
      gtk_tree_view_column_set_sort_column_id(c, i + 1);
    }
    gtk_tree_view_append_column(GTK_TREE_VIEW(w), c);
  }
  g_signal_connect(gtk_tree_view_get_selection(GTK_TREE_VIEW(w)), "changed", G_CALLBACK(selection), w);
  g_signal_connect(w, "row-activated", G_CALLBACK(activate), NULL);
  GtkWidget *scroll = gtk_scrolled_window_new();
  gtk_widget_set_vexpand(scroll, TRUE);
  gtk_widget_set_hexpand(scroll, TRUE);
  gtk_scrolled_window_set_child(GTK_SCROLLED_WINDOW(scroll), w);
  gtk_box_append(GTK_BOX(p), scroll);
  return handle(w);
}

lean_object *lean_gtk_rows(b_lean_obj_arg columns, b_lean_obj_arg id, b_lean_obj_arg rows, b_lean_obj_arg selected_id) {
  (void)columns;
  REQUIRE(w, id, GTK_TYPE_TREE_VIEW);
  GtkTreeView *view = GTK_TREE_VIEW(w);
  GtkListStore *store = GTK_LIST_STORE(gtk_tree_view_get_model(view));
  size_t cols = gtk_tree_model_get_n_columns(GTK_TREE_MODEL(store));
  for (size_t i = 0; i < lean_array_size(rows); i++) {
    if (lean_array_size(item(rows, i)) != cols) {
      return failure("Wrong number of table cells");
    }
  }
  updating = TRUE;
  gtk_list_store_clear(store);
  for (size_t i = 0; i < lean_array_size(rows); i++) {
    lean_object *row = item(rows, i);
    GtkTreeIter iter;
    gtk_list_store_append(store, &iter);
    for (size_t j = 0; j < cols; j++) {
      gtk_list_store_set(store, &iter, (int)j, str(item(row, j)), -1);
    }
    if (!strcmp(str(item(row, 0)), str(selected_id))) {
      gtk_tree_selection_select_iter(gtk_tree_view_get_selection(view), &iter);
    }
  }
  updating = FALSE;
  return unit();
}

lean_object *lean_gtk_menu(b_lean_obj_arg parent, b_lean_obj_arg title) {
  REQUIRE(p, parent, GTK_TYPE_BOX);
  GtkWidget *button = gtk_menu_button_new(), *popover = gtk_popover_new();
  GtkWidget *content = gtk_box_new(GTK_ORIENTATION_VERTICAL, 3);
  gtk_menu_button_set_label(GTK_MENU_BUTTON(button), str(title));
  gtk_popover_set_child(GTK_POPOVER(popover), content);
  gtk_menu_button_set_popover(GTK_MENU_BUTTON(button), popover);
  gtk_box_append(GTK_BOX(p), button);
  return handle(content);
}

/* Drag payloads carry stable row keys. A row drop accepts only a drag from
 * the registered source table in this process. Files arrive as local paths. */
static char *row_at(GtkTreeView *view, double x, double y) {
  int bx, by;
  GtkTreePath *path = NULL;
  gtk_tree_view_convert_widget_to_bin_window_coords(view, (int)x, (int)y, &bx, &by);
  if (!gtk_tree_view_get_path_at_pos(view, bx, by, &path, NULL, NULL, NULL)) {
    return NULL;
  }
  GtkTreeModel *model = gtk_tree_view_get_model(view);
  GtkTreeIter it;
  char *key = NULL;
  if (gtk_tree_model_get_iter(model, &it, path)) {
    gtk_tree_model_get(model, &it, 0, &key, -1);
  }
  gtk_tree_path_free(path);
  return key;
}

static GdkContentProvider *prepare_drag(GtkDragSource *src, double x, double y, gpointer view) {
  (void)src;
  char *key = row_at(view, x, y);
  if (!key) {
    return NULL;
  }
  GdkContentProvider *content = gdk_content_provider_new_typed(G_TYPE_STRING, key);
  g_free(key);
  return content;
}

static void drag_started(GtkDragSource *src, GdkDrag *drag, gpointer unused) {
  (void)unused;
  g_object_set_data(G_OBJECT(drag), "lean-source", gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(src)));
}

static gboolean drop_row(GtkDropTarget *target, const GValue *value, double x, double y, gpointer unused) {
  (void)unused;
  GdkDrop *drop = gtk_drop_target_get_current_drop(target);
  GdkDrag *drag = drop ? gdk_drop_get_drag(drop) : NULL;
  gpointer expected = lean_gtk_widget(g_object_get_data(G_OBJECT(target), "lean-source"), GTK_TYPE_TREE_VIEW);
  if (!expected || !drag || g_object_get_data(G_OBJECT(drag), "lean-source") != expected) {
    return FALSE;
  }
  GtkWidget *view = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(target));
  char *dest = row_at(GTK_TREE_VIEW(view), x, y);
  if (!dest) {
    return FALSE;
  }
  emit_at(action(target), g_value_get_string(value), dest);
  g_free(dest);
  return TRUE;
}

lean_object *lean_gtk_drag_to(
  b_lean_obj_arg source_columns, b_lean_obj_arg dest_columns, b_lean_obj_arg source, b_lean_obj_arg dest,
  b_lean_obj_arg name
) {
  (void)source_columns;
  (void)dest_columns;
  REQUIRE(src, source, GTK_TYPE_TREE_VIEW);
  REQUIRE(dst, dest, GTK_TYPE_TREE_VIEW);
  GtkDragSource *drag = gtk_drag_source_new();
  gtk_drag_source_set_actions(drag, GDK_ACTION_COPY);
  g_signal_connect(drag, "prepare", G_CALLBACK(prepare_drag), src);
  g_signal_connect(drag, "drag-begin", G_CALLBACK(drag_started), NULL);
  gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(drag), GTK_PHASE_CAPTURE);
  gtk_widget_add_controller(src, GTK_EVENT_CONTROLLER(drag));
  GtkDropTarget *drop = gtk_drop_target_new(G_TYPE_STRING, GDK_ACTION_COPY);
  retain_on(G_OBJECT(drop), "lean-action", name);
  retain_on(G_OBJECT(drop), "lean-source", source);
  g_signal_connect(drop, "drop", G_CALLBACK(drop_row), NULL);
  gtk_widget_add_controller(dst, GTK_EVENT_CONTROLLER(drop));
  return unit();
}

static gboolean drop_files(GtkDropTarget *drop, const GValue *value, double x, double y, gpointer unused) {
  (void)unused;
  GtkWidget *view = gtk_event_controller_get_widget(GTK_EVENT_CONTROLLER(drop));
  char *dest = row_at(GTK_TREE_VIEW(view), x, y);
  GdkFileList *files = g_value_get_boxed(value);
  gboolean handled = FALSE;
  for (GSList *it = gdk_file_list_get_files(files); it; it = it->next) {
    char *path = g_file_get_path(it->data);
    if (path) {
      emit_at(action(drop), path, dest);
      handled = TRUE;
      g_free(path);
    }
  }
  g_free(dest);
  return handled;
}

lean_object *lean_gtk_accept_files(b_lean_obj_arg columns, b_lean_obj_arg id, b_lean_obj_arg name) {
  (void)columns;
  REQUIRE(w, id, GTK_TYPE_TREE_VIEW);
  GtkDropTarget *drop = gtk_drop_target_new(GDK_TYPE_FILE_LIST, GDK_ACTION_COPY);
  retain_on(G_OBJECT(drop), "lean-action", name);
  g_signal_connect(drop, "drop", G_CALLBACK(drop_files), NULL);
  gtk_widget_add_controller(w, GTK_EVENT_CONTROLLER(drop));
  return unit();
}

static gboolean shortcut_activated(GtkWidget *widget, GVariant *args, gpointer data) {
  (void)widget;
  (void)args;
  emit(data, "");
  return TRUE;
}

lean_object *lean_gtk_shortcut(b_lean_obj_arg parent, b_lean_obj_arg keys, b_lean_obj_arg name) {
  REQUIRE(w, parent, GTK_TYPE_WINDOW);
  GtkShortcutTrigger *trigger = gtk_shortcut_trigger_parse_string(str(keys));
  if (!trigger) {
    return failure("Invalid GTK shortcut");
  }
  lean_inc(name);
  GtkShortcutAction *callback = gtk_callback_action_new(shortcut_activated, name, release_lean);
  GtkShortcutController *controller = GTK_SHORTCUT_CONTROLLER(gtk_shortcut_controller_new());
  gtk_event_controller_set_propagation_phase(GTK_EVENT_CONTROLLER(controller), GTK_PHASE_CAPTURE);
  gtk_shortcut_controller_add_shortcut(controller, gtk_shortcut_new(trigger, callback));
  gtk_widget_add_controller(w, GTK_EVENT_CONTROLLER(controller));
  return unit();
}

lean_object *lean_gtk_focus(b_lean_obj_arg id) {
  REQUIRE(w, id, GTK_TYPE_SEARCH_ENTRY);
  gtk_widget_grab_focus(w);
  return unit();
}
