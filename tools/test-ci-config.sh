#!/usr/bin/env bash
# The CI file's promises: validate runs in the group's prebuilt image and, on the build cluster,
# reserves its whole 4Gi (runner 37's limit) so a full node queues it instead of evicting it; a
# headless job outlasts bmx-test's own ceiling, so a run that is too long says so itself. And no
# file holds a private address: the public copy on GitHub is refused whole over one.
set -uo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY' || exit 1
import re, sys
s = open(".gitlab-ci.yml").read()
v = s[s.index("\nvalidate:"):]
v = v[:re.search(r"\n\S", v[1:]).start() + 1]
ok = bool(re.search(r"\n  image: \S+/gmod-ttt/gmod-ci:", v)) and "KUBERNETES_MEMORY_REQUEST: 4Gi" in v
print("  ok   validate: gmod-ci image, reserves 4Gi" if ok else "FAIL: validate's image or memory request changed")
m = s[s.index("\nmode-and-map:"):]
m = m[:re.search(r"\n\S", m[1:]).start() + 1]
ok2 = "tools/test-siblings.sh" in m and "SIBLING_REF" in m
print("  ok   mode-and-map: runs the two companions' suites on this commit" if ok2 else "FAIL: mode-and-map no longer runs tools/test-siblings.sh")
top = int(re.search(r"BMX_RUN_MAX:-(\d+)", open("tools/server/bmx-test").read()).group(1))
ok3 = True
for job in ("headless", "headless:branch"):
    h = s[s.index("\n%s:" % job):]
    ok3 = ok3 and int(re.search(r"\n  timeout: (\d+)m", h).group(1)) * 60 >= top + 1200
print("  ok   headless: the job outlasts bmx-test's ceiling by 20 min" if ok3 else "FAIL: a headless job's timeout is under bmx-test's ceiling (%d s) plus 20 min" % top)
import subprocess
lan = re.compile(rb"(?<![\d.])(?:10\.\d{1,3}|192\.168|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}(?![\d.]|/\d)")
held = []
files = subprocess.run(["git", "-c", "safe.directory=*", "ls-files", "-z"], capture_output=True).stdout.decode().split("\0")
if len(files) < 100: sys.exit("FAIL: git lists %d files here, so none were checked for private addresses" % (len(files) - 1))
for f in files:
    if f and f != ".gitlab-ci.yml":
        try:
            if lan.search(open(f, "rb").read()): held.append(f)
        except OSError: pass
print("  ok   no file holds a private address" if not held else "FAIL: a private address in " + ", ".join(held))
sys.exit(0 if ok and ok2 and ok3 and not held else 1)
PY
