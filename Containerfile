# syntax=docker/dockerfile:1
ARG BASE_IMAGE=ghcr.io/blue-build/base-images/fedora-cosmic-nvidia-open:latest

FROM ${BASE_IMAGE} AS applet-builder
ARG APPLET_REPO=https://github.com/tropicbliss/cosmic-ext-applet-caffeine.git
ARG APPLET_REV=a43db670e03894ff402fa19eec3d60f7c7bf663c
RUN <<'EOF'
set -euxo pipefail
dnf -y install cargo rust git-core just gcc gcc-c++ pkgconf-pkg-config libxkbcommon-devel \
  wayland-devel dbus-devel systemd-devel fontconfig-devel freetype-devel expat-devel \
  libinput-devel mesa-libEGL-devel
export HOME=/tmp/home CARGO_HOME=/tmp/cargo
git clone "$APPLET_REPO" /tmp/src
cd /tmp/src
git checkout --detach "$APPLET_REV"
just build-release
just rootdir=/out prefix=/usr install
find /out -name "*Caffeine*.desktop" | grep -q .
EOF

FROM ${BASE_IMAGE}
LABEL containers.bootc="1" org.opencontainers.image.title="Nexa OS"

COPY --from=applet-builder /out/usr/ /usr/
COPY --chmod=0644 nexa-wallpaper.svg /usr/share/backgrounds/nexa/nexa-wallpaper.svg

RUN <<'EOF'
set -euxo pipefail
mkdir -p /var/roothome
dnf -y install --skip-unavailable \
  cosmic-greeter cosmic-comp cosmic-session cosmic-panel cosmic-applets cosmic-bg cosmic-files \
  cosmic-edit cosmic-term cosmic-store cosmic-screenshot cosmic-settings cosmic-settings-daemon \
  cosmic-player cosmic-icon-theme cosmic-wallpapers cosmic-launcher cosmic-app-library \
  cosmic-notifications cosmic-osd cosmic-randr cosmic-workspaces cosmic-idle \
  cosmic-initial-setup xdg-desktop-portal-cosmic \
  gamemode mangohud libva-utils mesa-vulkan-drivers flatpak fwupd firewalld zram-generator lz4 \
  btrfs-progs librsvg2-tools gsettings-desktop-schemas \
  google-noto-sans-vf-fonts google-noto-sans-arabic-vf-fonts google-noto-naskh-arabic-vf-fonts \
  google-noto-sans-mono-vf-fonts google-noto-color-emoji-fonts
rpm -q cosmic-greeter cosmic-comp cosmic-session cosmic-panel cosmic-bg cosmic-settings cosmic-term

dnf -y install dnf5-plugins
dnf -y copr enable bieszczaders/kernel-cachyos-addons
dnf -y install scx-scheds ananicy-cpp cachyos-ananicy-rules
dnf -y copr disable bieszczaders/kernel-cachyos-addons

mkdir -p /usr/share/backgrounds/cosmic
ln -sf ../nexa/nexa-wallpaper.svg /usr/share/backgrounds/cosmic/nexa-wallpaper.svg
rsvg-convert -w 3840 -h 2160 /usr/share/backgrounds/nexa/nexa-wallpaper.svg \
  -o /usr/share/backgrounds/nexa/nexa-wallpaper.png
EOF

COPY <<'EOF' /usr/share/glib-2.0/schemas/90-nexa-theme.gschema.override
[org.gnome.desktop.interface]
color-scheme='prefer-dark'
gtk-theme='Adwaita'
accent-color='slate'

[org.gnome.desktop.background]
picture-uri='file:///usr/share/backgrounds/nexa/nexa-wallpaper.svg'
picture-uri-dark='file:///usr/share/backgrounds/nexa/nexa-wallpaper.svg'
EOF

COPY <<'EOF' /etc/gtk-3.0/settings.ini
[Settings]
gtk-theme-name=Adwaita
gtk-application-prefer-dark-theme=1
EOF

