#!/bin/sh
# Tests for scripts/memory-fit-check.sh with fixture cgroup, PSI, swap and state files.
set -eu

TESTS_DIR="$(
  unset CDPATH
  cd -- "$(dirname -- "$0")" && pwd
)"
readonly TESTS_DIR
readonly CHECK="$TESTS_DIR/../memory-fit-check.sh"
# shellcheck source=lib.sh
. "$TESTS_DIR/lib.sh"

make_work test_memory_fit_check
readonly CG="$WORK/cg" STATE="$WORK/state" PSI="$WORK/psi" SWAP="$WORK/meminfo"
readonly TODAY=20000
readonly NOW=$((TODAY * 86400 + 100))
mkdir -p "$CG"

# fixture CURRENT_MIB OOM_KILLS PSI_AVG300 SWAP_USED_KIB
fixture() {
  printf '%s\n' $(($1 * 1048576)) >"$CG/memory.current"
  printf 'low 0\nhigh 0\nmax 0\noom 0\noom_kill %s\n' "$2" >"$CG/memory.events"
  printf 'some avg10=0.00 avg60=0.00 avg300=%s total=1\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' "$3" >"$PSI"
  printf 'SwapTotal: 1000000 kB\nSwapFree: %s kB\n' $((1000000 - $4)) >"$SWAP"
}

reset_state() {
  rm -rf "$STATE"
  fixture 400 0 0.00 0
}

# check FLOOR [MAX [RAM]]: one run at RAM (default 2048), min 1024, max MAX (default 8192).
check() {
  env NOW="$NOW" PSI_FILE="$PSI" SWAP_FILE="$SWAP" \
    sh "$CHECK" "$STATE" "$CG" "${3:-2048}" "$1" 1024 "${2:-8192}"
}

# history DAYS MAX_MIB FLAG: one daily line per day, ending today.
history() {
  mkdir -p "$STATE"
  : >"$STATE/daily"
  _history_i=$(($1 - 1))
  while [ "$_history_i" -ge 0 ]; do
    printf '%s %s %s\n' $((TODAY - _history_i)) "$2" "$3" >>"$STATE/daily"
    _history_i=$((_history_i - 1))
  done
}

reset_state
assert_eq "first calm run stays" "stay" "$(check 1024)"
assert_eq "a sample is recorded" 1 "$(wc -l <"$STATE/samples" | tr -d ' ')"
assert_eq "today's daily maximum is recorded" "$TODAY 400 0" "$(cat "$STATE/daily")"
for _i in 1 2 3 4; do check 1024 >/dev/null; done
assert_eq "only the last 3 samples are kept" 3 "$(wc -l <"$STATE/samples" | tr -d ' ')"
assert_eq "output is exactly one line" 1 "$(check 1024 | wc -l | tr -d ' ')"

# oom_kill growth
reset_state
check 1024 >/dev/null
fixture 400 1 0.00 0
assert_eq "oom_kill growth doubles the floor" "up 2048" "$(check 1024)"
assert_eq "no further growth stays" "stay" "$(check 1024)"
reset_state
fixture 400 5 0.00 0
assert_eq "an oom_kill count seen first is not growth" "stay" "$(check 1024)"
fixture 400 6 0.00 0
assert_eq "growth from a nonzero count" "up 2048" "$(check 1024)"
fixture 400 7 0.00 0
assert_eq "next power of two above a non-power floor" "up 2048" "$(check 1500)"
fixture 400 8 0.00 0
assert_eq "a power-of-two floor doubles" "up 4096" "$(check 2048)"
fixture 400 9 0.00 0
assert_eq "target is capped at the maximum" "up 3000" "$(check 2048 3000)"
fixture 400 10 0.00 0
assert_eq "growth at the maximum is at-max" "at-max" "$(check 8192)"

# pressure stall
reset_state
fixture 400 0 12.00 0
assert_eq "one pressured sample stays" "stay" "$(check 1024)"
assert_eq "two pressured samples stay" "stay" "$(check 1024)"
assert_eq "three consecutive pressured samples go up" "up 2048" "$(check 1024)"
reset_state
fixture 400 0 12.00 0
check 1024 >/dev/null
check 1024 >/dev/null
fixture 400 0 9.99 0
assert_eq "a calm sample breaks the run" "stay" "$(check 1024)"
fixture 400 0 10.00 0
assert_eq "10.00 counts, but only one in a row" "stay" "$(check 1024)"
reset_state
fixture 400 0 12.00 0
for _i in 1 2; do check 8192 >/dev/null; done
assert_eq "sustained pressure at the maximum is at-max" "at-max" "$(check 8192)"

# use above 85% of RAM
reset_state
fixture 1800 0 0.00 0
check 1024 >/dev/null
check 1024 >/dev/null
assert_eq "three samples above 85% go up" "up 2048" "$(check 1024)"
reset_state
fixture 1740 0 0.00 0
for _i in 1 2; do check 1024 >/dev/null; done
assert_eq "exactly 85% is not above" "stay" "$(check 1024)"
reset_state
fixture 1800 0 0.00 0
check 1024 >/dev/null
fixture 400 0 0.00 0
check 1024 >/dev/null
fixture 1800 0 0.00 0
assert_eq "a low sample breaks the run" "stay" "$(check 1024)"
reset_state
fixture 1800 0 0.00 0
assert_eq "two high samples stay" "stay" "$( check 1024 >/dev/null; check 1024)"

