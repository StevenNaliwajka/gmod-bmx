#!/usr/bin/env bash
# Run the gamemode's and the map's offline suites against THIS checkout of the addon. Both boot
# the addon in its shim, so a change here can break them, and until 1.5.0 nobody heard of it
# before their own next push.
#
#   MODE_DIR=../gmod-bmx-mode MAP_DIR=../petopia_bmx_fall tools/test-siblings.sh
#   SIBLING_URL=https://.../gmod tools/test-siblings.sh     clones them
#   in a CI job: nothing to set, they are cloned with the job's token
#
# A clone is the branch of the same name as this one (SIBLING_REF) where the other repository
# has it, so a release branch is tested with its own companions, else main. SIBLING_JOBS test
# processes at a time (2). Exit 1 if either suite fails, after both have run.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export BMX_ADDON="$ROOT"
LUA="${LUA:-$(command -v luajit || command -v lua5.1)}"
[ -n "$LUA" ] || { echo "no luajit or lua5.1 here" >&2; exit 2; }
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

# GitLab takes a token over https only; the runner hands the job the CA that signed it. The
# host is the one this checkout came from: CI_SERVER_HOST is the public name, which a job's VM
# has no way to.
if [ -z "${SIBLING_URL:-}" ] && [ -n "${CI_JOB_TOKEN:-}" ]; then
  host="$(git -C "$ROOT" remote get-url origin | sed -E 's#^[a-z]+://([^@/]*@)?([^/]+)/.*#\2#')"
  SIBLING_URL="https://gitlab-ci-token:${CI_JOB_TOKEN}@${host}/${CI_PROJECT_NAMESPACE}"
  [ -z "${CI_SERVER_TLS_CA_FILE:-}" ] || export GIT_SSL_CAINFO="$CI_SERVER_TLS_CA_FILE"
  echo "cloning from $host"
fi

get() {   # get <repo> <dir given or empty>: prints the folder to use
  if [ -n "$2" ]; then (cd "$2" && pwd); return; fi
  [ -n "${SIBLING_URL:-}" ] || { echo "set SIBLING_URL, or MODE_DIR and MAP_DIR" >&2; return 1; }
  if [ -n "${SIBLING_REF:-}" ] && git clone -q --depth 1 --branch "$SIBLING_REF" "$SIBLING_URL/$1.git" "$work/$1" 2>/dev/null; then :
  else rm -rf "${work:?}/$1"; git clone -q --depth 1 "$SIBLING_URL/$1.git" "$work/$1" || return 1; fi
  echo "$work/$1"
}

bad=0
for s in "gmod-bmx-mode ${MODE_DIR:-}" "petopia_bmx_fall ${MAP_DIR:-}"; do
  repo="${s%% *}"
  if ! dir="$(get "$repo" "${s#* }")"; then echo "FAIL $repo: no checkout"; bad=1; continue; fi
  echo "== $repo at $(git -C "$dir" log -1 --format='%h %s' 2>/dev/null | cut -c1-90)"
  n=0; failed=0; ls "$dir"/tests/test_*.lua | xargs -n1 basename | sed 's/\.lua$//' > "$work/$repo.list"
  # A process per file, as tools/run-tests.sh does here.
  xargs -P "${SIBLING_JOBS:-2}" -I{} bash -c '
    cd "$1" || exit 1
    BMX_TEST_FILE="$2" timeout -k 10 1800 "$3" tests/run.lua "$2:" > "$4.$2.out" 2>&1; echo "$?" > "$4.$2.rc"' \
    _ "$dir" {} "$LUA" "$work/$repo" < "$work/$repo.list"
  while read -r f; do
    sum="$(grep -E '^[0-9]+ passed, [0-9]+ failed, [0-9]+ run' "$work/$repo.$f.out" | tail -1)"
    if [ "$(cat "$work/$repo.$f.rc" 2>/dev/null)" = 0 ] && [ -n "$sum" ]; then echo "  ok   $f: $sum"
    else failed=1; echo "FAIL $f: ${sum:-no summary}"; awk '/^FAIL /,0' "$work/$repo.$f.out" | head -30; [ -n "$sum" ] || tail -5 "$work/$repo.$f.out"; fi
    n=$((n + 1))
  done < "$work/$repo.list"
  [ "$n" -gt 0 ] || { echo "FAIL $repo: no test files"; failed=1; }
  [ "$failed" = 0 ] || bad=1
done
exit "$bad"
