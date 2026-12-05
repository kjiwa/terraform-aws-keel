#!/bin/sh
# Tests for scripts/ci-modules.sh run from a copy in a fixture tree, with a
# stub terraform that records its arguments.
set -eu

TESTS_DIR="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
readonly TESTS_DIR
# shellcheck source=lib.sh
. "$TESTS_DIR/lib.sh"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/test_ci_modules.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
readonly CALLS="$WORK/terraform-calls"
mkdir -p "$WORK/bin" "$WORK/tree/scripts" "$WORK/tree/modules/alpha" "$WORK/tree/modules/beta" "$WORK/tree/modules/gamma"
cp "$TESTS_DIR/../ci-modules.sh" "$TESTS_DIR/../common.sh" "$WORK/tree/scripts/"
cat >"$WORK/bin/terraform" <<'STUB'
#!/bin/sh
printf '%s\n' "${1#-chdir=$WORK/tree/modules/} $2" >>"$CALLS"
[ "${FAIL:-}" != "${1#-chdir=$WORK/tree/modules/} $2" ] || exit 1
STUB
chmod +x "$WORK/bin/terraform"

run_ci() {
  : >"$CALLS"
  env PATH="$WORK/bin:$PATH" WORK="$WORK" CALLS="$CALLS" "$@" sh "$WORK/tree/scripts/ci-modules.sh"
}

calls_joined() {
  tr '\n' ',' <"$CALLS"
}

assert_status "all modules pass" 0 run_ci
assert_eq "each module is initialized, validated and tested in order" \
  "alpha init,alpha validate,alpha test,beta init,beta validate,beta test,gamma init,gamma validate,gamma test," \
  "$(calls_joined)"

assert_status "a failing validate fails the run" 1 run_ci "FAIL=beta validate"
assert_eq "the run stops at the failing step" \
  "alpha init,alpha validate,alpha test,beta init,beta validate," \
  "$(calls_joined)"

assert_status "arguments print usage" 2 env PATH="$WORK/bin:$PATH" sh "$WORK/tree/scripts/ci-modules.sh" extra
assert_status "missing terraform fails" 1 env PATH=/usr/bin:/bin /bin/sh "$WORK/tree/scripts/ci-modules.sh"

finish
