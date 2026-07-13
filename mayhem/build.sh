#!/usr/bin/env bash
#
# mayhem/build.sh — build kgt (Kate's Grammar Tool, BSD-make/kmkf build).
#
# Two products:
#   1) build/bin/kgt   — the Mayhem FUZZ target: an in-process libFuzzer harness
#                        (mayhem/fuzz_kgt.c) linked against kgt's parser/render objects,
#                        instrumented with SanitizerCoverage + $SANITIZER_FLAGS + $DEBUG_FLAGS
#                        (ASan+UBSan, halting, DWARF-3). See fuzz_kgt.c for WHY a harness
#                        (the raw stdin CLI yields 0 coverage edges under Mayhem's QEMU mode).
#   2) build/kgt-standalone — the same harness with StandaloneFuzzTargetMain, for deterministic
#                        crash replay (reads one input file).
#   3) build-test/bin/kgt   — the ORACLE build: plain kgt with the project's normal flags,
#                        used by mayhem/test.sh (known-answer conversions).
#
# UBSan note: `pointer-overflow` is disabled. The lx-generated lexers do `t->a + t->len` with
# a==NULL,len==0 (NULL+0) on EVERY input — a benign, ubiquitous pattern in the generated code
# that would otherwise halt every run before any parsing happens. ASan and the rest of UBSan
# stay ON and HALTING.
set -euo pipefail

[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${STANDALONE_FUZZ_MAIN:=/opt/mayhem/StandaloneFuzzTargetMain.c}"
: "${CC:=clang}" ; : "${CXX:=clang++}"
: "${MAYHEM_JOBS:=$(nproc)}"
export CC CXX MAYHEM_JOBS

cd "$SRC"

# The kmkf build system lives in the share/git/kmkf submodule (share/mk is a symlink into it).
# The Dockerfile initializes it at image-build time; fail loudly if it's absent.
[ -f share/git/kmkf/share/mk/top.mk ] || { echo "share/git/kmkf submodule missing — Dockerfile must init it" >&2; exit 1; }

# Relax only the benign generated-lexer pattern (see header); keep everything else halting.
FUZZ_FLAGS=""
if [ -n "$SANITIZER_FLAGS" ]; then
  FUZZ_FLAGS="$SANITIZER_FLAGS -fno-sanitize=pointer-overflow"
fi
FUZZ_FLAGS="$FUZZ_FLAGS $DEBUG_FLAGS"

# kgt is an allocate-and-exit batch tool (never frees its ASTs) — bake detect_leaks=0 into the
# fuzz binary via __asan_default_options (mayhem/asan_default_options.c). This also silences
# libFuzzer's per-iteration leak check (it honours the LSan runtime option). Everything else in
# ASan/UBSan stays halting.
mkdir -p build build/bin
$CC -c mayhem/asan_default_options.c -o build/asan_default_options.o

# NB: the base image exports SRC=/mayhem; kmkf appends to an env SRC (its source list), so bmake
# must run with SRC unset. CFLAGS from the env are appended by kmkf's obj.mk. NOSTRIP=1 keeps
# DWARF info on the objects.

# 1) ORACLE build → build-test/bin/kgt (project's normal flags). Also establishes the object
#    layout we mirror for the instrumented fuzz objects below.
env -u SRC bmake -r -j"$MAYHEM_JOBS" BUILD=build-test all

# relative object paths produced by the build (src/*.o + merged lib/*.o)
mapfile -t OBJRELS < <(cd build-test && ls src/*.o lib/*.o)

# 2) FUZZ OBJECTS: SanitizerCoverage (fuzzer-no-link) + ASan/UBSan + DWARF-3. Build ONLY the
#    objects (named as goals) so kmkf does not link a main() binary — the sancov callbacks are
#    resolved only at the final libFuzzer link below.
GOALS=()
for o in "${OBJRELS[@]}"; do GOALS+=("build/$o"); done
# 'mkdir' first (SEPARATE, serial invocation) creates the full build/ dir tree — the per-object
# rules don't depend on the mkdir target, so running it in the same -j invocation would race the
# compiles against directory creation.
env -u SRC bmake -r NOSTRIP=1 BUILD=build mkdir
env -u SRC CFLAGS="$FUZZ_FLAGS -fsanitize=fuzzer-no-link" \
    bmake -r -j"$MAYHEM_JOBS" NOSTRIP=1 BUILD=build "${GOALS[@]}"

# link set = every object except main.o (the harness supplies the entry point)
LINKOBJS=()
for o in "${OBJRELS[@]}"; do
  [ "$o" = "src/main.o" ] && continue
  LINKOBJS+=("build/$o")
done

# -Wl,--wrap=exit lets the harness catch the parsers' direct exit()-on-error (see fuzz_kgt.c).
WRAP="-Wl,--wrap=exit"

# 3) Mayhem fuzz target → build/bin/kgt (in-process libFuzzer over the parser+render paths)
# shellcheck disable=SC2086
$CC $FUZZ_FLAGS $LIB_FUZZING_ENGINE $WRAP -I src \
    mayhem/fuzz_kgt.c "${LINKOBJS[@]}" build/asan_default_options.o -lm \
    -o build/bin/kgt

# 4) standalone reproducer (deterministic single-input main) → build/kgt-standalone
# shellcheck disable=SC2086
$CC $FUZZ_FLAGS -fsanitize=fuzzer-no-link $WRAP -I src \
    mayhem/fuzz_kgt.c "$STANDALONE_FUZZ_MAIN" "${LINKOBJS[@]}" build/asan_default_options.o -lm \
    -o build/kgt-standalone
