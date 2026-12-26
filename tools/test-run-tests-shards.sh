#!/usr/bin/env bash
# tools/run-tests.sh with a process per file (BMX_TEST_JOBS) runs exactly the cases one process
# runs, says so in one summary, fails when a case fails, still says "nothing matched", and stops
# and names a case that never ends, with nothing left running.
set -uo pipefail
cd "$(dirname "$0")/.."
fail() { echo "FAIL: $*"; exit 1; }
sum() { grep -Eo '^[0-9]+ passed, [0-9]+ failed, [0-9]+ run' | tail -1; }
# test_config: several files' cases; test_bikemodel: its cases lean on what earlier ones built,
# so it only passes with the whole file in one shard.
one=$(BMX_TEST_JOBS=1 ./tools/run-tests.sh test_config | sum)
three=$(BMX_TEST_JOBS=3 ./tools/run-tests.sh test_config | sum)
[ -n "$one" ] || fail "no summary from one process"
[ "$one" = "$three" ] || fail "one process said '$one', three at a time '$three'"
echo "  ok   one process and three at a time ran the same cases ($three)"
oks1=$(BMX_TEST_JOBS=1 ./tools/run-tests.sh test_bikemodel | grep -E '^  ok ' | sort | md5sum)
oks3=$(BMX_TEST_JOBS=3 ./tools/run-tests.sh test_bikemodel | grep -E '^  ok ' | sort | md5sum)
[ "$oks1" = "$oks3" ] || fail "the pool ran other cases than one process"
BMX_TEST_JOBS=3 ./tools/run-tests.sh test_bikemodel >/dev/null || fail "test_bikemodel fails in the pool (a file split across processes?)"
echo "  ok   the same case names, and a file whose cases share state still passes"
BMX_TEST_JOBS=2 ./tools/run-tests.sh no-such-case-anywhere >/dev/null; rc=$?
[ "$rc" = 2 ] || fail "nothing matched should exit 2, got $rc"
echo "  ok   nothing matched exits 2"
BMX_TEST_SHARD=3/2 lua5.1 tests/run.lua test_config >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] || fail "a bad shard should exit 2, got $rc"
echo "  ok   a bad shard is refused"
# A case that never ends: a stand-in Lua that lists one file, says which case it is on and hangs.
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/lua" <<'L'
#!/usr/bin/env bash
if [ "${BMX_TEST_LIST:-}" = 1 ]; then echo test_hang; exit 0; fi
echo "  ok   test_hang: a good one"; echo "  run  test_hang: round and round"
echo $$ > "$(dirname "$0")/pid"; exec sleep 300
L
chmod +x "$tmp/lua"
got=$(LUA="$tmp/lua" BMX_TEST_JOBS=2 BMX_TEST_FILE_S=2 ./tools/run-tests.sh); rc=$?
[ "$rc" = 1 ] || fail "a hung file should fail the run, got $rc"
grep -q 'FAIL test_hang stopped after 2s, in: test_hang: round and round' <<<"$got" || fail "the hung case is not named: $got"
kill -0 "$(cat "$tmp/pid")" 2>/dev/null && fail "the hung process is still running"
echo "  ok   a case that never ends is stopped, named and gone"
rm -f "$tmp/pid"
LUA="$tmp/lua" BMX_TEST_JOBS=2 BMX_TEST_FILE_S=200 ./tools/run-tests.sh >/dev/null 2>&1 & run=$!
for _ in $(seq 100); do [ -s "$tmp/pid" ] && break; sleep 0.1; done
kill -TERM "$run"; wait "$run" 2>/dev/null
for _ in $(seq 50); do kill -0 "$(cat "$tmp/pid")" 2>/dev/null || break; sleep 0.1; done
kill -0 "$(cat "$tmp/pid")" 2>/dev/null && { kill "$(cat "$tmp/pid")"; fail "a cancelled run left its test process running"; }
echo "  ok   a cancelled run takes its test processes with it"
