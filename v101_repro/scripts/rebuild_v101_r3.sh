#!/usr/bin/env bash
set -euo pipefail
export PATH="$HOME/bin:/opt/homebrew/opt/python@3.11/libexec/bin:/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:/opt/homebrew/opt/bison/bin:/opt/homebrew/opt/unifdef/bin:/opt/homebrew/opt/llvm/bin:/opt/homebrew/opt/lld/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
export CLANG_BIN="$HOME/unixnu_work/uefi-toolchain/"
export UNIXNU_IPSW_JOBS=10
export UNIXNU_PAGE_SIZE=16384
export UNIXNU_GPU_BACKEND=native
export UNIXNU_UNIQUE_CHIP_ID=00000001
export NATIVE_METAL_DIR="$HOME/unixnu_work/NativeMetal"
export UNIXNU_NATIVEMETAL_DIR="$HOME/unixnu_work/NativeMetal"
export UNIXNU_ROOT="$HOME/unixnu_work/UniXNU"
export http_proxy="http://127.0.0.1:7897"
export https_proxy="http://127.0.0.1:7897"
export NO_PROXY="localhost,127.0.0.1,updates.cdn-apple.com,swcdn.apple.com,mirrors.tuna.tsinghua.edu.cn,rsproxy.cn,www.modelscope.cn,modelscope.cn"

PY="/opt/homebrew/opt/python@3.11/bin/python3.11"
ROOT="$HOME/unixnu_work/UniXNU"
DEVICE="$HOME/unixnu_work/device"
UEFI="$HOME/unixnu_work/uefi-sheng"
WORK_DIR="$ROOT/out/sheng/macos-27.3-26C5035r/sheng_macos"
MERGE_DIR="$WORK_DIR/runtime/sheng_v101_final"
ADDON_BASE="$WORK_DIR/runtime/fingerprint-addon.bin"
TRUST_BASE="$WORK_DIR/runtime/owner-trust.bundle"
ADD_DIR="$WORK_DIR/tree/scripts/addon-add-dir.py"
TRUST_TOOL="$WORK_DIR/tree/scripts/owner-trust-bundle.py"

echo "=== [1/5] Incremental rebuild kernel (KeyboardCover ShengCoverEnabled) ==="
"$PY" "$ROOT/unixnu" build kernel -D "$DEVICE" --os macos-27 --uefi "$UEFI" --gpu-backend native

echo "=== [2/5] Rebuild ShengKeyboard (watchdog + removeExcluding + ShengCoverEnabled + lockscreen) ==="
rm -rf "$MERGE_DIR/keyboard-out"
"$PY" "$DEVICE/scripts/build-sheng-keyboard.py" \
  --out "$MERGE_DIR/keyboard-out" \
  --pagesize 16384 \
  --addon-in "$ADDON_BASE" \
  --addon-out "$MERGE_DIR/addon-step1.bin" \
  --trust-in "$TRUST_BASE" \
  --trust-out "$MERGE_DIR/trust-step1.bundle" \
  --core "$ROOT"

PEN_DAEMON_HASH=$(xcrun codesign --display --verbose=4 "$MERGE_DIR/pen-out/bin/unixnu-focus-pen" 2>&1 | sed -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p')
PEN_APP_HASH=$(xcrun codesign --display --verbose=4 "$MERGE_DIR/pen-out/Applications/Xiaomi Pen.app" 2>&1 | sed -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p')
"$PY" "$TRUST_TOOL" add-hashes --in "$MERGE_DIR/trust-step1.bundle" --out "$MERGE_DIR/trust-step2.bundle" "$PEN_DAEMON_HASH"
"$PY" "$TRUST_TOOL" add-hashes --in "$MERGE_DIR/trust-step2.bundle" --out "$MERGE_DIR/trust-final.bundle" "$PEN_APP_HASH"

"$PY" "$ADD_DIR" "$MERGE_DIR/addon-step1.bin" "$MERGE_DIR/addon-final.bin" \
  "Applications/Xiaomi Pen.app" "$MERGE_DIR/pen-out/Applications/Xiaomi Pen.app" \
  bin "$MERGE_DIR/pen_bin" \
  Library/LaunchAgents "$MERGE_DIR/pen-out/Library/LaunchAgents" \
  Library/LaunchDaemons "$MERGE_DIR/extra_daemons" \
  Library/Preferences "$MERGE_DIR/extra_prefs"

echo "=== [3/5] Verify ALL 36+ REDLINES ==="
"$PY" "$HOME/verify_redlines.py" "$WORK_DIR" "$MERGE_DIR/addon-final.bin" "$MERGE_DIR/trust-final.bundle"

echo "=== [4/5] Re-seal payload.img ==="
"$PY" "$ROOT/unixnu" build payload -D "$DEVICE" --os macos-27 --uefi "$UEFI" --gpu-backend native \
  --data-ramdisk "$WORK_DIR/runtime/data.dbr" \
  --owner-trust-cache "$MERGE_DIR/trust-final.bundle" \
  --gpu-addon "$MERGE_DIR/addon-final.bin"

echo "=== [5/5] Pack 8GB / 12GB / 16GB v101-r3 boot images ==="
for ram in 8gb 12gb 16gb; do
  "$PY" "$ROOT/unixnu" bootimg -D "$DEVICE" --os macos-27 --uefi "$UEFI" \
    --fd "$HOME/cloud_assets/v100_fds/SILICIUM_UEFI_${ram}.fd" \
    --dtb "$WORK_DIR/device-tree/hardware.dtb" \
    --ramdisk "$WORK_DIR/payload/payload.img" \
    -o "$WORK_DIR/boot/boot-${ram}.img"
done
cd "$WORK_DIR/boot"
tar -cf - boot-8gb.img boot-12gb.img boot-16gb.img | /opt/homebrew/bin/zstd -3 --long=27 -T0 -o "$HOME/v101_r3_3ram.tar.zst"
ls -lh boot-*gb.img "$HOME/v101_r3_3ram.tar.zst"
shasum -a 256 boot-*gb.img
echo "=== V101_R3_ALL_DONE ==="
