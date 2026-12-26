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
export HTTP_PROXY="http://127.0.0.1:7897"
export HTTPS_PROXY="http://127.0.0.1:7897"
export NO_PROXY="localhost,127.0.0.1,updates.cdn-apple.com,swcdn.apple.com,mirrors.tuna.tsinghua.edu.cn,rsproxy.cn,www.modelscope.cn,modelscope.cn"

DEVICE="$HOME/unixnu_work/device"
ROOT="$HOME/unixnu_work/UniXNU"
UEFI="$HOME/unixnu_work/uefi-sheng"
WORK_DIR="$ROOT/out/sheng/macos-27.3-26C5035r/sheng_macos"
MERGE_DIR="$WORK_DIR/runtime/sheng_v101_final"

mkdir -p "$WORK_DIR/runtime" "$WORK_DIR/boot"
cp -f "$HOME/cloud_assets/gold_v3_data.dbr" "$WORK_DIR/runtime/data.dbr"

echo "=== [1/6] defconfig + build kernel, package, runtime, payload ==="
for attempt in 1 2 3 4; do
  if python3 "$ROOT/unixnu" defconfig sheng_macos_defconfig -D "$DEVICE" --os macos-27 &&      python3 "$ROOT/unixnu" build kernel package runtime payload -D "$DEVICE" --os macos-27 --uefi "$UEFI" --gpu-backend native        --data-ramdisk "$WORK_DIR/runtime/data.dbr"; then
    break
  fi
  echo "RETRY_BUILD_STEP1 attempt=$attempt"
  for mw in "$ROOT/.cache/mesa-work" "$WORK_DIR/tree/.cache/mesa-work"; do
    if [ -d "$mw/.git" ] && ! git -C "$mw" rev-parse HEAD >/dev/null 2>&1; then rm -rf "$mw"; fi
  done
  [ "$attempt" -lt 4 ] || exit 1
  sleep 3
done

echo "=== [2/6] Locate base addon & trust bundle ==="
ADDON_BASE=$(python3 - "$WORK_DIR/runtime" <<'PY'
import json, sys
from pathlib import Path
rt = Path(sys.argv[1])
if (rt / 'generated.json').is_file():
    g = json.loads((rt / 'generated.json').read_text())
    if g.get('gpu_addon') and Path(g['gpu_addon']).is_file():
        print(g['gpu_addon']); sys.exit(0)
if (rt / 'inputs.json').is_file():
    d = json.loads((rt / 'inputs.json').read_text())
    v = d.get('inputs', {}).get('gpu_addon')
    p = v.get('path') if isinstance(v, dict) else v
    if p and Path(p).is_file():
        print(p); sys.exit(0)
raise SystemExit('addon not found')
PY
)
TRUST_BASE=$(python3 - "$WORK_DIR/runtime" <<'PY'
import json, sys
from pathlib import Path
rt = Path(sys.argv[1])
if (rt / 'generated.json').is_file():
    g = json.loads((rt / 'generated.json').read_text())
    if g.get('trust_cache') and Path(g['trust_cache']).is_file():
        print(g['trust_cache']); sys.exit(0)
if (rt / 'inputs.json').is_file():
    d = json.loads((rt / 'inputs.json').read_text())
    v = d.get('inputs', {}).get('trust_cache')
    p = v.get('path') if isinstance(v, dict) else v
    if p and Path(p).is_file():
        print(p); sys.exit(0)
raise SystemExit('trust not found')
PY
)
echo "ADDON_BASE=$ADDON_BASE"
echo "TRUST_BASE=$TRUST_BASE"

echo "=== [3/6] Building ShengKeyboard (hot-unplug fix) + Focus Pen (daemon + Xiaomi Pen.app) + securetoken-disable + defaults v2 ==="
rm -rf "$MERGE_DIR"
mkdir -p "$MERGE_DIR/extra_daemons" "$MERGE_DIR/extra_prefs" "$MERGE_DIR/pen_bin"

# 3a. ShengKeyboard -> addon-step1.bin, trust-step1.bundle
python3 "$DEVICE/scripts/build-sheng-keyboard.py" \
  --out "$MERGE_DIR/keyboard-out" \
  --pagesize 16384 \
  --addon-in "$ADDON_BASE" \
  --addon-out "$MERGE_DIR/addon-step1.bin" \
  --trust-in "$TRUST_BASE" \
  --trust-out "$MERGE_DIR/trust-step1.bundle" \
  --core "$ROOT"

