#!/bin/bash
# repack-apk.sh: buat APK nanoMuse Ubuntu dengan metode repack:
# ambil APK resmi nanoMuse, ganti asset rootfs Alpine dengan rootfs Ubuntu
# (nama asset dipertahankan agar aplikasi tetap mengenalnya), ganti file
# overlay default_mount dengan versi branch ini, zipalign, lalu tanda tangani.
#
# Lingkungan yang dibutuhkan:
#   ROOTFS_TAR          path rootfs.tar dari build-rootfs.sh (wajib)
#   KEYSTORE            path file keystore penanda tangan (wajib)
#   KEYSTORE_PASSWORD   password keystore (wajib)
#   KEY_ALIAS           alias kunci (wajib)
#   KEY_PASSWORD        password kunci (wajib)
#   OFFICIAL_APK_URL    URL APK resmi (default: rilis v1.0.10 upstream)
#   OFFICIAL_APK_SHA256 SHA256 APK resmi (default: checksum rilis v1.0.10)
#   OUT_APK             path keluaran (default: dist/nanoMuse-ubuntu-arm64.apk)
#   ANDROID_HOME        lokasi Android SDK (untuk build-tools)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
DEFAULT_MOUNT="$REPO_ROOT/android/src/android/app/src/main/assets/default_mount"

OFFICIAL_APK_URL="${OFFICIAL_APK_URL:-https://github.com/nano-muse/nanoMuse/releases/download/v1.0.10/nanoMuse-1.0.10-arm64.apk}"
OFFICIAL_APK_SHA256="${OFFICIAL_APK_SHA256:-6e44ba06e18f149e88fedb72bede9494656dade604343b54cf316c1bde32b696}"
OUT_APK="${OUT_APK:-$REPO_ROOT/dist/nanoMuse-ubuntu-arm64.apk}"

: "${ROOTFS_TAR:?ROOTFS_TAR belum diset}"
: "${KEYSTORE:?KEYSTORE belum diset}"
: "${KEYSTORE_PASSWORD:?KEYSTORE_PASSWORD belum diset}"
: "${KEY_ALIAS:?KEY_ALIAS belum diset}"
: "${KEY_PASSWORD:?KEY_PASSWORD belum diset}"
[ -f "$ROOTFS_TAR" ] || { echo "ROOTFS_TAR tidak ditemukan: $ROOTFS_TAR"; exit 1; }
[ -f "$KEYSTORE" ] || { echo "KEYSTORE tidak ditemukan: $KEYSTORE"; exit 1; }

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
[ -n "$SDK" ] || { echo "ANDROID_HOME belum diset"; exit 1; }
BUILD_TOOLS="$(ls -d "$SDK"/build-tools/*/ 2>/dev/null | sort -V | tail -1)"
[ -n "$BUILD_TOOLS" ] || { echo "build-tools tidak ditemukan di $SDK"; exit 1; }
echo "build-tools: $BUILD_TOOLS"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$(dirname "$OUT_APK")"

echo "== 1. Unduh APK resmi =="
curl -fL -o "$WORK/official.apk" "$OFFICIAL_APK_URL"
echo "$OFFICIAL_APK_SHA256  $WORK/official.apk" | sha256sum -c -

echo "== 2. Ganti asset rootfs + overlay default_mount =="
cp "$WORK/official.apk" "$WORK/unsigned.apk"
ROOTFS_TAR="$ROOTFS_TAR" DEFAULT_MOUNT="$DEFAULT_MOUNT" APK="$WORK/unsigned.apk" python3 - <<'PY'
import os, pathlib, zipfile

apk = pathlib.Path(os.environ["APK"])
rootfs_tar = pathlib.Path(os.environ["ROOTFS_TAR"])
base = pathlib.Path(os.environ["DEFAULT_MOUNT"])

targets = {}
for f in sorted(base.rglob("*")):
    if f.is_file():
        targets["assets/default_mount/" + str(f.relative_to(base))] = f

zin = zipfile.ZipFile(apk, "r")
tmp = apk.with_suffix(".tmp.apk")
zout = zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED)
replaced = []
for item in zin.infolist():
    data = zin.read(item.filename)
    if item.filename == "assets/alpine-minirootfs.tar":
        data = rootfs_tar.read_bytes()
        replaced.append(item.filename)
    elif item.filename in targets:
        data = targets[item.filename].read_bytes()
        replaced.append(item.filename)
    zi = zipfile.ZipInfo(item.filename, date_time=item.date_time)
    zi.compress_type = item.compress_type
    zi.external_attr = item.external_attr
    zi.create_system = item.create_system
    zout.writestr(zi, data, compress_type=item.compress_type)
zout.close()
zin.close()
tmp.replace(apk)
print("Entri diganti:", len(replaced))
for name in replaced:
    print(" -", name)
PY

echo "== 3. zipalign =="
"$BUILD_TOOLS/zipalign" -f -p 4 "$WORK/unsigned.apk" "$WORK/aligned.apk"
"$BUILD_TOOLS/zipalign" -c -p 4 "$WORK/aligned.apk" && echo "zipalign OK"

echo "== 4. Tanda tangan =="
"$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-key-alias "$KEY_ALIAS" \
  --ks-pass "pass:$KEYSTORE_PASSWORD" --key-pass "pass:$KEY_PASSWORD" \
  --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled true \
  --out "$OUT_APK" "$WORK/aligned.apk"

echo "== 5. Verifikasi =="
"$BUILD_TOOLS/apksigner" verify --verbose --print-certs "$OUT_APK" | sed -n '1,20p'
"$BUILD_TOOLS/aapt2" dump badging "$OUT_APK" 2>/dev/null | sed -n '1,4p' || true
python3 - "$OUT_APK" <<'PY'
import io, sys, tarfile, zipfile

z = zipfile.ZipFile(sys.argv[1])
data = z.read("assets/alpine-minirootfs.tar")
print("Asset rootfs di APK akhir:", len(data), "byte")
t = tarfile.open(fileobj=io.BytesIO(data))
names = set(t.getnames())
for want in ["./etc/os-release", "./usr/local/bin/apk", "./usr/bin/busybox", "./usr/bin/apt-get", "./etc/pip.conf"]:
    print(want, "ADA" if want in names else "TIDAK ADA")
    assert want in names, want
bin_member = t.getmember("./bin")
print("./bin symlink ->", bin_member.linkname)
assert bin_member.issym() and bin_member.linkname == "usr/bin", "./bin harus symlink ke usr/bin (usrmerge)"
f = t.extractfile("./etc/os-release")
text = f.read().decode()
assert "ID=ubuntu" in text
print(text.splitlines()[0])
PY
ls -lh "$OUT_APK"
sha256sum "$OUT_APK" | tee "$OUT_APK.sha256"
echo "SELESAI: $OUT_APK"
