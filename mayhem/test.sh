#!/usr/bin/env bash
#
# mayhem/test.sh — behavioral oracle for kgt.
#
# AUTHORED oracle: upstream ships NO unit/functional test suite (the only `test::` target in the
# Makefile is an Emscripten-only wasm smoke check; tests_found=0). This is a known-answer suite
# built on upstream's own examples/ grammars: each case runs the oracle build of kgt
# (build-test/bin/kgt, built by mayhem/build.sh) converting an example grammar between dialects
# and diffs the FULL output against a committed golden (mayhem/tests/golden/). A neutered kgt
# (exit(0), empty output) fails every case. Also asserts kgt REJECTS malformed input non-zero.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
cd "$SRC"

emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

KGT=build-test/bin/kgt
GOLD=mayhem/tests/golden
[ -x "$KGT" ] || { echo "$KGT missing — mayhem/build.sh must build the oracle tree first" >&2; emit_ctrf kgt-known-answer 0 1; exit 1; }

pass=0; fail=0

# case <golden-name> <input-file> <input-lang> <output-lang>
case_run() {
  local name="$1" input="$2" il="$3" ol="$4" out=/tmp/kgt-oracle-out rc
  "$KGT" -l "$il" -e "$ol" < "$input" > "$out" 2>/dev/null; rc=$?
  if [ "$rc" -eq 0 ] && [ -s "$out" ] && cmp -s "$GOLD/$name" "$out"; then
    echo "PASS $name"; pass=$((pass+1))
  else
    echo "FAIL $name (rc=$rc)"; diff -u "$GOLD/$name" "$out" 2>&1 | head -10; fail=$((fail+1))
  fi
}

case_run bnf-to-wsn.txt        examples/bnf.bnf            bnf      wsn
case_run bnf-to-abnf.txt       examples/bnf.bnf            bnf      abnf
case_run bnf-to-iso-ebnf.txt   examples/bnf.bnf            bnf      iso-ebnf
case_run bnf-to-rrtext.txt     examples/bnf.bnf            bnf      rrtext
case_run wsn-to-bnf.txt        examples/bnf.wsn            wsn      bnf
case_run wsn-roundtrip.txt     examples/wsn.wsn            wsn      wsn
case_run abnf-to-bnf.txt       examples/datetime.abnf      abnf     bnf
case_run abnf-roundtrip.txt    examples/datetime.abnf      abnf     abnf
case_run abnf-roundtrip2.txt   examples/utf8.abnf          abnf     abnf
case_run iso-ebnf-to-bnf.txt   examples/expr-minus.iso-ebnf iso-ebnf bnf
case_run iso-ebnf-roundtrip.txt examples/expr-minus.iso-ebnf iso-ebnf iso-ebnf
case_run rbnf-to-bnf.txt       examples/expr-minus.rbnf    rbnf     bnf
case_run rbnf-roundtrip.txt    examples/gmpls.rbnf         rbnf     rbnf

# malformed input must be REJECTED (non-zero exit) — a neutered exit(0) kgt fails this too,
# and it must produce NO output on stdout.
badout="$(printf 'this is ;; not == a grammar {{{' | "$KGT" -l bnf -e bnf 2>/dev/null)"; badrc=$?
if [ "$badrc" -ne 0 ] && [ -z "$badout" ]; then
  echo "PASS reject-malformed"; pass=$((pass+1))
else
  echo "FAIL reject-malformed (rc=$badrc)"; fail=$((fail+1))
fi

emit_ctrf kgt-known-answer "$pass" "$fail"
