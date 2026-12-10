#!/usr/bin/env bash
#
# Prepare Android sandbox assets:
#   1. Download Ubuntu Base 24.04 arm64, verify SHA256, install sandbox
#      packages with apt-get (proot + qemu-aarch64 on x86_64 hosts),
#      and pack assets/ubuntu-rootfs.tar.gz
#   2. Download PRoot aarch64 static binary from Termux packages
#      (fallback only; scripts/android/build-natives.sh builds PRoot
#      from the android/deps/proot submodule and runs this script
#      when the rootfs asset is missing)
#   3. Place both into src/android/app/src/main/assets/
#
# Usage: ./scripts/prepare_android_sandbox.sh [--force]
# Env:   FORCE_ROOTFS=1        rebuild the rootfs even if the asset exists
#        UBUNTU_PACKAGES="..." override the package list
#        SKIP_PACKAGE_INSTALL=1  pack plain Ubuntu Base (no apt install;
#                                python3/node then install at runtime)
#
# Host needs (x86_64): proot, qemu-aarch64-static (qemu-user-static),
# curl, tar, sha256sum. On an aarch64 host qemu is not needed.
# Android 13 / API 33 target: the guest is glibc arm64; PRoot and its
# loaders are unchanged (W^X still requires libproot-loader.so in
# nativeLibraryDir, which build-natives.sh / build_proot.sh provide).
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS_DIR="$PROJECT_ROOT/src/android/app/src/main/assets"

UBUNTU_VERSION="24.04.5"
UBUNTU_CODENAME="noble"
UBUNTU_BASE_FILE="ubuntu-base-${UBUNTU_VERSION}-base-arm64.tar.gz"
UBUNTU_URL="https://cdimage.ubuntu.com/ubuntu-base/releases/${UBUNTU_CODENAME}/release/${UBUNTU_BASE_FILE}"
# SHA256 from https://cdimage.ubuntu.com/ubuntu-base/releases/noble/release/SHA256SUMS
UBUNTU_SHA256="a91d5a93010193712d346d761372b7c9db6dfcf093893161c64ca107f05914f2"
UBUNTU_PORTS_URL="https://ports.ubuntu.com/ubuntu-ports"

# Termux proot package — aarch64 static binary (fallback path, unchanged)
PROOT_VERSION="5.1.107-70"
PROOT_DEB_URL="https://packages.termux.dev/apt/termux-main/pool/main/p/proot/proot_${PROOT_VERSION}_aarch64.deb"

FORCE="${FORCE_ROOTFS:-0}"
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $arg (try --help)" >&2; exit 2 ;;
  esac
done

mkdir -p "$ASSETS_DIR"

ROOTFS_FILE="$ASSETS_DIR/ubuntu-rootfs.tar.gz"
PROOT_FILE="$ASSETS_DIR/proot-aarch64"

sha256_check() { # file expected
  if command -v sha256sum >/dev/null 2>&1; then
    echo "$2  $1" | sha256sum -c -
  else
    echo "$2  $1" | shasum -a 256 -c -
  fi
}

# --- Ubuntu rootfs ---
if [ -f "$ROOTFS_FILE" ] && [ "$FORCE" != "1" ]; then
    echo "✓ Ubuntu rootfs already exists: $ROOTFS_FILE"
else
    echo "Building Ubuntu ${UBUNTU_VERSION} arm64 rootfs..."
    WORKDIR="$(mktemp -d)"
    trap 'rm -rf "$WORKDIR"' EXIT
    STAGE="$WORKDIR/rootfs"
    mkdir -p "$STAGE"

    echo "Downloading $UBUNTU_BASE_FILE..."
    curl -fSL -o "$WORKDIR/$UBUNTU_BASE_FILE" "$UBUNTU_URL"
    sha256_check "$WORKDIR/$UBUNTU_BASE_FILE" "$UBUNTU_SHA256"

    echo "Extracting Ubuntu Base..."
    tar -xzf "$WORKDIR/$UBUNTU_BASE_FILE" -C "$STAGE"

    # apt sources for arm64 (ports.ubuntu.com). The app may replace this
    # file at runtime from Mirror settings; keep the path identical:
    # etc/apt/sources.list.d/ubuntu.sources (deb822).
    mkdir -p "$STAGE/etc/apt/sources.list.d"
    cat > "$STAGE/etc/apt/sources.list.d/ubuntu.sources" <<EOF
