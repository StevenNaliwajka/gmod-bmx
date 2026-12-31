#!/usr/bin/env bash
# The GMod test client in a VM on a PC that lends its graphics card, run ON that PC as its owner:
#
#   host.sh make     the VM, once: base.qcow2 (Debian 13 generic) + key.pub in the folder -> disk.qcow2
#   host.sh up       start it
#   host.sh down     shut it down
#   host.sh status   up or not, and whether the card is spare
#   host.sh claim    `up`, answering {"ok": true} (gate.sh's BMX_GPU_CLAIM)
#   host.sh release  `down` (BMX_GPU_RELEASE)
#
# EVERYTHING IS IN THE VM. The game, its Steam and all they write are in one disk file in one
# folder (BMX_HOST_DIR); delete the folder and nothing is left. No folder, clipboard, sound,
# screen or USB of the PC is shared, and the PC's own ports are not reachable from it
# (map-host-loopback=none). Its ssh is on the PC's loopback only (BMX_HOST_PORT).
#
# THE CARD STAYS THE PC'S. The VM has a virtio-gpu, whose OpenGL the PC's card runs for it
# (virgl, BMX_HOST_RENDER): the monitors and the owner's games keep the card.
#
# THE OWNER COMES FIRST. It starts only while BMX_HOST_SPARE (a command, exit 0 = the card is
# spare, 3 = it is not) says so, and a watcher asks it every 5 s: a game is opened, and the VM is
# stopped at once, whatever it was doing.
#
# WHAT IT IS GOOD FOR. A real client that draws every scene, ~290 fps on an RTX 3070: whether
# things work and look right, median frame times, the addon's own time. NOT the longest-frame
# limit: with the PC at work beside it single frames of 20-80 ms come from outside the game (the
# same ride is 11.3 ms at worst on a client with a card of its own; 2026-12-31).
set -uo pipefail
[ -f "$(dirname "$(readlink -f "$0")")/host.env" ] && . "$(dirname "$(readlink -f "$0")")/host.env"   # this PC's own settings
D=${BMX_HOST_DIR:-$HOME/gmod-bench/vm}
export XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
PORT=${BMX_HOST_PORT:-2258}
SPARE=${BMX_HOST_SPARE:-true}
RENDER=${BMX_HOST_RENDER:-$(for r in /sys/class/drm/renderD*; do [ "$(cat "$r/device/vendor")" = 0x10de ] && echo "/dev/dri/${r##*/}"; done | head -1)}
VM=gmod-bench-vm WATCH=gmod-bench-watch
say() { echo "gmod-bench: $*" >&2; }
running() { systemctl --user is-active -q $VM.service; }

make_disk() {
  [ -s "$D/base.qcow2" ] && [ -s "$D/key.pub" ] || { say "needs $D/base.qcow2 and $D/key.pub"; return 1; }
  [ ! -e "$D/disk.qcow2" ] || { say "$D/disk.qcow2 is there already"; return 1; }
  qemu-img create -q -f qcow2 -b base.qcow2 -F qcow2 "$D/disk.qcow2" 40G
  mkdir -p "$D/seed"; echo "instance-id: gmod-bench" > "$D/seed/meta-data"; echo "local-hostname: gmod-bench" >> "$D/seed/meta-data"
  { echo "#cloud-config"; echo "users:"; echo "  - name: ${BMX_HOST_USER:-bench}"; echo "    shell: /bin/bash"; echo "    sudo: ALL=(ALL) NOPASSWD:ALL"
    echo "    ssh_authorized_keys: [\"$(cat "$D/key.pub")\"]"; } > "$D/seed/user-data"
  xorriso -as mkisofs -quiet -V CIDATA -J -r -o "$D/seed.iso" "$D/seed" && rm -rf "$D/seed"
}

up() {
  local why
  running && { say "already up"; return 0; }
  why=$($SPARE 2>&1) || { say "the card is not spare: $why"; return 3; }
  [ -s "$D/disk.qcow2" ] || { say "no VM yet (host.sh make)"; return 1; }
  systemctl --user reset-failed $VM.service $WATCH.service 2>/dev/null
  systemd-run --user --quiet --collect --unit=$VM --property=KillMode=mixed --property=TimeoutStopSec=60 --property=UnsetEnvironment="DISPLAY WAYLAND_DISPLAY XAUTHORITY" \
    qemu-system-x86_64 -name gmod-bench -machine q35,accel=kvm -cpu host -smp 8,sockets=1,cores=4,threads=2 -m "${BMX_HOST_MEM:-10G}" \
      -drive "file=$D/disk.qcow2,if=virtio,cache=none,aio=native,discard=unmap" -drive "file=$D/seed.iso,if=virtio,format=raw,readonly=on" \
      -netdev "passt,id=n0,quiet=on,map-host-loopback=none,dns=1.1.1.1,tcp-ports=127.0.0.1/$PORT:22" -device virtio-net-pci,netdev=n0 \
      -vga none -device virtio-vga-gl,xres=1280,yres=960 -display "egl-headless,rendernode=$RENDER" \
      -device virtio-rng-pci -nodefaults -monitor "unix:$XDG_RUNTIME_DIR/gmod-bench.mon,server=on,wait=off" -serial "file:$D/console.log" || return 1
  systemd-run --user --quiet --collect --unit=$WATCH -E PATH="$PATH" "$(readlink -f "$0")" watch
  sleep 2; running || { say "it did not stay up: $(journalctl --user -u $VM -n 3 --no-pager -o cat | tr '\n' ' ')"; systemctl --user stop $WATCH.service; return 1; }
  say "up, drawing on $RENDER, ssh on 127.0.0.1:$PORT"
}

down() {
  systemctl --user stop $WATCH.service 2>/dev/null
  if running; then
    echo system_powerdown | timeout 5 python3 -I -c 'import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.recv(999); s.sendall(sys.stdin.buffer.read()); s.recv(999)' "$XDG_RUNTIME_DIR/gmod-bench.mon"
    for _ in $(seq 1 30); do running || break; sleep 1; done
    systemctl --user stop $VM.service 2>/dev/null
  fi
  rm -f "$XDG_RUNTIME_DIR/gmod-bench.mon"
}

watch() { # stops the VM when the card is wanted: twice in a row, so one slow answer is not a game
  local miss=0 why
  while sleep 5; do
    running || exit 0
    why=$($SPARE 2>&1); if [ $? = 3 ]; then miss=$((miss + 1)); else miss=0; fi
    [ $miss -ge 2 ] && { echo "$(date '+%F %T') $why" >> "$D/stopped.log"; systemctl --user kill -s KILL $VM.service; exit 0; }
  done
}

case "${1:-status}" in
  make) make_disk ;;
  up) up ;;
  down) down ;;
  watch) watch ;;
  claim) if out=$(up 2>&1); then echo '{"ok": true}'; else printf '{"ok": false, "error": "%s"}\n' "$(tail -n 1 <<<"$out" | tr -d '"\\')"; exit 1; fi ;;
  release) down; echo '{"ok": true}' ;;
  status) running && echo "up" || echo "down"; $SPARE ;;
  *) sed -n '2,10p' "$0"; exit 2 ;;
esac
