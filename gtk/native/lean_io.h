#pragma once
#include <lean/lean.h>

/* Borrow Lean arguments and transfer a single owned IO result to Lean. */
static inline lean_object *ok(lean_object *v) {
  return lean_io_result_mk_ok(v);
}

static inline lean_object *unit(void) {
  return ok(lean_box(0));
}

static inline lean_object *failure(const char *s) {
  return lean_io_result_mk_error(lean_mk_io_user_error(lean_mk_string(s)));
}

static inline const char *str(b_lean_obj_arg v) {
  return lean_string_cstr(v);
}

static inline lean_object *item(b_lean_obj_arg a, size_t i) {
  return lean_array_get_core(a, i);
}