# quiet window for down
reset_state
history 15 400 0
assert_eq "15 quiet days halve the floor" "down 1024" "$(check 2048)"
reset_state
history 15 400 0
assert_eq "down floors at the minimum" "down 1024" "$(check 1536)"
reset_state
history 15 400 0
assert_eq "no down at the minimum" "stay" "$(check 1024)"
reset_state
history 14 400 0
assert_eq "14 days of entries span only 13 days" "stay" "$(check 2048)"
reset_state
history 15 400 0
printf '%s 512 0\n' "$TODAY" >>"$STATE/daily"
assert_eq "a maximum at 25% of RAM is not under" "stay" "$(check 2048)"
reset_state
history 15 400 0
printf '%s 511 0\n' "$((TODAY - 5))" >>"$STATE/daily"
assert_eq "a maximum just under 25% of RAM allows down" "down 1024" "$(check 2048)"
reset_state
history 15 400 1
assert_eq "pressure in the window blocks down" "stay" "$(check 2048)"
reset_state
history 30 400 0
printf '%s 400 1\n' "$((TODAY - 20))" >"$STATE/daily.new"
{ cat "$STATE/daily.new"; cat "$STATE/daily"; } >"$STATE/daily.all"
mv "$STATE/daily.all" "$STATE/daily"
rm "$STATE/daily.new"
assert_eq "pressure older than 14 days is ignored" "down 1024" "$(check 2048)"
reset_state
history 15 400 0
fixture 400 0 0.00 4096
assert_eq "swap in use blocks down" "stay" "$(check 2048)"
reset_state
history 15 400 0
fixture 600 0 0.00 0
assert_eq "today's own maximum counts" "stay" "$(check 2048)"
reset_state
history 40 400 0
check 2048 >/dev/null
assert_eq "daily history keeps 30 days" 30 "$(wc -l <"$STATE/daily" | tr -d ' ')"

# unreadable input always stays and records nothing
unreadable() {
  reset_state
  "$@"
  assert_eq "$_unreadable_name stays" "stay" "$(check 1024)"
  assert_eq "$_unreadable_name records nothing" "no" "$([ -e "$STATE/samples" ] && echo yes || echo no)"
}
_unreadable_name="missing memory.current"
unreadable rm "$CG/memory.current"
_unreadable_name="non-numeric memory.current"
unreadable sh -c "echo max >'$CG/memory.current'"
_unreadable_name="missing memory.events"
unreadable rm "$CG/memory.events"
_unreadable_name="memory.events without oom_kill"
unreadable sh -c "echo 'oom 0' >'$CG/memory.events'"
_unreadable_name="missing PSI file"
unreadable rm "$PSI"
_unreadable_name="PSI without a some line"
unreadable sh -c "echo 'full avg300=1.00' >'$PSI'"
_unreadable_name="missing swap source"
unreadable rm "$SWAP"
_unreadable_name="swap source without SwapFree"
unreadable sh -c "echo 'SwapTotal: 1 kB' >'$SWAP'"
reset_state
history 15 400 0
rm "$PSI"
assert_eq "unreadable input stays even when down is due" "stay" "$(check 2048)"
reset_state
mkdir -p "$STATE"
echo garbage >"$STATE/samples"
assert_eq "corrupt history stays" "stay" "$(check 1024 2>/dev/null)"
assert_eq "corrupt samples are dropped" "no" "$([ -e "$STATE/samples" ] && echo yes || echo no)"
check 1024 >/dev/null 2>&1
assert_eq "a run after the drop records again" 1 "$(wc -l <"$STATE/samples" | tr -d ' ')"
reset_state
mkdir -p "$STATE"
echo garbage >"$STATE/daily"
assert_eq "corrupt daily history stays" "stay" "$(check 1024 2>/dev/null)"
assert_eq "corrupt daily history is dropped" "no" "$([ -e "$STATE/daily" ] && echo yes || echo no)"
assert_eq "no temp file is left behind" 0 "$(find "$STATE" -name '*.tmp.*' | wc -l | tr -d ' ')"
assert_eq "the reason is on stderr" 1 "$(reset_state; mkdir -p "$STATE"; echo garbage >"$STATE/daily"; check 1024 2>&1 >/dev/null | grep -c 'unreadable history')"

# sparse history never counts as quiet
reset_state
mkdir -p "$STATE"
printf '%s 400 0\n%s 400 0\n' "$((TODAY - 21))" "$((TODAY - 1))" >"$STATE/daily"
assert_eq "two samples three weeks apart are not a quiet window" "stay" "$(check 2048)"

# a resize starts over
reset_state
history 15 400 0
check 2048 >/dev/null
assert_eq "down fires at the recorded RAM" "down 1024" "$(check 2048)"
assert_eq "a new RAM size drops the old history" "stay" "$(check 1024 8192 1024)"
assert_eq "only today's line survives a resize" 1 "$(wc -l <"$STATE/daily" | tr -d ' ')"
assert_eq "the new size is remembered" 1024 "$(cat "$STATE/ram")"
reset_state
fixture 400 0 12.00 0
check 1024 >/dev/null
check 1024 >/dev/null
assert_eq "pressure up fires before a resize" "up 2048" "$(check 1024)"
assert_eq "the same trigger does not repeat on the new size" "stay" "$(check 2048 8192 4096)"

assert_status "missing args" 2 sh "$CHECK"
assert_status "non-numeric floor" 2 sh "$CHECK" "$STATE" "$CG" 2048 big 1024 8192
assert_status "min above max" 2 sh "$CHECK" "$STATE" "$CG" 2048 2048 8192 1024
assert_status "floor below min" 2 sh "$CHECK" "$STATE" "$CG" 2048 512 1024 8192
assert_status "floor above max" 2 sh "$CHECK" "$STATE" "$CG" 2048 16384 1024 8192
assert_status "zero RAM" 2 sh "$CHECK" "$STATE" "$CG" 0 1024 1024 8192
assert_eq "usage on stderr" "1" "$(sh "$CHECK" 2>&1 >/dev/null | grep -c -i usage)"

finish
