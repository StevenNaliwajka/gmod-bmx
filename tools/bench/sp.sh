#!/usr/bin/env bash
# Drive a SINGLEPLAYER session on a test client (a Linux GMod client reached over ssh): the
# setup most players report from, every Workshop subscription mounted, no Steam login
# needed. The addon under test goes in as a legacy addon folder and the Workshop copy of
# BMX is moved aside while it runs (put back by `restore`). BMX_SP_CLEAN=1 (the default)
# moves EVERY Workshop subscription aside: the client is 32-bit, and a singleplayer
# session (server and client in one process) with a few hundred addons runs it out of
# memory ("Out of memory", 2026-11-08, 236 mounted). What is measured is this addon alone.
#
#   tools/bench/sp.sh install [REF]   this working tree's addon (or REF's) + the control addon + the sweep scripts
#   tools/bench/sp.sh launch [map]    start singleplayer (gm_flatgrass, sandbox); BMX_SP_CONNECT=host:port
#                                     joins that server instead (tools/bench/netdemo.sh)
#   tools/bench/sp.sh cmd 'LINE'      a console command in the session ("lua <code>" runs Lua)
#   tools/bench/sp.sh camsweep [passes] [ids]   the camera sweep (tools/ride/camsweep_*), results printed
#   tools/bench/sp.sh parked [TAG]   8 parked vehicles in view: frame times + a line profile
#   tools/bench/sp.sh spawns [IDS]    the first-spawn hitch: each kind spawned once, every frame logged
#                                     (SPAWN_INTENT=1.5 pointed at in the menu first; SPAWN_RIDE=true ridden)
#   tools/bench/sp.sh features       every feature in its own scene, client and server cost (~6 min)
#   tools/bench/sp.sh probe           the real-client cost probe (tools/bench/realprobe_*)
#   tools/bench/sp.sh shots DIR       copy the camera sweep's pictures here
#   tools/bench/sp.sh riders [N]      N bot riders (8) in view, then behind the camera: client + server cost
#                                     (needs a session launched with BMX_SP_MAXPLAYERS > N: a listen server)
#   tools/bench/sp.sh camshake [KINDS]  the camera's shake while riding: each kind straight, turning,
#                                     in a slalom and still, smoothing on and off, full rate and 30 fps
#   tools/bench/sp.sh flipshot DIR [IDS]  every skateboard flip with the real keys, photographed from beside
#   tools/bench/sp.sh lowfps [FPS] [passes]   the camera sweep with the game held to FPS (30), a weak PC
#   tools/bench/sp.sh icons RAWDIR [filter]   the icon studio (tools/icons/) in this session: the raw
#                                     pairs to RAWDIR, for tools/icons/compose.py. No server needed
#   tools/bench/sp.sh look DIR [reel] [filter]   every feature set up, photographed and recorded for a
#                                     person to check (look_sv.lua): reel "addon" (launch gm_construct) or
#                                     "city" (BMX_SP_EXTRA="<mode> <map>" at install, BMX_SP_GAMEMODE=bmx,
#                                     launch petopia_bmx_fall)
#   tools/bench/sp.sh ready           wait for the client VM to answer ssh and its Steam to be up
#   tools/bench/sp.sh restore         quit, remove what install added, put the Workshop copy back
#
# Needs (no defaults, they are your machine's):
#   BMX_SP_CLIENT     ssh target of the client, e.g. you@<client-host>
#   BMX_SP_GMOD       its garrysmod folder, e.g. ~/.steam/debian-installation/steamapps/common/GarrysMod/garrysmod
#                     written out in full (no ~)
#   BMX_SP_ARGS       (optional) more launch options, e.g. -noworkshop: a client whose account has
#                     many subscriptions downloads none of them
#   BMX_SP_WORKSHOP   its Workshop content folder (.../steamapps/workshop/content/4000), in full
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CL="${BMX_SP_CLIENT:?set BMX_SP_CLIENT to the ssh target of the test client (you@<client-host>)}"
# The Steam runtime the game runs in, picked on the client. A Steam update (2026-11-12) left
# ubuntu12_32/steam-runtime a stub ("This is not a complete version of the legacy Steam Runtime;
# try steamapps/common/LegacySteamRuntime"), and client.so lost NSS, gconf, libpng12, libgcrypt11:
# the game reached its menu but never loaded its client. LegacySteamRuntime first, then the
# copy Steam kept as steam-runtime.old if it is a full one, then whatever is there.
# BMX_SP_RUNTIME overrides it.
RTSEL="rt='${BMX_SP_RUNTIME:-}'; "'if [ -z "$rt" ]; then for c in ~/.steam/debian-installation/steamapps/common/LegacySteamRuntime/run.sh ~/.steam/steam/steamapps/common/LegacySteamRuntime/run.sh; do [ -x "$c" ] && rt=$c && break; done; fi; u=~/.steam/steam/ubuntu12_32; if [ -z "$rt" ]; then rt=$u/steam-runtime/run.sh; if [ -L "$rt" ] && [ -d $u/steam-runtime.old/i386/usr/lib ] && [ -x $u/steam-runtime.old/run.sh ]; then rt=$u/steam-runtime.old/run.sh; fi; fi'
G="${BMX_SP_GMOD:?set BMX_SP_GMOD to the garrysmod folder of the client (a full path)}"
WS="${BMX_SP_WORKSHOP:?set BMX_SP_WORKSHOP to the steamapps/workshop/content/4000 folder (a full path)}"
BMX_WS=3814420080
r() { ssh -o BatchMode=yes "$CL" "$@"; }
cmd() { printf '%s\n' "$1" | r "cat >> $G/data/probe/cmd.txt"; }
# THE WINDOW MUST HAVE FOCUS: an unfocused game is held to 20 fps whatever it draws (no
# window manager on the virtual display, so nothing ever focuses it; 2026-11-08: 20.0 fps
# unfocused, 291 focused, same scene).
focus() { r 'export DISPLAY=:1; w=$(xdotool search --name "Garry" | head -1); [ -n "$w" ] && xdotool windowfocus "$w"; true'; }
waitfile() { for _ in $(seq 1 "${2:-600}"); do r "grep -q DONE $G/data/$1 2>/dev/null" && return 0; sleep 2; done; return 1; }
case "${1:-}" in
  ready)
    # After the VM boots: ssh, then Steam's web helper (Steam signed in), then a settle. A
    # game launched before Steam is up hangs on "Failed to initialize Steamworks API".
    for _ in $(seq 1 90); do r true 2>/dev/null && break; sleep 5; done
    r true || { echo "no ssh to $CL"; exit 1; }
    for _ in $(seq 1 60); do r 'pgrep -f steamwebhelper >/dev/null' && break; sleep 5; done
    r 'pgrep -f steamwebhelper >/dev/null' || { r 'systemctl --user start steam' || true; sleep 60; }
    sleep "${BMX_SP_SETTLE:-45}"; echo ready ;;
  install)
    r "mkdir -p $G/data/probe; rm -rf $G/addons/gmod-bmx-dev $G/addons/bmxprobe; [ -d $WS/$BMX_WS ] && mv $WS/$BMX_WS $WS/.$BMX_WS.aside || true"
    if [ "${BMX_SP_CLEAN:-1}" = 1 ]; then r "[ -d $WS ] && [ ! -e $WS.clean-aside ] && mv $WS $WS.clean-aside && mkdir -p $WS; true"; fi
    # install [REF]: a commit's addon (git archive), or this working tree's by default.
    if [ -n "${2:-}" ]; then
      (cd "$ROOT" && git archive "$2" addon.json lua materials sound) | r "mkdir -p $G/addons/gmod-bmx-dev && tar xf - -C $G/addons/gmod-bmx-dev"
    else
      (cd "$ROOT" && tar cf - $(ls -d addon.json lua materials models sound 2>/dev/null)) | r "mkdir -p $G/addons/gmod-bmx-dev && tar xf - -C $G/addons/gmod-bmx-dev"
    fi
    (cd "$HERE/probe_addon" && tar cf - .) | r "mkdir -p $G/addons/bmxprobe && tar xf - -C $G/addons/bmxprobe"
    # BMX_SP_EXTRA: other addon folders to install with it (the gamemode, a map), space separated.
    for x in ${BMX_SP_EXTRA:-}; do
      n="bmxextra-$(basename "$x")"
      (cd "$x" && tar cf - $(ls -d lua gamemodes maps materials models sound addon.json 2>/dev/null)) | r "rm -rf $G/addons/$n; mkdir -p $G/addons/$n && tar xf - -C $G/addons/$n"
    done
    for f in "$ROOT/tools/ride/camsweep_sv.lua" "$ROOT/tools/bench/realprobe_sv.lua"; do scp -q "$f" "$CL:$G/addons/bmxprobe/lua/$(basename "$f")"; done
    scp -q "$ROOT/tools/ride/camsweep_cl.lua" "$CL:$G/data/camsweep_cl.txt"
    scp -q "$ROOT/tools/bench/realprobe_cl.lua" "$CL:$G/data/realprobe_cl.txt"
    # THE GAME'S OWN LIBRARIES. A Garry's Mod update left client.so needing GTK 2, which the
    # client did not have ("Couldn't load ... client.so: libgtk-x11-2.0.so.0: cannot open
    # shared object file", 2026-11-11): the game never reached a session, in two runs.
    # Checked inside the Steam runtime with the game's own bin folders on the path (without
    # them its tier0, vstdlib, steam_api... read as missing, and a run was stopped for
    # nothing). What is still missing is named; GTK 2 is installed if sudo needs no password.
    # A warning, not a stop: the gate prints the game's console if no session comes up.
    missing=$(r "$RTSEL; cd $G/.. && LD_LIBRARY_PATH=$G/bin:$G/../bin:\${LD_LIBRARY_PATH:-} \$rt ldd garrysmod/bin/client.so 2>/dev/null | awk '/not found/{print \$1}' | sort -u | tr '\n' ' '")
    if [ -n "${missing// /}" ]; then
      echo "client.so cannot find: $missing"
      # Debian i386 packages for what a GMod update has been seen to need (GTK 2 on 11-11;
      # NSS/NSPR on 11-12, "client.so: libnss3.so: cannot open shared object file").
      pkgs=""
      case "$missing" in *libgtk-x11-2.0*|*libgdk-x11-2.0*) pkgs="$pkgs libgtk2.0-0:i386" ;; esac
      case "$missing" in *libnss3*|*libnssutil3*|*libsmime3*) pkgs="$pkgs libnss3:i386" ;; esac
      case "$missing" in *libnspr4*|*libplc4*|*libplds4*) pkgs="$pkgs libnspr4:i386" ;; esac
      if [ -n "$pkgs" ]; then
        r "sudo -n dpkg --add-architecture i386 && sudo -n apt-get update -qq && sudo -n DEBIAN_FRONTEND=noninteractive apt-get install -y -qq$pkgs" \
          && echo "installed$pkgs" \
          || echo "could not install$pkgs on $CL (sudo needs a password): install it by hand"
      fi
    fi
    echo "installed ${2:-$(cd "$ROOT" && git describe --always --dirty)}" ;;
  launch)
    # An unfocused window sleeps engine_no_focus_sleep (50 ms) a frame: exactly 20 fps on a
    # virtual display whatever the scene costs, which hides every frame time (2026-11-08).
    r "for l in 'engine_no_focus_sleep 0' 'fps_max 300' 'mat_vsync 0'; do grep -qxF \"\$l\" $G/cfg/autoexec.cfg || echo \"\$l\" >> $G/cfg/autoexec.cfg; done"
    # (the old game gone before its log is cleared: a dying session wrote "player ready")
    r "pkill -f GarrysMod/hl2_linu[x]; sleep 2; pkill -9 -f GarrysMod/hl2_linu[x]; while pgrep -f GarrysMod/hl2_linu[x] >/dev/null; do sleep 1; done; rm -f $G/data/probe/cmd.txt $G/data/probe/log.txt; true"
    # -f -n: the game keeps the session's channel open, so a plain ssh never came back
    ssh -f -n -o BatchMode=yes "$CL" "$RTSEL; echo runtime \$rt; cd $G/.. && export DISPLAY=:1 SteamAppId=4000 SteamGameId=4000 __GL_SYNC_TO_VBLANK=0 vblank_mode=0 && setsid \$rt ./hl2.sh -game garrysmod -windowed -noborder -w 1280 -h 960 -novid -nojoy -condebug ${BMX_SP_ARGS:-} +gamemode ${BMX_SP_GAMEMODE:-sandbox} $(if [ -n "${BMX_SP_CONNECT:-}" ]; then echo "+connect $BMX_SP_CONNECT"; else echo "+maxplayers ${BMX_SP_MAXPLAYERS:-1} $([ "${BMX_SP_MAXPLAYERS:-1}" -gt 1 ] && echo "+sv_lan 1") +map ${2:-gm_flatgrass}"; fi) >/tmp/gmod-sp.log 2>&1 </dev/null & disown"; echo launched
    for _ in $(seq 1 150); do r "grep -q 'player ready' $G/data/probe/log.txt 2>/dev/null" && { focus; echo "session up"; exit 0; }; sleep 2; done
    echo "no session after 5 min"; exit 1 ;;
  cmd) cmd "$2" ;;
  blocker)
    # on|off: another addon's PrePlayerDraw returning false, ahead of BMX's (probe_addon/lua/blocker_cl.txt)
    if [ "${2:-on}" = on ]; then
      scp -q "$HERE/probe_addon/lua/blocker_cl.txt" "$CL:$G/data/blocker_cl.txt"
      cmd 'lua BroadcastLua([[RunString(file.Read("blocker_cl.txt","DATA"),"blocker")]])'
      sleep 2; r "cat $G/data/probe/blocker.txt"
    else
      cmd 'lua BroadcastLua([[if BLOCKER_NAME then hook.Remove("PrePlayerDraw", BLOCKER_NAME) end]])'
    fi ;;
  focus) focus ;;
  camsweep)
    focus
    r "rm -rf $G/data/camsweep; rm -f $G/data/camsweep_noshots.txt"
    [ "${BMX_SWEEP_NOSHOTS:-0}" = 1 ] && r "touch $G/data/camsweep_noshots.txt"
    cmd "lua include(\"camsweep_sv.lua\")"; sleep 1; cmd "camsweep_owner *"; cmd "camsweep_push"; sleep 3
    cmd "camsweep_run ${2:-4} $(echo "${3:-}" | tr , " ")"
    waitfile camsweep/result.txt 900 || echo "(timed out)"
    r "cat $G/data/camsweep/result.txt" ;;
  probe)
    focus
    r "rm -rf $G/data/realprobe"
    cmd "lua include(\"realprobe_sv.lua\")"; sleep 1; cmd "realprobe_owner *"; cmd "realprobe_push"; sleep 4
    cmd "realprobe_run"
    waitfile realprobe/result.txt 200 || echo "(timed out)"
    r "cat $G/data/realprobe/result.txt" ;;
  parked)
    # 8 parked vehicles of mixed kinds in view (probe_addon/lua/parked_sv.lua), their models
    # built; 6 s timed (frame times + the addon's hooks), then 8 s profiled (lines).
    focus
    T="${2:-parked}"
    r "rm -f $G/data/probe/$T.txt"
    cmd 'lua include("parked_sv.lua")'
    cmd 'lua BroadcastLua([[RunString(file.Read("realprobe_cl.txt","DATA"),"realprobe")]])'
    sleep 15; focus
    cmd "lua BroadcastLua([[REALPROBE.Measure(\"$T\", 6, function(s) file.Write(\"probe/$T.txt\", s) REALPROBE.Profile(8, function(p) file.Append(\"probe/$T.txt\", \"\\n\" .. p) end) end)]])"
    for _ in $(seq 1 30); do r "grep -q profile: $G/data/probe/$T.txt 2>/dev/null" && break; sleep 2; done
    r "cat $G/data/probe/$T.txt" ;;
  spawns)
    # each kind spawned once (a first spawn: its model is built), every frame for 5 s after
    focus
    r "rm -f $G/data/probe/spawns.txt"
    scp -q "$HERE/probe_addon/lua/spawnprobe_cl.txt" "$CL:$G/data/spawnprobe_cl.txt"
    [ -n "${2:-}" ] && cmd "lua SPAWNPROBE_IDS = string.Explode(\",\", \"$2\")"
    cmd "lua SPAWNPROBE_INTENT = ${SPAWN_INTENT:-0}"
    cmd "lua SPAWNPROBE_RIDE = ${SPAWN_RIDE:-false}"
    cmd 'lua include("spawnprobe_sv.lua")'
    for _ in $(seq 1 80); do r "grep -q DONE $G/data/probe/spawns.txt 2>/dev/null" && break; sleep 3; done
    r "cat $G/data/probe/spawns.txt" ;;
  features)
    # every feature, one scene each (probe_addon/lua/features_sv.lua): client and server cost
    focus
    r "rm -f $G/data/probe/features_cl.txt $G/data/probe/features_sv.txt"
    cmd 'lua BroadcastLua([[RunString(file.Read("realprobe_cl.txt","DATA"),"realprobe")]])'
    sleep 2
    cmd 'lua include("features_sv.lua")'
    for _ in $(seq 1 200); do r "grep -q DONE $G/data/probe/features_sv.txt 2>/dev/null" && break; sleep 5; done
    r "cat $G/data/probe/features_cl.txt; echo; cat $G/data/probe/features_sv.txt" ;;
  riders)
    # N bots riding circles in front of the player (probe_addon/lua/riders_sv.lua)
    focus
    r "rm -f $G/data/probe/riders.txt"
    scp -q "$HERE/probe_addon/lua/riders_sv.lua" "$CL:$G/addons/bmxprobe/lua/riders_sv.lua"
    cmd 'lua BroadcastLua([[RunString(file.Read("realprobe_cl.txt","DATA"),"realprobe")]])'
    sleep 2
    cmd "lua RIDERS_N = ${2:-8}"
    cmd 'lua include("riders_sv.lua")'
    for _ in $(seq 1 40); do r "grep -q DONE $G/data/probe/riders.txt 2>/dev/null" && break; sleep 3; done
    r "grep -v DONE $G/data/probe/riders.txt" ;;
  camshake)
    # tools/bench/camshake_{sv,cl}.lua: the third-person camera's shake (Workshop reports 11-16)
    focus
    r "rm -f $G/data/probe/camshake.txt"
    scp -q "$HERE/camshake_sv.lua" "$CL:$G/data/camshake_sv.txt"
    # BMX_CAMSHAKE_PASSES (Lua): the passes, { {fps, smooth, firstperson [, other addon's camera]} ... }
    { [ -n "${2:-}" ] && echo "CAMSHAKE_KINDS = { \"$(echo "$2" | sed 's/,/", "/g')\" }"
      [ -n "${BMX_CAMSHAKE_PASSES:-}" ] && echo "CAMSHAKE_PASSES = ${BMX_CAMSHAKE_PASSES}"
      cat "$HERE/camshake_cl.lua"; } | r "cat > $G/data/camshake_cl.txt"
    cmd 'lua RunString(file.Read("camshake_sv.txt","DATA"),"camshake_sv")'
    sleep 2
    cmd 'lua BroadcastLua([[RunString(file.Read("camshake_cl.txt","DATA"),"camshake_cl")]])'
    for _ in $(seq 1 600); do r "grep -q DONE $G/data/probe/camshake.txt 2>/dev/null" && break; sleep 3; done
    r "cat $G/data/probe/camshake.txt" ;;
  flipshot)
    # tools/bench/flipshot_{sv,cl}.lua: every skateboard flip done with the real keys, a picture
    # from beside the board every 0.08 s after the pop; pictures to DIR ($2), results printed
    focus
    OUT="${2:-flipshot}"; mkdir -p "$OUT"
    r "rm -rf $G/data/flipshot"
    scp -q "$HERE/camshake_sv.lua" "$CL:$G/data/camshake_sv.txt"
    scp -q "$HERE/flipshot_sv.lua" "$CL:$G/data/flipshot_sv.txt"
    { [ -n "${3:-}" ] && echo "FLIPSHOT_IDS = { \"$(echo "$3" | sed 's/,/", "/g')\" }"
      [ -n "${BMX_FLIPSHOT_SEQ:-}" ] && echo "FLIPSHOT_SEQ = ${BMX_FLIPSHOT_SEQ}"
      cat "$HERE/flipshot_cl.lua"; } | r "cat > $G/data/flipshot_cl.txt"
    cmd 'lua RunString(file.Read("camshake_sv.txt","DATA"),"camshake_sv")'
    cmd 'lua RunString(file.Read("flipshot_sv.txt","DATA"),"flipshot_sv")'
    sleep 1
    cmd 'camshake_seat skateboard'
    sleep 3
    cmd 'lua BroadcastLua([[RunString(file.Read("flipshot_cl.txt","DATA"),"flipshot_cl")]])'
    for _ in $(seq 1 120); do r "test -f $G/data/flipshot/done.txt" && break; sleep 3; done
    r "cd $G/data/flipshot && tar cf - *.jpg" | tar xf - -C "$OUT"
    r "cat $G/data/flipshot/result.txt" ;;
  lowfps)
    # The camera sweep with the game held to FPS: what a weak PC draws. The rider's pose, the
    # carried targets and every smoothing must hold at a long frame as they do at a short one.
    # (held by the sweep's own client code, data/camsweep_fps.txt: fps_max set from the
    # probe's server console never reached the client, and the sweep ran at full rate)
    r "echo ${2:-30} > $G/data/camsweep_fps.txt"; cmd "fps_max ${2:-30}"; sleep 1
    "$0" camsweep "${3:-2}" "${4:-}"
    r "rm -f $G/data/camsweep_fps.txt"; cmd "fps_max 300" ;;
  p0)
    # the point-mapping micro-benchmark (tools/bench/p0bench_cl.lua)
    focus
    r "rm -f $G/data/probe/p0.txt"
    scp -q "$HERE/p0bench_cl.lua" "$CL:$G/data/p0bench_cl.txt"
    cmd 'lua BroadcastLua([[RunString(file.Read("p0bench_cl.txt","DATA"),"p0bench")]])'
    for _ in $(seq 1 40); do r "test -s $G/data/probe/p0.txt" && break; sleep 3; done
    r "cat $G/data/probe/p0.txt" ;;
  icons)
    # tools/icons/studio_{sv,cl}.lua, as tools/icons/shoot.sh runs them on a server
    focus
    OUT="${2:?icons RAWDIR [filter]}"; mkdir -p "$OUT"
    r "rm -rf $G/data/bmxstudio"
    scp -q "$ROOT/tools/icons/studio_sv.lua" "$CL:$G/data/bmxstudio_sv.txt"
    scp -q "$ROOT/tools/icons/studio_cl.lua" "$CL:$G/data/bmxstudio_cl.txt"
    cmd 'lua RunString(file.Read("bmxstudio_sv.txt","DATA"),"bmxstudio")'; sleep 2
    cmd 'lua for _,p in ipairs(player.GetHumans()) do p:SendLua([[net.Receive("bmxstudio_code",function() RunString(net.ReadString(),"bmxstudio") end)]]) end'; sleep 1
    cmd 'bmxstudio_push'; sleep 2
    cmd "bmxstudio_run ${3:-}"
    for _ in $(seq 1 400); do r "test -s $G/data/bmxstudio/_done.txt" && break; sleep 5; done
    r "cat $G/data/bmxstudio/_done.txt; echo; cd $G/data/bmxstudio && tar cf - *.png" > "$OUT/.tar" || true
    head -n 1 "$OUT/.tar"; tail -n +2 "$OUT/.tar" | tar xf - -C "$OUT"; rm -f "$OUT/.tar"
    ls "$OUT" | wc -l ;;
  look)
    # tools/bench/look_{sv,cl}.lua: pictures, a recording of the game's sound, when each scene began
    focus
    OUT="${2:?look DIR [reel] [filter]}"; mkdir -p "$OUT"
    r "rm -rf $G/data/look; pkill -x parec; true"
    scp -q "$HERE/look_sv.lua" "$CL:$G/data/look_sv.txt"
    scp -q "$HERE/look_cl.lua" "$CL:$G/data/look_cl.txt"
    cmd "lua LOOK_REEL, LOOK_FILTER, LOOK_HOLD = \"${3:-addon}\", ${4:+\"$4\" or }nil, true"
    cmd 'lua RunString(file.Read("look_sv.txt","DATA"),"look_sv")'; sleep 6
    cmd 'lua BroadcastLua([[RunString(file.Read("look_cl.txt","DATA"),"look_cl")]])'; sleep 2
    ssh -f -n -o BatchMode=yes "$CL" "parec -d rec.monitor --format=s16le --rate=44100 --channels=2 > /tmp/look.raw 2>/dev/null </dev/null"
    cmd 'lua file.Append("look/times.txt", string.format("%.2f recording\n", SysTime())) LOOK.Start()'
    for _ in $(seq 1 400); do r "grep -q DONE $G/data/look/times.txt 2>/dev/null" && break; sleep 5; done
    r "pkill -x parec; true"
    r "cd $G/data/look && tar cf - ." | tar xf - -C "$OUT"
    r "gzip -c /tmp/look.raw; rm -f /tmp/look.raw" > "$OUT/sound.raw.gz"
    cat "$OUT/errors.txt" 2>/dev/null || echo "no Lua errors"
    ls "$OUT"/*.jpg | wc -l ;;
  shots) mkdir -p "$2"; r "cd $G/data/camsweep && tar cf - *.jpg" | tar xf - -C "$2"; ls "$2" | wc -l ;;
  restore)
    r "pkill -f GarrysMod/hl2_linu[x]; sleep 2; pkill -9 -f GarrysMod/hl2_linu[x]; rm -rf $G/addons/gmod-bmx-dev $G/addons/bmxprobe $G/addons/bmxextra-* $G/data/bmxstudio* $G/data/look $G/data/look_*.txt $G/data/camsweep_cl.txt $G/data/realprobe_cl.txt $G/data/camsweep_fps.txt; if [ -d $WS.clean-aside ]; then rmdir $WS 2>/dev/null; mv $WS.clean-aside $WS; fi; [ -d $WS/.$BMX_WS.aside ] && mv $WS/.$BMX_WS.aside $WS/$BMX_WS; true"
    echo restored ;;
  *) sed -n '2,15p' "$0"; exit 2 ;;
esac
