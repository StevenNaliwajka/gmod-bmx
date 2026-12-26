#!/usr/bin/env bash
# Executes bmx-test's evidence() in a sandbox: a wedge must save the server console and
# print its tail, and keep only the last ten copies. (ci-test.sh runs this.)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fn="$(sed -n '/^evidence() {/,/^}/p' "$HERE/bmx-test")"
[ -n "$fn" ] || { echo "FAIL: no evidence() in bmx-test"; exit 1; }
eval "$fn"
CONSOLE="$T/console.log"; export BMX_EVIDENCE_DIR="$T/keep"
seq 1 100 | sed 's/^/line /' > "$CONSOLE"
err="$(evidence 2>&1)"
n=$(ls "$T/keep"/wedge-*.log | wc -l)
[ "$n" -eq 1 ] || { echo "FAIL: expected 1 saved console, got $n"; exit 1; }
cmp -s "$CONSOLE" "$T/keep"/wedge-*.log || { echo "FAIL: saved copy differs"; exit 1; }
echo "$err" | grep -q "line 100" || { echo "FAIL: tail not printed"; exit 1; }
echo "$err" | grep -q "line 40$" && { echo "FAIL: printed more than 60 lines"; exit 1; }
for i in $(seq 1 12); do touch -d "-$i min" "$T/keep/wedge-old$i.log"; done
evidence >/dev/null 2>&1
n=$(ls "$T/keep"/wedge-*.log | wc -l)
[ "$n" -eq 10 ] || { echo "FAIL: expected 10 kept, got $n"; exit 1; }
echo "ok bmx-test evidence()"

# wait_for_addon(): a start that hangs before any Lua is made again, one the addon broke is not.
fn="$(sed -n '/^wait_for_addon() {/,/^}/p' "$HERE/bmx-test")"
[ -n "$fn" ] || { echo "FAIL: no wait_for_addon() in bmx-test"; exit 1; }
eval "$fn"
sleep() { :; }
say() { echo "say $*"; }
die() { echo "die $*"; exit 2; }
UNIT=gmod; BOOT_TIMEOUT=6; BOOT_TRIES=3; ADDON_DIR="$T/addon"
# A stand-in server: what start number N writes to the console is in $T/start.N.
systemctl() {
  [ "$1" = restart ] || return 0
  n=$(($(cat "$T/starts") + 1)); echo "$n" > "$T/starts"; cp "$T/start.$n" "$CONSOLE"
}
begin() { echo 0 > "$T/starts"; systemctl restart; }
hung="Network: IP 192.0.2.1, mode MP"
want() { # want <what> <exit> <starts> <text>
  [ "$rc" = "$2" ] && [ "$(cat "$T/starts")" = "$3" ] && grep -q "$4" <<<"$out" \
    || { echo "FAIL: $1: exit $rc, $(cat "$T/starts") starts: $out"; exit 1; }
}
for i in 1 2 3; do echo "$hung" > "$T/start.$i"; done
begin; rc=0; out="$(wait_for_addon 2>&1)" || rc=$?; want "hung three times" 2 3 "no Lua ran"
echo "[BMX] 1.5.0 loaded (server)" >> "$T/start.2"
begin; rc=0; out="$(wait_for_addon 2>&1)" || rc=$?; want "hung once" 0 2 "addon loaded"
echo "[ERROR] addons/bmx/lua/bmx/sh_bikes.lua:12: unexpected symbol" >> "$T/start.1"
begin; rc=0; out="$(wait_for_addon 2>&1)" || rc=$?; want "a Lua error" 2 1 "never finished"
echo "ok bmx-test wait_for_addon()"
