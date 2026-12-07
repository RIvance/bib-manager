#include "../gtk/native/lean_io.h"
#include <gio/gio.h>
#include <sqlite3.h>
#ifndef __clang__
#define _Nullable
#define _Nonnull
#endif
#include "biblatex/tinyrefs_biblatex.h"

lean_object *refs_bib(b_lean_obj_arg input, uint8_t operation) {
  const uint8_t *bytes = (const uint8_t *)str(input);
  size_t len = lean_string_size(input) - 1;
  TinyRefsBibLaTeXResult r;
  switch (operation) {
  case 0:
    r = tinyrefs_biblatex_parse_import(bytes, len);
    break;
  case 1:
    r = tinyrefs_biblatex_serialize(bytes, len);
    break;
  case 2:
    r = tinyrefs_biblatex_describe(bytes, len);
    break;
  case 3:
    r = tinyrefs_biblatex_recover_import(bytes, len);
    break;
  default:
    return failure("Unknown BibLaTeX operation");
  }
  lean_object *output = lean_mk_string_from_bytes((const char *)r.data, r.len);
  int status = r.status;
  tinyrefs_biblatex_free(r);
  return status ? lean_io_result_mk_error(lean_mk_io_user_error(output)) : ok(output);
}

/* One atomic batch of SQL statements and bound text parameters. Closing the
 * connection rolls back on any failure. Rows are copied before finalization. */
lean_object *refs_sql(b_lean_obj_arg path, b_lean_obj_arg statements, uint8_t write) {
  sqlite3 *db = NULL;
  sqlite3_stmt *stmt = NULL;
  lean_object *rows = lean_mk_empty_array();
  int rc =
    sqlite3_open_v2(str(path), &db, write ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY, NULL);
  if (rc != SQLITE_OK) {
    goto error;
  }
  sqlite3_busy_timeout(db, 5000);
  if (sqlite3_exec(db, write ? "PRAGMA foreign_keys=ON; BEGIN IMMEDIATE" : "BEGIN", NULL, NULL, NULL) != SQLITE_OK) {
    goto error;
  }
  for (size_t i = 0; i < lean_array_size(statements); i++) {
    lean_object *cmd = item(statements, i);
    const char *sql = str(lean_ctor_get(cmd, 0));
    lean_object *args = lean_ctor_get(cmd, 1);
    if (sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) != SQLITE_OK) {
      goto error;
    }
    if (!stmt || sqlite3_bind_parameter_count(stmt) != (int)lean_array_size(args)) {
      lean_dec(rows);
      sqlite3_finalize(stmt);
      sqlite3_close(db);
      return failure("Incorrect SQL parameter count");
    }
    for (size_t j = 0; j < lean_array_size(args); j++) {
      lean_object *v = item(args, j);
      if (sqlite3_bind_text64(stmt, j + 1, str(v), lean_string_size(v) - 1, SQLITE_STATIC, SQLITE_UTF8) != SQLITE_OK) {
        goto error;
      }
    }
    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
      lean_object *row = lean_mk_empty_array();
      for (int j = 0; j < sqlite3_column_count(stmt); j++) {
        const char *v = (const char *)sqlite3_column_text(stmt, j);
        row = lean_array_push(row, lean_mk_string_from_bytes(v ? v : "", sqlite3_column_bytes(stmt, j)));
      }
      rows = lean_array_push(rows, row);
    }
    if (rc != SQLITE_DONE) {
      goto error;
    }
    sqlite3_finalize(stmt);
    stmt = NULL;
  }
  if (sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) != SQLITE_OK) {
    goto error;
  }
  sqlite3_close(db);
  return ok(rows);
error:;
  lean_object *err = failure(db ? sqlite3_errmsg(db) : "Could not open database");
  sqlite3_finalize(stmt);
  sqlite3_close(db);
  lean_dec(rows);
  return err;
}

/* Copies bytes directly to a caller-chosen unused managed path. */
lean_object *refs_copy_file(b_lean_obj_arg source, b_lean_obj_arg dest) {
  GFile *s = g_file_new_for_path(str(source)), *d = g_file_new_for_path(str(dest));
  GError *err = NULL;
  gboolean copied = g_file_copy(s, d, G_FILE_COPY_NONE, NULL, NULL, NULL, &err);
  g_object_unref(s);
  g_object_unref(d);
  if (copied) {
    return unit();
  }
  lean_object *r = failure(err->message);
  g_error_free(err);
  return r;
}

lean_object *refs_write_text(b_lean_obj_arg path, b_lean_obj_arg text) {
  GFile *f = g_file_new_for_path(str(path));
  GError *err = NULL;
  gboolean saved = g_file_replace_contents(
    f, str(text), lean_string_size(text) - 1, NULL, FALSE, G_FILE_CREATE_REPLACE_DESTINATION, NULL, NULL, &err
  );
  g_object_unref(f);
  if (saved) {
    return unit();
  }
  lean_object *r = failure(err->message);
  g_error_free(err);
  return r;
}

/* VACUUM INTO produces a consistent SQLite snapshot in an unused backup folder. */
lean_object *refs_snapshot(b_lean_obj_arg source, b_lean_obj_arg dest) {
  sqlite3 *db = NULL;
  sqlite3_stmt *stmt = NULL;
  int rc = sqlite3_open_v2(str(source), &db, SQLITE_OPEN_READONLY, NULL);
  if (rc == SQLITE_OK) {
    rc = sqlite3_prepare_v2(db, "VACUUM INTO ?", -1, &stmt, NULL);
  }
  if (rc == SQLITE_OK) {
    rc = sqlite3_bind_text(stmt, 1, str(dest), -1, SQLITE_STATIC);
  }
  if (rc == SQLITE_OK) {
    rc = sqlite3_step(stmt);
  }
  lean_object *result = rc == SQLITE_DONE ? unit() : failure(db ? sqlite3_errmsg(db) : "Backup failed");
  sqlite3_finalize(stmt);
  sqlite3_close(db);
  return result;
}