# 3b. Focus Pen -> unixnu-focus-pen + Xiaomi Pen.app (AppKit capsule, --live-activity off)
python3 "$DEVICE/scripts/build-focus-pen.py" \
  --out "$MERGE_DIR/pen-out" \
  --live-activity off

PEN_DAEMON_HASH=$(xcrun codesign --display --verbose=4 "$MERGE_DIR/pen-out/bin/unixnu-focus-pen" 2>&1 | sed -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p')
PEN_APP_HASH=$(xcrun codesign --display --verbose=4 "$MERGE_DIR/pen-out/Applications/Xiaomi Pen.app" 2>&1 | sed -n 's/^CDHash=\([0-9a-f]\{40\}\)$/\1/p')
echo "PEN_DAEMON_CDHASH=$PEN_DAEMON_HASH"
echo "PEN_APP_CDHASH=$PEN_APP_HASH"
test -n "$PEN_DAEMON_HASH" && test -n "$PEN_APP_HASH"

python3 "$ROOT/scripts/trust-append-module.py" "$MERGE_DIR/trust-step1.bundle" "$MERGE_DIR/trust-step2.bundle" "$PEN_DAEMON_HASH"
python3 "$ROOT/scripts/trust-append-module.py" "$MERGE_DIR/trust-step2.bundle" "$MERGE_DIR/trust-final.bundle" "$PEN_APP_HASH"

# 3c. Write org.unixnu.securetoken-disable.plist, org.unixnu.sheng-defaults.plist (v2), com.apple.keyboardtype.plist
python3 - "$MERGE_DIR" <<'PY'
import plistlib, sys
from pathlib import Path
mdir = Path(sys.argv[1])

st_cmd = (
    'DSCL="${UNIXNU_DSCL:-/usr/bin/dscl}"\n'
    'SLEEP="${UNIXNU_SLEEP:-/bin/sleep}"\n'
    'users=""\n'
    'for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do\n'
    '    users=$("$DSCL" . -list /Users UniqueID 2>/dev/null) && [ -n "$users" ] && break\n'
    '    "$SLEEP" 2\n'
    'done\n'
    '[ -n "$users" ] || exit 0\n'
    'printf \'%s\\n\' "$users" | while read -r user uid; do\n'
    '    case "$user" in ""|_*|root|daemon|nobody) continue ;; esac\n'
    '    case "$uid" in ""|*[!0-9]*) continue ;; esac\n'
    '    [ "$uid" -ge 500 ] 2>/dev/null || continue\n'
    '    auth=$("$DSCL" . -read "/Users/$user" AuthenticationAuthority 2>/dev/null) || continue\n'
    '    case "$auth" in\n'
    '        *";SecureToken;"*|*";OTI;"*) continue ;;\n'
    '    esac\n'
    '    if printf \'%s\\n\' "$auth" | /usr/bin/grep -qE \';DisabledTags;([^[:space:]]*;)?SecureToken(;|$|[[:space:]])\'; then\n'
    '        continue\n'
    '    fi\n'
    '    "$DSCL" . -append "/Users/$user" AuthenticationAuthority ";DisabledTags;SecureToken" >/dev/null 2>&1 || true\n'
    'done\n'
    'exit 0'
)
(mdir / 'extra_daemons/org.unixnu.securetoken-disable.plist').write_bytes(
    plistlib.dumps(dict(Label='org.unixnu.securetoken-disable', RunAtLoad=True, ProgramArguments=['/bin/sh', '-c', st_cmd]), fmt=plistlib.FMT_XML)
)

def_cmd = (
    'if [ ! -f /var/db/.sheng_defaults_v2_applied ]; then\n'
    '    pm_ok=0\n'
    '    for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do\n'
    '        if /usr/bin/pmset -a displaysleep 0 >/dev/null 2>&1 \\\n'
    '           && /usr/bin/pmset -b displaysleep 0 >/dev/null 2>&1 \\\n'
    '           && /usr/bin/pmset -c displaysleep 0 >/dev/null 2>&1; then\n'
    '            pm_ok=1\n'
    '            break\n'
    '        fi\n'
    '        /bin/sleep 2\n'
    '    done\n'
    '    for u in /Users/*; do\n'
    '        [ -d "$u" ] || continue\n'
    '        name=$(/usr/bin/basename "$u")\n'
    '        [ "$name" = "Shared" ] && continue\n'
    '        /usr/bin/defaults write "$u/Library/Preferences/.GlobalPreferences" com.apple.swipescrolldirection -bool false >/dev/null 2>&1 || true\n'
    '        /usr/sbin/chown "$name:staff" "$u/Library/Preferences/.GlobalPreferences.plist" >/dev/null 2>&1 || true\n'
    '    done\n'
    '    /usr/bin/killall -HUP cfprefsd >/dev/null 2>&1 || true\n'
    '    if [ "$pm_ok" = "1" ]; then\n'
    '        /usr/bin/touch /var/db/.sheng_defaults_v2_applied >/dev/null 2>&1 || true\n'
    '    fi\n'
    'fi\n'
    'exit 0'
)
(mdir / 'extra_daemons/org.unixnu.sheng-defaults.plist').write_bytes(
    plistlib.dumps(dict(Label='org.unixnu.sheng-defaults', RunAtLoad=True, ProgramArguments=['/bin/sh', '-c', def_cmd]), fmt=plistlib.FMT_XML)
)

prefs = {'keyboardtype': {'0-0-0': 40, '1-1575-0': 40}}
(mdir / 'extra_prefs/com.apple.keyboardtype.plist').write_bytes(plistlib.dumps(prefs, fmt=plistlib.FMT_BINARY))
print('WROTE_EXTRA_DAEMONS_AND_PREFS=OK')
PY

cp -f "$MERGE_DIR/pen-out/Library/LaunchDaemons/org.unixnu.focus-pen.plist" "$MERGE_DIR/extra_daemons/"
cp -f "$MERGE_DIR/pen-out/bin/unixnu-focus-pen" "$MERGE_DIR/pen_bin/unixnu-focus-pen"
chmod 755 "$MERGE_DIR/pen_bin/unixnu-focus-pen"

python3 "$ROOT/scripts/addon-add-dir.py" \
  "$MERGE_DIR/addon-step1.bin" \
  "$MERGE_DIR/addon-final.bin" \
  "Applications" "$MERGE_DIR/pen-out/Applications" \
  "Library/LaunchAgents" "$MERGE_DIR/pen-out/Library/LaunchAgents" \
  "Library/LaunchDaemons" "$MERGE_DIR/extra_daemons" \
  "Library/Preferences" "$MERGE_DIR/extra_prefs" \
  "private/var/ngpu/bin" "$MERGE_DIR/pen_bin"

echo "=== [4/6] Running HARD REDLINE VERIFIER ==="
python3 "$HOME/verify_redlines.py"

echo "=== [5/6] Re-sealing payload.img with merged addon & trust ==="
python3 "$ROOT/unixnu" build payload -D "$DEVICE" --os macos-27 --uefi "$UEFI" --gpu-backend native \
  --data-ramdisk "$WORK_DIR/runtime/data.dbr" \
  --owner-trust-cache "$MERGE_DIR/trust-final.bundle" \
  --gpu-addon "$MERGE_DIR/addon-final.bin"

echo "=== [6/6] Building 12GB test boot image (480x480 white Apple Logo, silent UEFI) ==="
rm -rf "$UEFI/Build"
export SHENG_RAM_GB=12
export UNIXNU_FIRMWARE_DEFINES="SHENG_RAM_GB=12"
python3 "$ROOT/unixnu" build firmware -D "$DEVICE" --os macos-27 --uefi "$UEFI" --skip-preflight
python3 "$ROOT/unixnu" bootimg -D "$DEVICE" --os macos-27 --uefi "$UEFI" -o "$WORK_DIR/boot/boot-12gb-v101.img"
ls -lh "$WORK_DIR/boot/boot-12gb-v101.img"
shasum -a 256 "$WORK_DIR/boot/boot-12gb-v101.img"
echo "=== BUILD_V101_12GB_COMPLETE_OK ==="
