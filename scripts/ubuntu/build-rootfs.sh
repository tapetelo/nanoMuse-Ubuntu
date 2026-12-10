#!/bin/bash
# build-rootfs.sh: bangun rootfs Ubuntu 24.04 arm64 untuk sandbox nanoMuse.
#
# Cara kerja (metode yang sama dengan build lokal yang terbukti di perangkat):
# unduh Ubuntu Base resmi, verifikasi SHA256, pasang paket dengan apt di dalam
# rootfs lewat proot + qemu-aarch64-static (host x86_64), rampingkan, tambahkan
# shim kompatibilitas, lalu kemas sebagai tar ustar siap menjadi asset APK.
#
# Keluaran: <OUT_DIR>/rootfs.tar (ustar, hardlink didereference agar parser tar
# sederhana di aplikasi bisa mengekstraknya).
#
# Variabel lingkungan opsional:
#   OUT_DIR          direktori keluaran (default: build/ubuntu-rootfs)
#   UBUNTU_VERSION   versi Ubuntu Base (default: 24.04.5)
#   UBUNTU_PACKAGES  daftar paket apt (default: daftar bawaan di bawah)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DEFAULT_MOUNT="$REPO_ROOT/android/src/android/app/src/main/assets/default_mount"

OUT_DIR="${OUT_DIR:-$REPO_ROOT/build/ubuntu-rootfs}"
UBUNTU_VERSION="${UBUNTU_VERSION:-24.04.5}"
UBUNTU_PACKAGES="${UBUNTU_PACKAGES:-bash coreutils curl git jq openssh-client python3 python3-pip python3-venv python3-httpx nodejs npm ca-certificates tzdata procps file unzip zip xz-utils busybox-static less iproute2 iputils-ping}"
BASE_URL="https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release"
BASE_TARBALL="ubuntu-base-${UBUNTU_VERSION}-base-arm64.tar.gz"
# SHA256 resmi ubuntu-base-24.04.5-base-arm64.tar.gz (dari SHA256SUMS noble).
BASE_SHA256_24045="a91d5a93010193712d346d761372b7c9db6dfcf093893161c64ca107f05914f2"

SUDO=""
if [ "$(id -u)" -ne 0 ]; then SUDO="sudo"; fi

for cmd in curl tar proot qemu-aarch64-static sha256sum; do
  command -v "$cmd" >/dev/null || { echo "Perintah tidak ditemukan: $cmd (pasang proot dan qemu-user-static)"; exit 1; }
done

WORK="$(mktemp -d)"
trap '$SUDO rm -rf "$WORK"' EXIT
ROOTFS="$WORK/rootfs"
mkdir -p "$ROOTFS" "$OUT_DIR"

echo "== 1. Unduh Ubuntu Base ${UBUNTU_VERSION} arm64 =="
curl -fL -o "$WORK/$BASE_TARBALL" "$BASE_URL/$BASE_TARBALL"
curl -fL -o "$WORK/SHA256SUMS" "$BASE_URL/SHA256SUMS"
(cd "$WORK" && sha256sum -c SHA256SUMS --ignore-missing)
if [ "$UBUNTU_VERSION" = "24.04.5" ]; then
  echo "$BASE_SHA256_24045  $WORK/$BASE_TARBALL" | sha256sum -c -
fi

echo "== 2. Ekstrak rootfs =="
$SUDO tar -xzf "$WORK/$BASE_TARBALL" -C "$ROOTFS"

