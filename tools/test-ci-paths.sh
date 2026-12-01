#!/usr/bin/env bash
# Every tracked top-level path is either one the game server runs (listed under
# &server_paths in .gitlab-ci.yml: a push touching it runs deploy-dev and the headless
# suite) or prose that cannot move a physics case (*.md, docs/, LICENSE, .github/).
# A new top-level file or folder in neither fails here, so it can never silently skip
# the headless suite.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
listed="$(awk '/&server_paths/ {on=1; next} on && /^ *- / {sub(/^ *- */, ""); gsub(/"/, ""); print; next} on {exit}' .gitlab-ci.yml)"
[ -n "$listed" ] || { echo "FAIL no &server_paths list in .gitlab-ci.yml"; exit 1; }
bad=0
while read -r top; do
  case "$top" in *.md|docs|LICENSE|.github) continue ;; esac
  if grep -qxF "$top" <<<"$listed" || grep -qxF "$top/**/*" <<<"$listed"; then continue; fi
  echo "FAIL $top is tracked but neither prose nor in .gitlab-ci.yml's &server_paths"
  bad=1
done < <(git ls-files | cut -d/ -f1 | sort -u)
# and the docs-only skip must not drop a path the list names but the repo no longer has
while read -r p; do
  base="${p%%/\*\**}"
  [ -e "$base" ] || { echo "FAIL &server_paths names $p, which is not in the repo"; bad=1; }
done <<<"$listed"
[ "$bad" = 0 ] && echo "  ok every tracked top-level path is server code or prose"
exit "$bad"
