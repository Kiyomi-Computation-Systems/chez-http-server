#!/bin/sh
# tests/build-vtest-kept.sh: when tests/build-vtest.sh keeps a binary and
# when it builds again, checked with fake binaries, so it needs no compiler.
# A rebuild is seen by its first step: the fake checkout holds no Makefile,
# so the script stops there with status 2. `make check-site-deps` runs it.
set -u
cd "$(dirname "$0")/.."
script=$PWD/tests/build-vtest.sh

scratch=$(mktemp -d "${TMPDIR:-/tmp}/build-vtest-test.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1" >&2; fails=$((fails + 1)); }

mkdir -p "$scratch/dir"
# fake STATUS PIN: a vtest that exits STATUS, stamped as built at PIN.
fake() {
  printf '#!/bin/sh\nexit %s\n' "$1" > "$scratch/vtest"
  chmod +x "$scratch/vtest"
  echo "$2" > "$scratch/vtest.pin"
}
run() { sh "$script" "$scratch/dir" abc "$scratch/build" "$scratch/vtest" > "$scratch/out" 2>&1; }

# vtest with no script to run answers its usage, status 1.
fake 1 abc
if run && grep -q 'is built at abc' "$scratch/out"; then
  pass "a binary that runs, stamped at the commit, is kept"
else
  fail "a binary that runs, stamped at the commit, was not kept: $(cat "$scratch/out")"
fi

# A binary linked against libraries that are gone: the loader's status.
fake 127 abc
run; status=$?
if [ "$status" -eq 2 ] && grep -q 'does not run' "$scratch/out" \
   && grep -q 'holds no vtest2 checkout' "$scratch/out"; then
  pass "a binary stamped at the commit that does not run is built again"
else
  fail "a binary that does not run: status $status, $(cat "$scratch/out")"
fi

fake 1 other
run; status=$?
if [ "$status" -eq 2 ] && grep -q 'holds no vtest2 checkout' "$scratch/out"; then
  pass "a binary stamped at another commit is built again"
else
  fail "a binary stamped at another commit: status $status, $(cat "$scratch/out")"
fi

[ "$fails" -eq 0 ] || { echo "build-vtest-kept: $fails failed" >&2; exit 1; }
echo "build-vtest-kept: all checks passed"
