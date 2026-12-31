#!/usr/bin/env bash
# Run once in the VM (host.sh), as its user, from the PC that drives the tests:
#   ssh <vm> bash -s < guest-setup.sh
# The game's and Steam's libraries, an X screen on the VM's card (:1, the game), one for Steam's
# own windows (:2), a silent sound card (the engine loads no sound without one), and a firewall
# that keeps the VM off the home network: it talks to the internet and answers ssh, no more.
set -euo pipefail
sudo dpkg --add-architecture i386; sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  xserver-xorg-core xserver-xorg-input-libinput x11-xserver-utils xinit xvfb xauth xdotool x11-utils mesa-utils imagemagick procps psmisc file rsync nftables \
  pulseaudio pulseaudio-utils curl zenity xterm dbus-x11 fonts-dejavu-core fonts-liberation pciutils lsb-release xz-utils locales python3 \
  libgl1 libglx-mesa0 libegl1 libgl1-mesa-dri libgbm1 libnss3 libxss1 libgtk-3-0t64 libasound2t64 libxshmfence1 \
  libc6:i386 libstdc++6:i386 libgcc-s1:i386 libgl1:i386 libglx-mesa0:i386 libgl1-mesa-dri:i386 libegl1:i386 libgbm1:i386 libx11-6:i386 libx11-xcb1:i386 \
  libxext6:i386 libxrandr2:i386 libxcursor1:i386 libxi6:i386 libxinerama1:i386 libxss1:i386 libxtst6:i386 libgtk2.0-0t64:i386 libnss3:i386 libnspr4:i386 \
  libpulse0:i386 libasound2t64:i386 libasound2-plugins:i386 libdbus-1-3:i386 libudev1:i386 libsm6:i386 libice6:i386 >/dev/null
sudo sed -i 's/^# *en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen; sudo locale-gen >/dev/null
sudo tee /etc/nftables.conf >/dev/null <<'N'
flush ruleset
table inet keep_in {
  chain out {
    type filter hook output priority 0; policy accept;
    oifname "lo" accept
    ct state established,related accept
    udp dport { 67, 68 } accept
    ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 } reject
    ip6 daddr { fc00::/7 } reject
  }
}
N
sudo systemctl enable -q --now nftables; sudo systemctl restart nftables
sudo tee /etc/X11/xorg.conf >/dev/null <<'X'
Section "Device"
  Identifier "card"
  Driver "modesetting"
  Option "AccelMethod" "glamor"
EndSection
Section "ServerFlags"
  Option "BlankTime" "0"
  Option "StandbyTime" "0"
  Option "OffTime" "0"
  Option "AutoAddDevices" "false"
EndSection
X
u=$(id -un)
unit() { sudo tee "/etc/systemd/system/$1.service" >/dev/null; sudo systemctl enable -q "$1"; }
unit bench-x <<U
[Unit]
Description=The game's screen, on the card
After=systemd-user-sessions.service
[Service]
ExecStart=/usr/bin/Xorg :1 vt7 -ac -noreset -nolisten tcp -novtswitch
Restart=on-failure
[Install]
WantedBy=multi-user.target
U
unit bench-steam <<U
[Unit]
Description=Steam, on a screen of its own
After=network-online.target bench-x.service
Wants=network-online.target
ConditionPathExists=$HOME/.steam/debian-installation/steam.sh
[Service]
User=$u
Environment=DISPLAY=:2 LANG=en_US.UTF-8
ExecStartPre=/bin/sh -c 'Xvfb :2 -screen 0 1280x800x24 -ac -nolisten tcp & sleep 1'
ExecStart=$HOME/.steam/debian-installation/steam.sh -silent -no-cef-sandbox -cef-disable-gpu
KillMode=control-group
Restart=no
[Install]
WantedBy=multi-user.target
U
unit bench-sound <<U
[Unit]
Description=A sound card nobody hears
[Service]
User=$u
RuntimeDirectory=bench-sound
Environment=XDG_RUNTIME_DIR=/run/bench-sound
ExecStart=/usr/bin/pulseaudio --daemonize=no --exit-idle-time=-1 -n -L "module-null-sink sink_name=rec" -L "module-native-protocol-unix auth-anonymous=1 socket=/tmp/bench-sound"
Restart=on-failure
[Install]
WantedBy=multi-user.target
U
echo 'default-server = unix:/tmp/bench-sound' | sudo tee /etc/pulse/client.conf.d/bench.conf >/dev/null 2>&1 || { sudo mkdir -p /etc/pulse/client.conf.d; echo 'default-server = unix:/tmp/bench-sound' | sudo tee /etc/pulse/client.conf.d/bench.conf >/dev/null; }
# The game's "SetLocale failed" box waits for its OK (the locale is there: the engine's check is
# wrong), and the game waits with it. The box is a second process of the game and a small window
# with no name, in the middle of the screen.
sudo tee /usr/local/bin/bench-ok >/dev/null <<'K'
#!/bin/bash
export DISPLAY=:1
while sleep 2; do
  [ "$(pgrep -xc hl2_linux)" -ge 2 ] || continue
  xwininfo -root -children | sed -nE 's/^ +0x[0-9a-f]+ .* ([0-9]+)x([0-9]+)\+[-0-9]+\+[-0-9]+ +\+([0-9]+)\+([0-9]+)$/\1 \2 \3 \4/p' | while read -r w h x y; do
    [ "$w" -ge 200 ] && [ "$w" -le 600 ] && [ "$h" -ge 80 ] && [ "$h" -le 300 ] && xdotool mousemove $((x + w / 2)) $((y + h - 25)) click 1
  done
done
K
sudo chmod +x /usr/local/bin/bench-ok
unit bench-ok <<U
[Unit]
Description=Clicks the OK of the game's language box
After=bench-x.service
[Service]
User=$u
ExecStart=/usr/local/bin/bench-ok
Restart=always
[Install]
WantedBy=multi-user.target
U
sudo systemctl daemon-reload; sudo systemctl restart bench-x bench-sound bench-ok
sleep 3
echo "x: $(systemctl is-active bench-x)  sound: $(systemctl is-active bench-sound)"
DISPLAY=:1 glxinfo -B 2>&1 | grep -E "direct|renderer|version string" | head -4
DISPLAY=:1 xdpyinfo | grep dimensions
