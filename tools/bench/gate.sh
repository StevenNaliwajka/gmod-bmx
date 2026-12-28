#!/usr/bin/env bash
# THE GPU GATE: the real-client benchmarks, run on the GPU client and judged against the
# budget (tools/bench/gate.py). The `gpu-bench` CI job runs this; so can a person.
#
#   tools/bench/gate.sh [OUT]        (default bench-out/)
#
# Borrows the GPU for the client VM, installs THIS working tree's addon, and runs:
#   camsweep.txt  every vehicle, 4 camera passes (no bad frame, every rider posed, <16.7 ms)
#   spawns.txt    every kind's first spawn, ridden away at once (no frame over 16.7 ms)
#   spawns2.txt   the same in a fresh session: a kind fails only if both go over
#   features.txt  every feature in its own scene (fps and server cost against baseline.json)
#   features2.txt the same again, only when a server time was over: a scene fails if both were
#   riders.txt    8 riders on bots in view, if the client can host a listen server (see sp.sh riders)
#   lowfps.txt    the camera sweep held to 30 fps, a weak PC's rate (no bad frame)
# then judges them. Exit 0 pass, 1 a budget broken, 2 the run could not be made.
#
# THE CLIENT. sp.sh drives it: BMX_SP_CLIENT (its ssh target) and BMX_SP_GMOD /
# BMX_SP_WORKSHOP (its garrysmod folder and Workshop content folder) must be set.
#
# THE CARD. BMX_GPU_CLAIM / BMX_GPU_RELEASE are the commands that borrow and return it,
# when the client VM shares a GPU with another machine (the CI job sets them). The claim
# command answers in JSON ("ok": true / false) and is retried every minute for
# BMX_GPU_WAIT minutes (default 60) while it refuses. Unset: no card to borrow, the
# client is used as it is. The card and the client are always given back, pass or fail
# (the trap).
#
# BMX_GATE_KEEP=1 leaves the card borrowed and the client as it is at the end, for more
# checks by hand (tools/bench/netdemo.sh, sp.sh p0); then `sp.sh restore` and the release.
# BMX_GATE_SKIP="riders lowfps" leaves benchmarks out (each one left out is said in the
# judgement as "not run"; camsweep, spawns and features are never optional).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT="${1:-$ROOT/bench-out}"
mkdir -p "$OUT"
SP="$HERE/sp.sh"
CLAIM="${BMX_GPU_CLAIM:-}"
RELEASE="${BMX_GPU_RELEASE:-true}"
SKIP=" ${BMX_GATE_SKIP:-} "
claimed=0
log() { printf '[gate %s] %s\n' "$(date +%H:%M:%S)" "$*"; }
cleanup() {
  if [ "${BMX_GATE_KEEP:-0}" = 1 ] && [ "$claimed" = 1 ]; then
    log "BMX_GATE_KEEP=1: the client and the GPU are left as they are (sp.sh restore, then release, when done)"
    return
  fi
  log "restoring the client"; "$SP" restore >/dev/null 2>&1 || true
  if [ "$claimed" = 1 ]; then log "returning the GPU"; $RELEASE || true; fi
}
trap cleanup EXIT

# The broker answers in JSON and exits 0 either way: a refusal ("the GPU is in use ...:
# revit.exe is running") is `"ok": false`, a grant `"ok": true` (perhaps "queued": the card
# is being handed over and the client VM starts in a minute or two; sp.sh ready waits).
granted() { local out; out="$($CLAIM 2>&1)"; echo "$out"
            ! grep -q '"ok": *false' <<<"$out" && grep -q '"ok": *true' <<<"$out"; }
if [ -z "$CLAIM" ]; then
  log "no BMX_GPU_CLAIM: the client's GPU is used as it is"; claimed=1
else
  log "borrowing the GPU: $CLAIM"
  for i in $(seq 1 "${BMX_GPU_WAIT:-60}"); do
    if granted; then claimed=1; break; fi
    log "refused (attempt $i), again in a minute"; sleep 60
  done
fi
[ "$claimed" = 1 ] || { log "never got the GPU"; exit 2; }

"$SP" ready || { log "the client never came up"; exit 2; }
inst=$("$SP" install 2>&1) || { log "install failed:"; echo "$inst" | sed 's/^/    /'; exit 2; }
echo "$inst" | grep -E "cannot find|installed lib|could not install" | sed 's/^/    /' || true
up=0
for _ in 1 2; do "$SP" launch >/dev/null && { up=1; break; }; log "no session, launching again"; done
if [ "$up" != 1 ]; then
  # What the client said: its launch log and the game's console (the fifth whole run,
  # 2026-11-11, never reached a session twice in 12 min, and the client was off again, with
  # the card, before anyone could look).
  log "the game never reached a session; the client's last words:"
  CLV="${BMX_SP_CLIENT:?set BMX_SP_CLIENT}"
  GV="${BMX_SP_GMOD:?set BMX_SP_GMOD}"
  ssh -o BatchMode=yes "$CLV" "tail -n 25 /tmp/gmod-sp.log; echo ---; tail -n 40 $GV/console.log" 2>&1 | sed 's/^/    /'
  exit 2
fi

bench() {  # name, then the command; its output to OUT/name.txt
  local name="$1"; shift
  case "$SKIP" in *" $name "*) log "skipping $name"; return 0 ;; esac
  log "running $name"
  "$@" > "$OUT/$name.txt" 2>&1 || log "$name exited $?"
  head -c 400 "$OUT/$name.txt" | head -3
}
bench camsweep "$SP" camsweep 4
bench spawns env SPAWN_RIDE=true "$SP" spawns
bench features "$SP" features
bench lowfps "$SP" lowfps 30
# Bots need player slots: the riders scene runs in a session of its own, a listen server.
case "$SKIP" in *" riders "*) ;; *)
  if BMX_SP_MAXPLAYERS=9 "$SP" launch >/dev/null; then bench riders "$SP" riders 8
  else log "no listen server session: riders not run"; fi ;;
esac
# EVERY FIRST SPAWN AGAIN, in a fresh session (models are built once a session): a kind's
# first ride fails only when both go over. One frame's spread on this client is 0.3-1.8 ms
# either side of the line, a different kind each run (runs 18-24); the owner's call,
# 2026-11-13: best of two spawns.
case "$SKIP" in *" spawns "*) ;; *)
  if "$SP" launch >/dev/null; then bench spawns2 env SPAWN_RIDE=true "$SP" spawns
  else log "no session for the second spawn bench"; fi ;;
esac

# A SERVER TIME OVER ITS CEILING IS MEASURED AGAIN, as a first spawn is: what else the box did
# in those seconds only adds to it, a different vehicle each run, and the code's own cost is
# held to the instruction by tests/test_perf.lua. A scene fails when both runs are over.
if over="$(python3 "$HERE/gate.py" server-over "$OUT")"; then
  log "server time over its ceiling ($over): the features again"
  if "$SP" launch >/dev/null; then bench features2 "$SP" features
  else log "no session for the second features run"; fi
fi

python3 "$HERE/gate.py" judge "$OUT" --json "$OUT/gate.json"
