#!/bin/bash
# Builds claude-link.iso. Run as root on Ubuntu 24.04.
# Needs: debootstrap xorriso squashfs-tools grub-pc-bin grub-efi-amd64-bin mtools dosfstools
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-$HERE/out}
WORK=${WORK:-/srv/build}
CC_VERSION=${CC_VERSION:-2.1.353}   # only used with BUNDLE_CLAUDE=1
MIRROR=${MIRROR:-http://archive.ubuntu.com/ubuntu}
R=$WORK/chroot
mkdir -p "$WORK" "$OUT"

[ -d "$R/etc" ] || debootstrap --variant=minbase --components=main,universe noble "$R" "$MIRROR"

cat > "$R/etc/apt/sources.list" <<SRC
deb $MIRROR noble main restricted universe multiverse
deb $MIRROR noble-updates main restricted universe multiverse
deb $MIRROR noble-security main restricted universe multiverse
SRC

for d in proc sys dev dev/pts run; do mountpoint -q "$R/$d" || mount --bind "/$d" "$R/$d"; done
trap 'for d in run dev/pts dev sys proc; do umount -lf "$R/$d" 2>/dev/null || true; done' EXIT
rm -f "$R/etc/resolv.conf"; cp /etc/resolv.conf "$R/etc/resolv.conf"

chroot "$R" /bin/bash -euxo pipefail <<'CH'
export DEBIAN_FRONTEND=noninteractive
echo claude-link > /etc/hostname
apt-get update
apt-get install -y --no-install-recommends \
  linux-image-generic linux-firmware intel-microcode amd64-microcode \
  casper systemd-sysv systemd-resolved udev kmod dbus \
  network-manager wpasupplicant iw wireless-regdb rfkill modemmanager \
  ca-certificates curl wget openssh-client git sudo less nano vim-tiny \
  tmux qrencode jq htop pciutils usbutils lshw dmidecode \
  parted gdisk dosfstools e2fsprogs ntfs-3g exfatprogs cryptsetup lvm2 \
  python3 ripgrep unzip zip file bsdextrautils console-setup kbd locales \
  bash-completion iputils-ping dnsutils net-tools util-linux-extra
apt-get clean
locale-gen en_US.UTF-8 >/dev/null
echo 'LANG=C.UTF-8' > /etc/default/locale
id claude 2>/dev/null || useradd -m -s /bin/bash -G sudo,adm,dialout,plugdev,netdev claude
passwd -d claude
systemctl enable NetworkManager claude-link-boot.service 2>/dev/null || true
systemctl mask systemd-networkd-wait-online.service apt-daily.timer apt-daily-upgrade.timer 2>/dev/null || true
CH

# Overlay files + home
cp -a "$HERE/overlay/." "$R/"
chmod 440 "$R/etc/sudoers.d/claude"
chroot "$R" systemctl enable NetworkManager claude-link-boot.service
chroot "$R" systemctl mask casper-md5check.service
mkdir -p "$R/var/crash"
cp -a "$HERE/home/." "$R/home/claude/"
chroot "$R" chown -R claude:claude /home/claude
# casper creates its own live user; tell it to use ours
cat > "$R/etc/casper.conf" <<CC
export USERNAME="claude"
export USERFULLNAME="Claude Link"
export HOST="claude-link"
export BUILD_SYSTEM="Ubuntu"
export FLAVOUR="Ubuntu"
CC

# Claude Code native binary from npm. Off by default: the launcher downloads it
# at boot, so published ISOs don't redistribute it. BUNDLE_CLAUDE=1 bakes it in.
rm -f "$R/usr/local/bin/claude"
if [ "${BUNDLE_CLAUDE:-0}" = 1 ]; then
TMP=$(mktemp -d)
curl -fsSL "https://registry.npmjs.org/@anthropic-ai/claude-code-linux-x64/-/claude-code-linux-x64-$CC_VERSION.tgz" | tar -xz -C "$TMP"
install -m 0755 "$TMP/package/claude" "$R/usr/local/bin/claude"
rm -rf "$TMP"
chroot "$R" /usr/local/bin/claude --version
fi

chroot "$R" update-initramfs -u -k all
for d in run dev/pts dev sys proc; do umount -lf "$R/$d" 2>/dev/null || true; done
rm -f "$R/etc/resolv.conf"; ln -sf ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf" 2>/dev/null || true
rm -rf "$R/tmp/"* "$R/var/lib/apt/lists/"*

ISO=$WORK/iso; rm -rf "$ISO"; mkdir -p "$ISO/casper"
cp -a "$HERE/iso/." "$ISO/"
cp "$(ls -1 "$R"/boot/vmlinuz-* | sort -V | tail -1)" "$ISO/casper/vmlinuz"
cp "$(ls -1 "$R"/boot/initrd.img-* | sort -V | tail -1)" "$ISO/casper/initrd"
mksquashfs "$R" "$ISO/casper/filesystem.squashfs" -noappend -comp zstd -e boot
du -sx --block-size=1 "$R" | cut -f1 > "$ISO/casper/filesystem.size"
mkdir -p "$ISO/.disk"; echo "Claude Link $(date +%F)" > "$ISO/.disk/info"
grub-mkrescue -o "$OUT/claude-link.iso" "$ISO" -- -volid CLAUDE_LINK
(cd "$OUT" && sha256sum claude-link.iso > claude-link.iso.sha256)
ls -lh "$OUT"
