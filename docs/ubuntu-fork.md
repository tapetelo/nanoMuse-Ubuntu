# nanoMuse Ubuntu

Fork pribadi nanoMuse Android yang mengganti sandbox Alpine dengan
**Ubuntu 24.04 LTS arm64** (glibc, apt/dpkg). Aplikasi, agent, dan fitur
nanoMuse tidak berubah; yang berubah adalah sistem Linux di dalam sandbox
PRoot-nya.

## Basis

- Upstream: [nano-muse/nanoMuse](https://github.com/nano-muse/nanoMuse)
- Commit basis patch source branch `ubuntu-rootfs`:
  `0290fd61f319ae555d7abe9f2d74f53946cd9099` (nanoMuse 1.0.10, versionCode 54)
- Basis repack APK saat ini: upstream v1.0.11 (versionCode 58)
- Lisensi: GPL-3.0-or-later, sama seperti upstream (lihat `LICENSE`).

## Apa yang berubah

- Rootfs sandbox: Ubuntu Base 24.04.5 arm64 + bash, Python 3.12
  (pip/venv/httpx), Node.js 18 + npm, git, curl, jq, openssh-client,
  procps, busybox-static, dan paket pendukung lain.
- `apt`/`dpkg` bekerja di dalam sandbox (sumber: ports.ubuntu.com).
- Shim kompatibilitas `apk` menerjemahkan perintah lama (`apk add`, dst.)
  ke apt, supaya skrip dan kebiasaan Alpine tetap jalan.
- Overlay `default_mount` disesuaikan ke apt/bash; teks prompt agent,
  mirror UI (APT), dan penanganan rootfs di Kotlin diperbarui pada patch
  source branch ini.
- PRoot dan loader W^X tidak berubah.

## Cara build

### Lewat GitHub Actions (disarankan)

Workflow `.github/workflows/ubuntu-apk.yml` membangun APK dengan metode
repack: mengunduh APK resmi upstream v1.0.11 (SHA256 diverifikasi),
membangun rootfs Ubuntu, mengganti asset rootfs, lalu menandatangani APK.

1. Atur empat secrets di repo (Settings → Secrets and variables → Actions):
   - `ANDROID_KEYSTORE_BASE64`: isi file keystore (`.jks`) dalam base64
   - `ANDROID_KEYSTORE_PASSWORD`: password keystore
   - `ANDROID_KEY_ALIAS`: alias kunci di dalam keystore
   - `ANDROID_KEY_PASSWORD`: password kunci
2. Jalankan workflow dari tab **Actions → nanoMuse Ubuntu APK → Run
   workflow** (pilih branch `ubuntu-rootfs`). Hasilnya tersedia sebagai
   artifact `nanoMuse-ubuntu-arm64`.
3. Untuk rilis resmi, dorong tag `ubuntu-v1.0.0` (dan seterusnya) pada
   branch ini; workflow akan membuat GitHub Release berisi APK dan file
   `.sha256`-nya.

File keystore tidak pernah masuk repo. Buat keystore sendiri sekali
(`keytool -genkeypair`), simpan salinannya di tempat aman, dan pakai kunci
yang sama untuk semua rilis fork ini agar update bisa menimpa instalasi
sebelumnya.

### Build lokal

Di host Linux x86_64 (perlu `proot`, `qemu-user-static`, JDK 21, dan
Android SDK build-tools):

```sh
bash scripts/ubuntu/build-rootfs.sh

export ROOTFS_TAR="$PWD/build/ubuntu-rootfs/rootfs.tar"
export KEYSTORE=/path/ke/keystore.jks
export KEYSTORE_PASSWORD=...
export KEY_ALIAS=...
export KEY_PASSWORD=...
bash scripts/ubuntu/repack-apk.sh
```

APK hasil ada di `dist/nanoMuse-ubuntu-arm64.apk` beserta `.sha256`-nya.

### Build dari source

Branch ini juga berisi patch source penuh (rantai build rootfs di
`android/scripts/prepare_android_sandbox.sh`, runtime Kotlin, overlay,
dan test). Untuk build Gradle dari source, ikuti
`android/BUILDING.md`, lalu:

```sh
git submodule update --init android/deps/proot
bash scripts/android/build-natives.sh --force
cd android/src/android
./gradlew :app:assembleDebug --console=plain --no-daemon
```

Catatan jujur: jalur repack di atas adalah jalur yang sudah teruji di
perangkat nyata (Android 13 arm64). Build Gradle dari source pada branch
ini belum diverifikasi CI; anggap sebagai jalur pengembangan.

## Cara pasang APK

APK fork ditandatangani dengan kunci yang **berbeda** dari nanoMuse resmi,
jadi Android menolak menimpanya langsung ke instalasi resmi.

1. Backup/ekspor data nanoMuse resmi (percakapan, memori, skills,
   workspace). Data lokal lama bisa hilang saat uninstall.
2. Siapkan ruang kosong 2 sampai 3 GB (rootfs Ubuntu terekstrak ±500 MB).
3. Uninstall nanoMuse resmi, lalu pasang APK fork (izinkan
   “Install unknown apps” untuk aplikasi pembukanya).
4. Buka aplikasi, izinkan notifikasi, lalu atur
   Settings → Apps → nanoMuse → Battery → **Unrestricted** agar sandbox
   tidak dimatikan Android saat latar.
5. Uji cepat di shell nanoMuse:

   ```sh
   cat /etc/os-release   # ID=ubuntu
   apt update
   apt install -y htop
   python3 --version && node --version
   ```

Update fork berikutnya (kunci yang sama) bisa langsung menimpa instalasi
fork sebelumnya tanpa uninstall.

## Lisensi

Fork ini diterbitkan di bawah GPL-3.0-or-later, sama seperti nanoMuse
upstream. Lihat `LICENSE`. Paket-paket Ubuntu di dalam rootfs mengikuti
lisensi masing-masing dari arsip Ubuntu; rootfs dibangun saat build,
tidak disimpan di repo ini.
