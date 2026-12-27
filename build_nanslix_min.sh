#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# Nanslix 最低限動作ディスクイメージ (nanslix-min.img) 自動ビルドスクリプト
# 構成: GPT 4パーティション
#   1. NXBOOT          (EFI System Partition, FAT32, 256MB)
#   2. Nanslix System  (C:\ 相当, ext4, 2048MB)
#   3. Linuxパーティション (互換・隔離領域, ext4, 1024MB)
#   4. Nanslix RE      (回復環境, ext4, 残り約760MB)
# ==============================================================================

IMG_NAME="${1:-nanslix-min.img}"
IMG_SIZE_MB=4096
WORK_DIR="$(mktemp -d /tmp/nanslix-build.XXXXXX)"
LOOP_DEV=""

cleanup() {
    set +e
    if mountpoint -q "${WORK_DIR}/mnt/boot"; then umount "${WORK_DIR}/mnt/boot"; fi
    if mountpoint -q "${WORK_DIR}/mnt/sys";  then umount "${WORK_DIR}/mnt/sys";  fi
    if mountpoint -q "${WORK_DIR}/mnt/linux"; then umount "${WORK_DIR}/mnt/linux"; fi
    if mountpoint -q "${WORK_DIR}/mnt/re";   then umount "${WORK_DIR}/mnt/re";   fi
    if [[ -n "${LOOP_DEV}" ]]; then
        losetup -d "${LOOP_DEV}" 2>/dev/null || true
    fi
    rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

if [[ $EUID -ne 0 ]]; then
    echo "エラー: ループデバイスの操作とマウントのため、sudo / root権限で実行してください。"
    exit 1
fi

for cmd in truncate parted losetup mkfs.fat mkfs.ext4; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "エラー: 必要なコマンドが見つかりません: $cmd"
        exit 1
    fi
done

echo "[1/5] 空のディスクイメージ (${IMG_SIZE_MB}MB) を作成しています: ${IMG_NAME}"
truncate -s "${IMG_SIZE_MB}M" "${IMG_NAME}"

echo "[2/5] GPT 4パーティションテーブルを作成しています..."
parted -s "${IMG_NAME}" mklabel gpt
# 1: NXBOOT (1MiB - 257MiB)
parted -s "${IMG_NAME}" mkpart NXBOOT fat32 1MiB 257MiB
parted -s "${IMG_NAME}" set 1 esp on
# 2: Nanslix System / C:\ (257MiB - 2305MiB)
parted -s "${IMG_NAME}" mkpart NanslixSystem ext4 257MiB 2305MiB
# 3: Linuxパーティション / 隔離領域 (2305MiB - 3329MiB)
parted -s "${IMG_NAME}" mkpart LinuxPartition ext4 2305MiB 3329MiB
# 4: Nanslix RE / 回復環境 (3329MiB - 100%)
parted -s "${IMG_NAME}" mkpart NanslixRE ext4 3329MiB 100%

echo "[3/5] ループデバイスを割り当ててフォーマットしています..."
LOOP_DEV="$(losetup -Pf --show "${IMG_NAME}")"
sleep 1

mkfs.fat -F32 -n "NXBOOT" "${LOOP_DEV}p1" >/dev/null
mkfs.ext4 -q -F -L "Nanslix" "${LOOP_DEV}p2"
mkfs.ext4 -q -F -L "LinuxPart" "${LOOP_DEV}p3"
mkfs.ext4 -q -F -L "NanslixRE" "${LOOP_DEV}p4"

mkdir -p "${WORK_DIR}/mnt/"{boot,sys,linux,re}
mount "${LOOP_DEV}p1" "${WORK_DIR}/mnt/boot"
mount "${LOOP_DEV}p2" "${WORK_DIR}/mnt/sys"
mount "${LOOP_DEV}p3" "${WORK_DIR}/mnt/linux"
mount "${LOOP_DEV}p4" "${WORK_DIR}/mnt/re"

echo "[4/5] Nanslix ディレクトリツリー (C:\\) と最低限スタブを配置しています..."
SYS="${WORK_DIR}/mnt/sys"

# C:\ 配下の完全独自構成
mkdir -p "${SYS}/Nanslix/"{Boot,system,Command,system86,drivers,config,logs,temp,runtime,sxs}
mkdir -p "${SYS}/Devices"
mkdir -p "${SYS}/AppFiles"
mkdir -p "${SYS}/AppFiles86"
mkdir -p "${SYS}/AppData"
mkdir -p "${SYS}/Users/Default"

# NXBOOT (EFI) 側の基本構成
mkdir -p "${WORK_DIR}/mnt/boot/EFI/BOOT"
cat <<'EOF' > "${WORK_DIR}/mnt/boot/nanslix-boot.cfg"
# NXBOOT 起動設定 (UEFI / 最小動作テンプレート)
default=nanslix
timeout=3
root=LABEL=Nanslix
init=/Nanslix/system/init.nxe
EOF

# Boot\ (Windows\Boot準拠の静的ブート資材置き場・通常時は非関与)
cat <<'EOF' > "${SYS}/Nanslix/Boot/README.txt"
Nanslix\Boot - Static boot resources (non-interactive during normal runtime).
EOF

# 環境変数・レジストリ相当DBの初期定義
cat <<'EOF' > "${SYS}/Nanslix/config/env.conf"
NanslixRoot=C:\Nanslix
SystemRoot=C:\Nanslix
PATH=C:\Nanslix\system;C:\Nanslix\Command
EOF

# system\ コアスタブ (.nxe)
for bin in init.nxe nct.nxe dscprompt.nxe taskmgr.nxe nsc.nxe ndm.nxe notepad.nxe regedit.nxe; do
    printf '#!/bin/sh\necho "[Nanslix Stub] %s started."\n' "$bin" > "${SYS}/Nanslix/system/${bin}"
    chmod +x "${SYS}/Nanslix/system/${bin}"
done

# explorer.nxe (C:\Nanslix\ 直下)
printf '#!/bin/sh\necho "[Nanslix Shell] explorer.nxe started."\n' > "${SYS}/Nanslix/explorer.nxe"
chmod +x "${SYS}/Nanslix/explorer.nxe"

# Command\ 基本コマンドスタブ (.nxe)
for cmd in del.nxe dir.nxe copy.nxe xcopy.nxe robocopy.nxe move.nxe ren.nxe \
           attrib.nxe type.nxe more.nxe fc.nxe find.nxe findstr.nxe sort.nxe \
           cd.nxe md.nxe mklink.nxe perm.nxe nsc.nxe ndm.nxe icacls.nxe \
           takeown.nxe whoami.nxe runas.nxe tasklist.nxe taskkill.nxe \
           systeminfo.nxe ver.nxe ipconfig.nxe ping.nxe cls.nxe echo.nxe \
           set.nxe exit.nxe help.nxe; do
    printf '#!/bin/sh\necho "[Nanslix Command] %s %s"\n' "$cmd" '"$@"' > "${SYS}/Nanslix/Command/${cmd}"
    chmod +x "${SYS}/Nanslix/Command/${cmd}"
done

# sxs\ 初期マニフェスト（nsc /scannow & ndm 用）
cat <<'EOF' > "${SYS}/Nanslix/sxs/manifest.db"
# Nanslix Component Store Manifest (v0.1 minimal)
EOF

# ログ初期ファイル
touch "${SYS}/Nanslix/logs/boot.log" "${SYS}/Nanslix/logs/perm.log" "${SYS}/Nanslix/logs/nsc.log"

# Linuxパーティション (隔離領域)
mkdir -p "${WORK_DIR}/mnt/linux/"{compat,fallback}
cat <<'EOF' > "${WORK_DIR}/mnt/linux/README.txt"
Linuxパーティション - 移行困難なLinux依存バイナリの隔離領域（通常非表示）
EOF

# Nanslix RE (回復環境)
mkdir -p "${WORK_DIR}/mnt/re/"{recovery,images,logs}
cat <<'EOF' > "${WORK_DIR}/mnt/re/README.txt"
Nanslix RE - オフライン修復・イメージ復元環境（通常非表示）
EOF

echo "[5/5] 同期してイメージをクローズしています..."
sync
echo "完了: ${IMG_NAME} を作成しました。"
echo "※ 実際にブートさせるには、NXBOOT/EFI/BOOT/ へ UEFI ブートローダとカーネルを配置してください。"
