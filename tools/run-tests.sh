#!/usr/bin/env bash
# Run the OFFLINE suite: the real addon files, executed in a stock Lua 5.1
# against the GMod shim in tests/lib/gmod.lua. No game, no server, no client.
#
#   tools/run-tests.sh            every test
#   tools/run-tests.sh balance    only tests whose file or name contains it
#
# Uses luajit if there is one (what the game itself runs, and several times faster here), else
# lua5.1 (or a lua that reports 5.1), otherwise Docker, the same way tools/syntax-check.sh finds
# luac. Override with LUA=.
#
# This is the half of the testing story that needs nothing. The headless suite
# (bmx_test, lua/bmx/sv_test.lua) is the other half and needs a real Garry's Mod
# server; see docs/TESTING.md for which one covers what.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="${LUA_IMAGE:-nickblah/lua:5.1-luarocks-alpine}"

LUA="${LUA:-}"
if [ -z "$LUA" ]; then
  for cand in luajit lua5.1 lua; do
    if command -v "$cand" >/dev/null 2>&1 \
       && "$cand" -v 2>&1 | grep -qE 'Lua 5\.1|LuaJIT 2'; then
      LUA="$cand"; break
    fi
  done
fi

# A PROCESS PER TEST FILE, SIDE BY SIDE. The suite was one Lua thread, then n shards of it that
# held about 1 GB each, said nothing until the end and had no limit: a CI job ran out of its
# hour on 2026-12-25 without a word of which case it was on, and its processes lived on. Now
# each tests/test_*.lua runs in a process of its own (its cases share the file's locals, so
# the file is the unit), BMX_TEST_JOBS at a time, its lines are printed as it ends, its memory
# goes back, and one that is not done in BMX_TEST_FILE_S seconds is stopped and its case named.
# BMX_TEST_JOBS=1 is the old single process; default: the CPUs this process may use, at most 8.
jobs="${BMX_TEST_JOBS:-}"
if [ -z "$jobs" ]; then
  jobs=$(nproc 2>/dev/null || echo 1)
  if [ -r /sys/fs/cgroup/cpu.max ]; then
    read -r q p < /sys/fs/cgroup/cpu.max
    [ "$q" != max ] && [ "${p:-0}" -gt 0 ] && c=$(( (q + p - 1) / p )) && [ "$c" -lt "$jobs" ] && jobs=$c
  fi
  [ "$jobs" -gt 8 ] && jobs=8
  # ...and the memory: 8 shards in a 4 GiB job were OOM-killed (a process peaks near 1 GB,
  # 1.4 GB serially); 3 shards peaked at 3.0 GB together. A shard per BMX_TEST_SHARD_MB
  # (1200) of the memory the job can use.
  mem_kb=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null)
  if [ -r /sys/fs/cgroup/memory.max ] && read -r m < /sys/fs/cgroup/memory.max && [ "$m" != max ]; then
    [ -z "$mem_kb" ] || [ $((m / 1024)) -lt "$mem_kb" ] && mem_kb=$((m / 1024))
  fi
  if [ -n "$mem_kb" ]; then
    by_mem=$(( mem_kb / 1024 / ${BMX_TEST_SHARD_MB:-1200} )); [ "$by_mem" -lt 1 ] && by_mem=1
    [ "$by_mem" -lt "$jobs" ] && jobs=$by_mem
  fi
fi
case "$jobs" in ''|*[!0-9]*|0) jobs=1 ;; esac

if [ -n "$LUA" ] && [ "${BMX_TEST_JOBS:-}" = 1 ]; then
  cd "$ROOT" && exec "$LUA" tests/run.lua "$@"
fi
if [ -n "$LUA" ]; then
  cd "$ROOT" || exit 2
  out="$(mktemp -d)"; t0=$(date +%s); what="${1:-}"
  # The files with a matching case; the ones known to be slow first, so none is left to run alone at the end.
  BMX_TEST_LIST=1 "$LUA" tests/run.lua "$@" > "$out/list" 2> "$out/err"; rc=$?
  if [ "$rc" != 0 ]; then
    cat "$out/err" >&2; [ -s "$out/err" ] || echo "nothing matched $what"
    rm -rf "$out"; exit 2
  fi
  { grep -Fxf "$out/list" tests/slow-first.txt; grep -Fxvf tests/slow-first.txt "$out/list"; } > "$out/order"
  export LUA OUT="$out" LIMIT="${BMX_TEST_FILE_S:-900}"
  one() {
    f="$1"; shift; t=$(date +%s)
    BMX_TEST_FILE="$f" timeout --foreground -k 10 "$LIMIT" "$LUA" tests/run.lua "$@" > "$OUT/$f.out" 2>&1; rc=$?
    t=$(( $(date +%s) - t ))
    if ! grep -qE '^[0-9]+ passed, [0-9]+ failed, [0-9]+ run' "$OUT/$f.out"; then
      why="ended without a summary (exit $rc)"
      case "$rc" in 124|137) why="stopped after ${LIMIT}s" ;; esac
      { echo "FAIL $f $why, in: $(grep '^  run  ' "$OUT/$f.out" | tail -1 | cut -c8-)"
        grep -v '^  \(run\|ok\) ' "$OUT/$f.out" | tail -20 | sed 's/^/     /'; } > "$OUT/$f.dead"
    fi
    echo "$t $f" >> "$OUT/times"
    { flock 9; grep -E '^  (ok|FAIL) ' "$OUT/$f.out"; [ -f "$OUT/$f.dead" ] && head -1 "$OUT/$f.dead"
      echo "-- $f: ${t}s"; } 9> "$OUT/lock"
  }
  export -f one
  # A process group of its own (setsid; timeout --foreground stays in it), so one signal reaches every test process.
  setsid xargs -P "$jobs" -I{} bash -c 'one "$@"' _ {} "$@" < "$out/order" &
  pool=$!
  # Stopped from outside (a cancelled job): nothing of ours is left running.
  trap 'kill -TERM -- "-$pool" 2>/dev/null; rm -rf "$out"' EXIT
  trap 'exit 143' TERM INT HUP
  wait "$pool"
  passed=0; failed=0; ran=0
  while read -r f; do
    s=$(grep -E '^[0-9]+ passed, [0-9]+ failed, [0-9]+ run' "$out/$f.out" 2>/dev/null | tail -1)
    if [ -n "$s" ]; then
      set -- $s; passed=$((passed + $1)); failed=$((failed + $3)); ran=$((ran + $5))
    else failed=$((failed + 1)); fi
  done < "$out/order"
  echo; echo "on $("$LUA" -v 2>&1 | head -1 | cut -d' ' -f1,2)"; echo "slowest: $(sort -rn "$out/times" | head -8 | awk '{printf "%s %ss  ", $2, $1}')"; echo
  while read -r f; do
    if [ -f "$out/$f.dead" ]; then cat "$out/$f.dead"; else awk '/^FAIL /,0' "$out/$f.out" | grep -vE '^[0-9]+ passed, '; fi
  done < "$out/order"
  printf '\n%d passed, %d failed, %d run (%ds wall, %d at a time)\n' "$passed" "$failed" "$ran" "$(( $(date +%s) - t0 ))" "$jobs"
  [ "$failed" -gt 0 ] && exit 1
  exit 0
fi

if ! command -v docker >/dev/null 2>&1; then
  echo "ERROR: no Lua 5.1 and no docker. Install lua5.1, or set LUA=." >&2
  exit 2
fi
exec docker run --rm -v "$ROOT:/w:ro" -w /w "$IMAGE" lua tests/run.lua "$@"
