#!/bin/sh
# Tests for scripts/docs.sh argument handling and download checks.
set -eu

TESTS_DIR="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
readonly TESTS_DIR
readonly DOCS="$TESTS_DIR/../docs.sh"
# shellcheck source=lib.sh
. "$TESTS_DIR/lib.sh"

assert_status "unknown flag prints usage" 2 sh "$DOCS" --chekc
assert_status "extra argument prints usage" 2 sh "$DOCS" --check extra
assert_status "stray word prints usage" 2 sh "$DOCS" check

make_work test_docs
mkdir -p "$WORK/bin"
cat >"$WORK/bin/curl" <<'STUB'
#!/bin/sh
while [ "$#" -gt 0 ]; do
  [ "$1" != "-o" ] || : >"$2"
  shift
done
STUB
printf '%s\n' '#!/bin/sh' 'exit 1' >"$WORK/bin/sha256sum"
cp "$WORK/bin/sha256sum" "$WORK/bin/shasum"
chmod +x "$WORK/bin/curl" "$WORK/bin/sha256sum" "$WORK/bin/shasum"

_test_out="$(env PATH="$WORK/bin:$PATH" XDG_CACHE_HOME="$WORK/cache" sh "$DOCS" --check 2>&1)" && _test_status=0 || _test_status=$?
assert_eq "a failing checksum tool fails the run" 1 "$_test_status"
case "$_test_out" in
*"cannot checksum"*) ;;
*) assert_eq "a failing checksum tool is named" "cannot checksum" "$_test_out" ;;
esac

finish
