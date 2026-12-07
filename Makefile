STORAGE_CFLAGS := $(shell pkg-config --cflags gio-2.0 sqlite3)
LEAN_PREFIX := $(shell lean --print-prefix)
BIB := native/biblatex/target/release/libtinyrefs_biblatex.a
OBJS := native/build/storage.o
export LEAN_CC ?= cc
export LIBRARY_PATH := $(LEAN_PREFIX)/lib$(if $(LIBRARY_PATH),:$(LIBRARY_PATH))

.PHONY: all test
all: native/build/librefs.a $(BIB)
	lake build leanrefs

test: all
	lake build checks
	.lake/build/bin/checks

native/build/%.o: native/%.c gtk/native/lean_io.h
	@mkdir -p native/build
	$(CC) -std=c11 -O2 -g -Wall -Wextra -Wno-deprecated-declarations -fPIC -I"$(LEAN_PREFIX)/include" $(STORAGE_CFLAGS) -c $< -o $@

native/build/storage.o: native/biblatex/tinyrefs_biblatex.h
native/build/librefs.a: $(OBJS)
	$(AR) rcs $@.new $^
	mv $@.new $@
	@rm -f .lake/build/bin/leanrefs.trace .lake/build/bin/checks.trace

$(BIB): native/biblatex/Cargo.toml native/biblatex/Cargo.lock $(wildcard native/biblatex/src/*.rs)
	cargo build --locked --release --manifest-path native/biblatex/Cargo.toml
	@rm -f .lake/build/bin/leanrefs.trace .lake/build/bin/checks.trace