Types: deb
URIs: ${UBUNTU_PORTS_URL}
Suites: ${UBUNTU_CODENAME} ${UBUNTU_CODENAME}-updates ${UBUNTU_CODENAME}-backports ${UBUNTU_CODENAME}-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
EOF
    # Ubuntu Base ships a legacy sources.list pointing at archive.ubuntu.com
    # (amd64); drop it so arm64 apt only uses the ports sources above.
    rm -f "$STAGE/etc/apt/sources.list"

    # Placeholder DNS for the build-time apt run. At runtime the app
    # rewrites etc/resolv.conf from Android system DNS on every boot.
    if [ -f /etc/resolv.conf ]; then
        cp /etc/resolv.conf "$STAGE/etc/resolv.conf"
    else
        printf 'nameserver 8.8.8.8\nnameserver 8.8.4.4\n' > "$STAGE/etc/resolv.conf"
    fi

    # Keep the rootfs small: no man pages / docs / translations.
    mkdir -p "$STAGE/etc/dpkg/dpkg.cfg.d" "$STAGE/etc/apt/apt.conf.d"
    cat > "$STAGE/etc/dpkg/dpkg.cfg.d/01-nanomuse-nodoc" <<'EOF'
path-exclude=/usr/share/man/*
path-exclude=/usr/share/doc/*/README*
path-exclude=/usr/share/doc/*/changelog*
path-include=/usr/share/doc/*/copyright
path-exclude=/usr/share/locale/*
path-exclude=/usr/share/gnome/help/*
path-exclude=/usr/share/help/*
path-exclude=/usr/share/lintian/*
path-exclude=/usr/share/linda/*
EOF
    cat > "$STAGE/etc/apt/apt.conf.d/99-nanomuse-slim" <<'EOF'
APT::Install-Recommends "false";
APT::Install-Suggests "false";
Acquire::Languages "none";
// PRoot has no real privilege separation: apt's _apt sandbox user
// cannot setuid away from the fake root, so download as root.
APT::Sandbox::User "root";
EOF
    # No init system runs in the sandbox; never try to start services.
    printf '#!/bin/sh\nexit 101\n' > "$STAGE/usr/sbin/policy-rc.d"
    chmod +x "$STAGE/usr/sbin/policy-rc.d"

    if [ "${SKIP_PACKAGE_INSTALL:-0}" = "1" ]; then
        echo "SKIP_PACKAGE_INSTALL=1: packing plain Ubuntu Base"
    else
        PACKAGES="${UBUNTU_PACKAGES:-bash coreutils curl git jq openssh-client python3 python3-pip python3-venv python3-httpx nodejs npm ca-certificates tzdata procps less file unzip xz-utils busybox-static}"
        HOST_ARCH="$(uname -m)"
        QEMU_ARGS=()
        if [ "$HOST_ARCH" != "aarch64" ] && [ "$HOST_ARCH" != "arm64" ]; then
            QEMU_BIN="$(command -v qemu-aarch64-static || command -v qemu-aarch64 || true)"
            if [ -z "$QEMU_BIN" ]; then
                echo "Error: qemu-aarch64-static is required on $HOST_ARCH hosts." >&2
                echo "Install it (Ubuntu/Debian: apt install qemu-user-static proot)" >&2
                echo "or rerun with SKIP_PACKAGE_INSTALL=1 for a base-only rootfs." >&2
                exit 1
            fi
            QEMU_ARGS=(-q "$QEMU_BIN")
        fi
        PROOT_BIN="${PROOT_BIN:-$(command -v proot || true)}"
        if [ -z "$PROOT_BIN" ]; then
            echo "Error: host proot is required to install arm64 packages." >&2
            echo "Install it (Ubuntu/Debian: apt install proot) or set PROOT_BIN." >&2
            exit 1
        fi
        echo "Installing packages with apt-get (proot): $PACKAGES"
        # --link2symlink mirrors the on-device PRoot flags: Android /data
        # refuses cross-directory hardlinks, dpkg needs the translation.
        env DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 \
          "$PROOT_BIN" -0 --link2symlink -r "$STAGE" \
          -b /dev -b /proc -b /sys "${QEMU_ARGS[@]}" \
          /bin/sh -c "apt-get update && apt-get install -y --no-install-recommends $PACKAGES && apt-get clean && rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb"
    fi

    # /bin/ash bridge: Ubuntu has no ash. Point it at bash so scripts
    # with #!/bin/ash keep working; /bin/sh stays dash (Ubuntu default).
    # busybox-static (in the package list) provides /bin/busybox as a
    # bridge for legacy scripts; the app shims use procps/coreutils.
    ln -sf bash "$STAGE/usr/bin/ash"

    # Deterministic-ish identity for the sandbox; hostname file ships
    # in the default_mount overlay (minis), this is only a fallback.
    printf 'minis\n' > "$STAGE/etc/hostname"
    : > "$STAGE/etc/machine-id" 2>/dev/null || true

    # Verify the staged rootfs really is Ubuntu with the tools the app
    # checks at runtime (RootfsManager / verify-sandbox-apk.py).
    grep -q '^ID=ubuntu' "$STAGE/etc/os-release"
    test -x "$STAGE/usr/bin/bash"
    test -x "$STAGE/usr/bin/dash"
    test -x "$STAGE/usr/bin/apt-get"
    test -e "$STAGE/usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1"

    echo "Packing $ROOTFS_FILE..."
    tar --sort=name --owner=0 --group=0 --numeric-owner \
        -czf "$ROOTFS_FILE.tmp" -C "$STAGE" .
    mv "$ROOTFS_FILE.tmp" "$ROOTFS_FILE"
    echo "✓ Built: $ROOTFS_FILE ($(du -h "$ROOTFS_FILE" | cut -f1))"
    rm -rf "$WORKDIR"
    trap - EXIT
fi

# --- PRoot binary ---
if [ -f "$PROOT_FILE" ]; then
    echo "✓ PRoot binary already exists: $PROOT_FILE"
else
    echo "Downloading PRoot ${PROOT_VERSION} aarch64 from Termux..."

    TMPDIR="$(mktemp -d)"
    trap 'rm -rf "$TMPDIR"' EXIT

    DEB_FILE="$TMPDIR/proot.deb"
    curl -fSL -o "$DEB_FILE" "$PROOT_DEB_URL"

    # Extract .deb (it's an ar archive containing data.tar.xz)
    cd "$TMPDIR"
    ar x "$DEB_FILE"

    # Extract data archive
    if [ -f "data.tar.xz" ]; then
        tar xf data.tar.xz
    elif [ -f "data.tar.gz" ]; then
        tar xzf data.tar.gz
    elif [ -f "data.tar.zst" ]; then
        zstd -d data.tar.zst -o data.tar
        tar xf data.tar
    else
        echo "Error: Could not find data archive in .deb"
        ls -la "$TMPDIR"
        exit 1
    fi

    # Find the proot binary
    PROOT_BIN=$(find "$TMPDIR" -name "proot" -type f | head -1)
    if [ -z "$PROOT_BIN" ]; then
        echo "Error: Could not find proot binary in extracted .deb"
        find "$TMPDIR" -type f
        exit 1
    fi

    cp "$PROOT_BIN" "$PROOT_FILE"
    chmod +x "$PROOT_FILE"
    cd "$PROJECT_ROOT"

    echo "✓ Extracted PRoot binary: $PROOT_FILE ($(du -h "$PROOT_FILE" | cut -f1))"
fi

echo ""
echo "Assets ready in: $ASSETS_DIR"
ls -lh "$ASSETS_DIR"