echo "== 3. Siapkan rootfs untuk apt di bawah proot+qemu =="
$SUDO cp /usr/bin/qemu-aarch64-static "$ROOTFS/usr/bin/"
$SUDO cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' | $SUDO tee "$ROOTFS/usr/sbin/policy-rc.d" >/dev/null
$SUDO chmod 755 "$ROOTFS/usr/sbin/policy-rc.d"
# Ramping sejak awal: tanpa man/info/doc (selain copyright) dan locale non-en.
$SUDO tee "$ROOTFS/etc/dpkg/dpkg.cfg.d/01_nodoc" >/dev/null <<'EOF'
path-exclude=/usr/share/man/*
path-exclude=/usr/share/info/*
path-exclude=/usr/share/doc/*/README*
path-exclude=/usr/share/doc/*/changelog*
path-exclude=/usr/share/locale/*/LC_MESSAGES/*
path-include=/usr/share/locale/en*/LC_MESSAGES/*
EOF
$SUDO tee "$ROOTFS/etc/apt/apt.conf.d/99sandbox" >/dev/null <<'EOF'
Acquire::Languages "none";
APT::Sandbox::User "root";
EOF
$SUDO mkdir -p "$ROOTFS/etc/apt/sources.list.d"
$SUDO tee "$ROOTFS/etc/apt/sources.list.d/ubuntu.sources" >/dev/null <<'EOF'
Types: deb
URIs: http://ports.ubuntu.com/ubuntu-ports/
Suites: noble noble-updates noble-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
$SUDO rm -f "$ROOTFS/etc/apt/sources.list"

run_in_rootfs() {
  $SUDO proot -0 -q /usr/bin/qemu-aarch64-static -r "$ROOTFS" \
    -b /dev -b /proc -b /sys -w /root \
    /usr/bin/env DEBIAN_FRONTEND=noninteractive LANG=C.UTF-8 /bin/bash -c "$1"
}

echo "== 4. Pasang paket =="
run_in_rootfs "apt-get update"
# shellcheck disable=SC2086
run_in_rootfs "apt-get install -y --no-install-recommends $UBUNTU_PACKAGES"

echo "== 5. Rampingkan =="
run_in_rootfs "apt-get clean"
$SUDO rm -rf "$ROOTFS/var/lib/apt/lists"/* "$ROOTFS/var/cache/apt"/* \
  "$ROOTFS/root/.cache" "$ROOTFS/root/.npm" "$ROOTFS/root/.pip"
$SUDO find "$ROOTFS" -type d -name __pycache__ -exec rm -rf {} + 2>/dev/null || true
$SUDO find "$ROOTFS" -name '*.pyc' -delete 2>/dev/null || true
$SUDO rm -rf "$ROOTFS/usr/share/man"/* "$ROOTFS/usr/share/info"/* 2>/dev/null || true
$SUDO find "$ROOTFS/usr/share/doc" -type f ! -name copyright -delete 2>/dev/null || true
$SUDO find "$ROOTFS/usr/share/locale" -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true
$SUDO rm -f "$ROOTFS/var/log"/* 2>/dev/null || true

echo "== 6. Struktur sandbox + tambahan kompatibilitas =="
$SUDO chmod 700 "$ROOTFS/root"
$SUDO chmod 1777 "$ROOTFS/tmp"
$SUDO mkdir -p "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' | $SUDO tee "$ROOTFS/etc/resolv.conf" >/dev/null
printf '127.0.0.1 localhost\n::1 localhost ip6-localhost\n' | $SUDO tee "$ROOTFS/etc/hosts" >/dev/null
echo "Asia/Jakarta" | $SUDO tee "$ROOTFS/etc/timezone" >/dev/null
$SUDO ln -sf /usr/share/zoneinfo/Asia/Jakarta "$ROOTFS/etc/localtime"
$SUDO truncate -s 0 "$ROOTFS/etc/machine-id" 2>/dev/null || true
echo "minis" | $SUDO tee "$ROOTFS/etc/hostname" >/dev/null
# Shim apk -> apt dan pip.conf diambil dari overlay repo agar satu sumber kebenaran.
$SUDO cp "$DEFAULT_MOUNT/usr/local/bin/apk" "$ROOTFS/usr/local/bin/apk"
$SUDO chmod 755 "$ROOTFS/usr/local/bin/apk"
$SUDO cp "$DEFAULT_MOUNT/etc/pip.conf" "$ROOTFS/etc/pip.conf"
# /bin/ash -> busybox untuk skrip lama (busybox-static menyediakan /bin/busybox).
if [ -e "$ROOTFS/bin/busybox" ] && [ ! -e "$ROOTFS/bin/ash" ]; then
  $SUDO ln -s busybox "$ROOTFS/bin/ash"
fi
# Setelan bash interaktif non-login (profile.d hanya untuk login shell).
if ! grep -q 'MinisApp shell configuration (Ubuntu fork)' "$ROOTFS/etc/bash.bashrc" 2>/dev/null; then
  $SUDO tee -a "$ROOTFS/etc/bash.bashrc" >/dev/null <<'EOF'

# MinisApp shell configuration (Ubuntu fork)
export PS1='\u@minis:\w\$ '
export HISTFILE="$HOME/.bash_history"
export HISTSIZE=1000
export PAGER=less
export BROWSER=/usr/local/bin/minis-open
export UV_LINK_MODE=symlink
EOF
fi
$SUDO rm -f "$ROOTFS/usr/bin/qemu-aarch64-static"

echo "== 7. Verifikasi rootfs =="
grep -q '^ID=ubuntu' "$ROOTFS/etc/os-release" || { echo "BUKAN Ubuntu"; exit 1; }
grep -E '^(ID|VERSION_ID|PRETTY_NAME)=' "$ROOTFS/etc/os-release"
for f in usr/bin/apt-get bin/bash bin/sh usr/local/bin/apk etc/pip.conf; do
  [ -e "$ROOTFS/$f" ] || { echo "Hilang: $f"; exit 1; }
done
run_in_rootfs "python3 --version; node --version; git --version; jq --version" || true

echo "== 8. Kemas tar ustar =="
# Parser tar di aplikasi hanya mendukung ustar (name 100 + prefix 155) dan
# mengekstrak hardlink sebagai salinan; karena itu format ustar +
# hard-dereference, dan periksa path terpanjang (batas ustar 255 karakter).
LONGEST="$(cd "$ROOTFS" && $SUDO find . -printf '%p\n' | awk '{ if (length > m) m = length } END { print m + 0 }')"
echo "Path terpanjang: $LONGEST karakter"
[ "$LONGEST" -le 255 ] || { echo "Path melebihi batas ustar"; exit 1; }
$SUDO tar --format=ustar --hard-dereference --numeric-owner --owner=0 --group=0 \
  -cf "$OUT_DIR/rootfs.tar" -C "$ROOTFS" .
$SUDO chown "$(id -u):$(id -g)" "$OUT_DIR/rootfs.tar" 2>/dev/null || true
ls -lh "$OUT_DIR/rootfs.tar"
sha256sum "$OUT_DIR/rootfs.tar" | tee "$OUT_DIR/rootfs.tar.sha256"
echo "SELESAI: $OUT_DIR/rootfs.tar"
