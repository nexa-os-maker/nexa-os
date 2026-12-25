ARG CAFFEINE_REPO=https://github.com/tropicbliss/cosmic-ext-applet-caffeine.git
ARG CAFFEINE_REF=a43db670e03894ff402fa19eec3d60f7c7bf663c

# Builder reuses the base image so glibc/libwayland ABI matches the target
FROM ghcr.io/ublue-os/cosmic-nvidia-open:latest AS applet
ARG CAFFEINE_REPO
ARG CAFFEINE_REF
RUN set -euo pipefail; \
    export HOME=/tmp/home CARGO_HOME=/tmp/cargo && mkdir -p "$HOME" /tmp/src /out && \
    dnf5 -y install cargo rust just gcc git pkgconf-pkg-config libxkbcommon-devel wayland-devel && \
    cd /tmp/src && git init -q && git remote add origin "$CAFFEINE_REPO" && \
    git fetch -q --depth 1 origin "$CAFFEINE_REF" && git checkout -q FETCH_HEAD && \
    just build-release && just rootdir=/out install

FROM ghcr.io/ublue-os/cosmic-nvidia-open:latest
COPY --from=applet /out/usr/ /usr/

RUN set -euo pipefail; \
    dnf5 -y copr enable bieszczaders/kernel-cachyos-addons && \
    dnf5 -y install scx-scheds ananicy-cpp cachyos-ananicy-rules \
        firewalld zram-generator lz4 btrfs-progs flatpak \
        cosmic-store cosmic-screenshot \
        google-noto-sans-fonts google-noto-serif-fonts \
        google-noto-sans-arabic-fonts google-noto-naskh-arabic-fonts && \
    dnf5 -y copr disable bieszczaders/kernel-cachyos-addons && \
    \
    mkdir -p /etc/sysctl.d /etc/modules-load.d /etc/dracut.conf.d /etc/systemd/system \
        /usr/lib/systemd/system/bootc-fetch-apply-updates.service.d /usr/share/applications && \
    printf '%s\n' 'net.core.default_qdisc = fq' 'net.ipv4.tcp_congestion_control = bbr' \
        > /etc/sysctl.d/90-nexa-net.conf && \
    echo tcp_bbr > /etc/modules-load.d/nexa-bbr.conf && \
    echo 'compress="lz4"' > /etc/dracut.conf.d/90-nexa.conf && \
    printf '%s\n' '[zram0]' 'zram-size = min(ram / 2, 8192)' 'compression-algorithm = lz4' \
        > /etc/systemd/zram-generator.conf && \
    \
    printf '%s\n' '[Unit]' 'Description=sched_ext scx_lavd' \
        'ConditionPathIsDirectory=/sys/kernel/sched_ext' \
        '[Service]' 'ExecStart=/usr/bin/scx_lavd' 'Restart=on-failure' \
        '[Install]' 'WantedBy=multi-user.target' \
        > /usr/lib/systemd/system/nexa-scx-lavd.service && \
    printf '%s\n' '[Unit]' 'Description=Btrfs zstd:1 on /var' 'After=local-fs.target' \
        '[Service]' 'Type=oneshot' \
        "ExecCondition=/usr/bin/sh -c 'test \"\$(findmnt -no FSTYPE -T /var)\" = btrfs'" \
        'ExecStart=/usr/bin/mount -o remount,compress=zstd:1 /var' \
        '[Install]' 'WantedBy=multi-user.target' \
        > /usr/lib/systemd/system/nexa-btrfs-compress.service && \
    printf '%s\n' '[Unit]' 'Description=Btrfs scrub on %f' \
        '[Service]' 'Type=simple' 'ExecStart=/usr/sbin/btrfs scrub start -B %f' \
        'Nice=19' 'IOSchedulingClass=idle' \
        > '/etc/systemd/system/btrfs-scrub@.service' && \
    printf '%s\n' '[Unit]' 'Description=Monthly Btrfs scrub on %f' \
        '[Timer]' 'OnCalendar=monthly' 'RandomizedDelaySec=1w' 'Persistent=true' \
        '[Install]' 'WantedBy=timers.target' \
        > '/etc/systemd/system/btrfs-scrub@.timer' && \
    \
    printf '%s\n' '[Service]' 'ExecStart=' 'ExecStart=/usr/bin/bootc upgrade --quiet' \
        > /usr/lib/systemd/system/bootc-fetch-apply-updates.service.d/10-stage-only.conf && \
    printf '%s\n' '#!/usr/bin/bash' 'set -euo pipefail' \
        'run0 bootc upgrade && flatpak update -y' \
        "read -rp 'Done. Press Enter to close. '" \
        > /usr/bin/nexa-update && chmod 0755 /usr/bin/nexa-update && \
    printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=System Update' \
        'Name[ar]=تحديث النظام' 'Exec=/usr/bin/nexa-update' 'Terminal=true' \
        'Icon=system-software-update' 'Categories=System;' \
        > /usr/share/applications/nexa-update.desktop && \
    \
    systemctl enable firewalld.service ananicy-cpp.service nexa-scx-lavd.service \
        nexa-btrfs-compress.service 'btrfs-scrub@var.timer' bootc-fetch-apply-updates.timer && \
    for u in uupd.timer rpm-ostreed-automatic.timer; do \
        if [ -e "/usr/lib/systemd/system/$u" ]; then systemctl mask "$u"; fi; \
    done && \
    \
    KVER="$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}')" && \
    DRACUT_NO_XATTR=1 dracut --no-hostonly --reproducible --add ostree \
        --kver "$KVER" -f "/usr/lib/modules/$KVER/initramfs.img" && \
    chmod 0600 "/usr/lib/modules/$KVER/initramfs.img" && \
    \
    if rpm -q sudo; then rpm -e --nodeps sudo; fi && \
    printf '%s\n' '#!/usr/bin/bash' 'exec /usr/bin/run0 "$@"' > /usr/bin/sudo && \
    chmod 0755 /usr/bin/sudo && \
    find /usr /etc -xdev -type f -perm /6000 \
        ! -name pkexec ! -name fusermount3 ! -name nvidia-modprobe \
        ! -name unix_chkpwd ! -path '*/polkit-1/*' \
        -exec chmod u-s,g-s {} + && \
    \
    grep -qx 'SELINUX=enforcing' /etc/selinux/config && \
    rpm -q dracut grub2-common && \
    dnf5 clean all && \
    rm -rf /var/cache/* /var/log/* /var/lib/dnf /tmp/* && \
    bootc container lint