COPY <<'EOF' /etc/gtk-4.0/settings.ini
[Settings]
gtk-theme-name=Adwaita
gtk-application-prefer-dark-theme=1
EOF

COPY <<'EOF' /usr/share/cosmic/com.system76.CosmicTheme.Mode/v1/is_dark
true
EOF

COPY --chmod=0755 <<'EOF' /usr/libexec/nexa-desktop-init
#!/usr/bin/python3
import pathlib, re, subprocess

home = pathlib.Path.home()
cfg = home / ".config/cosmic"
applet = '"com.tropicbliss.CosmicExtAppletCaffeine"'

rel = "com.system76.CosmicPanel.Panel/v1/plugins_wings"
user, system = cfg / rel, pathlib.Path("/usr/share/cosmic") / rel
src = user if user.exists() else system
text = src.read_text() if src.exists() else "Some(([], []))"
if applet not in text:
    new = re.sub(r"(\]\s*,\s*\[)", lambda m: m.group(1) + applet + ", ", text, count=1)
    if new != text:
        user.parent.mkdir(parents=True, exist_ok=True)
        user.write_text(new)

bg = cfg / "com.system76.CosmicBackground/v1"
bg.mkdir(parents=True, exist_ok=True)
(bg / "same-on-all").write_text("true")
(bg / "all").write_text('''(
    output: "all",
    source: Path("/usr/share/backgrounds/nexa/nexa-wallpaper.png"),
    filter_by_theme: false,
    rotation_frequency: 300,
    filter_method: Lanczos,
    scaling_mode: Zoom,
    sampling_method: Alphanumeric,
)
''')

for key in ("picture-uri", "picture-uri-dark"):
    subprocess.run(["gsettings", "set", "org.gnome.desktop.background", key,
                    "file:///usr/share/backgrounds/nexa/nexa-wallpaper.svg"], check=False)

stamp = home / ".local/state/nexa-desktop-init.done"
stamp.parent.mkdir(parents=True, exist_ok=True)
stamp.touch()
EOF

COPY <<'EOF' /usr/lib/systemd/user/nexa-desktop-init.service
[Unit]
Description=Nexa OS first-login desktop setup
ConditionUser=!@system
ConditionPathExists=!%h/.local/state/nexa-desktop-init.done

[Service]
Type=oneshot
ExecStart=/usr/libexec/nexa-desktop-init

[Install]
WantedBy=default.target
EOF

COPY <<'EOF' /usr/lib/sysctl.d/90-nexa-performance.conf
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
vm.swappiness = 180
vm.page-cluster = 0
EOF

COPY <<'EOF' /usr/lib/modules-load.d/nexa-bbr.conf
tcp_bbr
EOF

COPY <<'EOF' /usr/lib/dracut.conf.d/90-nexa-lz4.conf
compress="lz4"
EOF

COPY <<'EOF' /usr/lib/systemd/zram-generator.conf
[zram0]
zram-size = min(ram, 8192)
compression-algorithm = lz4
EOF

COPY <<'EOF' /usr/lib/systemd/system/nexa-var-compress.service
[Unit]
Description=Nexa OS /var zstd:1 remount
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/usr/bin/sh -c 'if [ "$(findmnt -no FSTYPE -T /var)" = btrfs ]; then mount -o remount,compress=zstd:1 /var; fi'

[Install]
WantedBy=multi-user.target
EOF

COPY <<'EOF' /usr/lib/systemd/system/btrfs-scrub@.service
[Unit]
Description=Btrfs scrub on %f
ConditionPathExists=%f

[Service]
Nice=19
IOSchedulingClass=idle
ExecStart=/usr/bin/btrfs scrub start -B %f
EOF

COPY <<'EOF' /usr/lib/systemd/system/btrfs-scrub@.timer
[Unit]
Description=Monthly Btrfs scrub on %f

[Timer]
OnCalendar=monthly
RandomizedDelaySec=1d
Persistent=true

[Install]
WantedBy=timers.target
EOF

COPY --chmod=0755 <<'EOF' /usr/libexec/nexa-flatpak-accel
#!/usr/bin/sh
set -eu
flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak override --system \
  --device=dri --socket=wayland --socket=fallback-x11 \
  --filesystem=xdg-config/fontconfig:ro --filesystem=xdg-data/icons:ro --filesystem=xdg-data/fonts:ro \
  --talk-name=com.feralinteractive.GameMode
touch /var/lib/nexa/flatpak-accel.done
EOF

COPY <<'EOF' /usr/lib/systemd/system/nexa-flatpak-accel.service
[Unit]
Description=Nexa OS Flatpak accelerators
Wants=network-online.target
After=network-online.target
ConditionPathExists=!/var/lib/nexa/flatpak-accel.done

[Service]
Type=exec
StateDirectory=nexa
RuntimeMaxSec=300
ExecStart=/usr/libexec/nexa-flatpak-accel

[Install]
WantedBy=multi-user.target
EOF

COPY <<'EOF' /usr/lib/systemd/system/bootc-fetch-apply-updates.service.d/90-nexa-stage-only.conf
[Service]
ExecStart=
ExecStart=/usr/bin/bootc upgrade --quiet
EOF

COPY --chmod=0755 <<'EOF' /usr/bin/nexa-update
#!/usr/bin/sh
run0 bootc upgrade && flatpak update -y && fwupdmgr update -y
printf '\nDone. Press Enter to close.\n'
read -r _
EOF

COPY <<'EOF' /usr/share/applications/nexa-update.desktop
[Desktop Entry]
Type=Application
Name=System Update
Name[ar]=تحديث النظام
Comment=Update Nexa OS
Comment[ar]=تحديث Nexa OS
Exec=/usr/bin/nexa-update
Icon=system-software-update
Terminal=true
Categories=System;
EOF

RUN <<'EOF'
set -euxo pipefail
glib-compile-schemas /usr/share/glib-2.0/schemas

# run0 instead of sudo
for p in sudo sudo-rs; do if rpm -q "$p"; then rpm -e --nodeps "$p"; fi; done
printf '#!/usr/bin/sh\nexec /usr/bin/run0 "$@"\n' > /usr/bin/sudo
chmod 0755 /usr/bin/sudo

find /usr -xdev -type f -perm /6000 \
  ! -name pkexec ! -name fusermount3 ! -name nvidia-modprobe ! -name unix_chkpwd \
  ! -path '*/polkit-1/*' -exec chmod u-s,g-s {} +

grep -q '^SELINUX=enforcing' /etc/selinux/config

systemctl disable gdm.service sddm.service || true
systemctl enable --force cosmic-greeter.service
systemctl mask gdm.service sddm.service
systemctl enable firewalld.service ananicy-cpp.service nexa-var-compress.service \
  btrfs-scrub@var.timer nexa-flatpak-accel.service bootc-fetch-apply-updates.timer
systemctl --global enable nexa-desktop-init.service
systemctl disable rpm-ostreed-automatic.timer || true

# after all dnf calls: copr and repo resolution need the Fedora ID
sed -i -e 's/^NAME=.*/NAME="Nexa OS"/' -e 's/^PRETTY_NAME=.*/PRETTY_NAME="Nexa OS (Atomic COSMIC Edition)"/' /usr/lib/os-release
cat >> /usr/lib/os-release <<'OS'
NAME="Nexa OS"
PRETTY_NAME="Nexa OS (Atomic COSMIC Edition)"
ID=nexaos
ID_LIKE="fedora"
HOME_URL="https://github.io"
OS

KVER="$(basename "$(dirname "$(ls /usr/lib/modules/*/vmlinuz | sort -V | tail -n1)")")"
DRACUT_NO_XATTR=1 dracut --no-hostonly --reproducible --add ostree --kver "$KVER" \
  -f "/usr/lib/modules/$KVER/initramfs.img"
chmod 0600 "/usr/lib/modules/$KVER/initramfs.img"

dnf clean all
rm -rf /var/cache/* /var/log/* /var/lib/dnf /var/roothome/.[!.]* /tmp/*
bootc container lint
EOF
