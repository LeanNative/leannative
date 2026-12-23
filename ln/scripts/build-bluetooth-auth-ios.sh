#!/usr/bin/env bash
# Build (and optionally UI-test on a throwaway iOS Simulator) ln/Examples/bluetooth-auth/
# with ZERO Swift, WITHOUT libLean.a or LN.Meta.UiSchema, and WITH CoreBluetooth + LocalAuthentication.
#
# Usage:
#   bash ln/scripts/build-bluetooth-auth-ios.sh           # build-for-testing + check-no-swift + check-frameworks
#   bash ln/scripts/build-bluetooth-auth-ios.sh --test    # also boot throwaway simulator, run XCTest, and clean up
set -euo pipefail

RUN_TESTS=0
for arg in "$@"; do
  case "$arg" in
    --test) RUN_TESTS=1 ;;
    *) echo "usage: $0 [--test]" >&2; exit 2 ;;
  esac
done

LN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPO_ROOT="$(cd "$LN_ROOT/.." && pwd)"
APP_DIR="$LN_ROOT/Examples/bluetooth-auth"
OUT="$APP_DIR/build"
mkdir -p "$OUT/lean-c" "$OUT/DerivedData"

cd "$LN_ROOT"
echo "build-bluetooth-auth-ios: building LN.Render.CAbiBluetoothAuth and lntool..."
LEAN_NUM_THREADS="${LEAN_NUM_THREADS:-6}" lake build --wfail LN.Render.CAbiBluetoothAuth lntool

SYSROOT="$(lake env lean --print-prefix)"
ln -sfn "$SYSROOT/include" "$OUT/lean-include"

RT_STAMP="$SYSROOT|iossim-arm64"
if [ ! -f "$OUT/runtime/iossim-arm64/libleanrt.a" ] || [ "$(cat "$OUT/runtime/.stamp" 2>/dev/null || true)" != "$RT_STAMP" ]; then
  rm -rf "$OUT/runtime"
  echo "build-bluetooth-auth-ios: retargeting arm64 runtime archives via lntool runtime make..."
  lake exe lntool runtime make --arm64 "$SYSROOT" --out "$OUT/runtime"
  printf '%s\n' "$RT_STAMP" > "$OUT/runtime/.stamp"
fi

# Exact runtime C closure of LN.Render.CAbiBluetoothAuth (ZERO LN.Meta.UiSchema, ZERO libLean.a)
MODS=(
  LN/Core/Codec
  LN/Core/Schema
  LN/Core/Tree
  LN/Core/Check
  LN/Core/Wire
  LN/Core/Sat
  LN/Core/Cmd
  LN/Core/Rt
  LN/Core/RtProofs
  LN/Core/Cap
  LN/Core/Worker
  LN/UI/Types
  LN/UI
  LN/Host/Mem
  LN/Test/Gen
  LN/Test/Case
  LN/Test/Journey
  Examples/Simple
  Examples/BluetoothAuth
  LN/Render/Patch
  LN/Render/Diff
  LN/Render/Wire
  LN/Render/CAbi
  LN/Render/CAbiBluetoothAuth
)

KEEP_LIST=""
for m in "${MODS[@]}"; do
  src="$LN_ROOT/.lake/build/ir/$m.c"
  [ -f "$src" ] || { echo "build-bluetooth-auth-ios: missing C file $src" >&2; exit 1; }
  base="${m//\//_}.c"
  dst="$OUT/lean-c/$base"
  cmp -s "$src" "$dst" 2>/dev/null || cp "$src" "$dst"
  KEEP_LIST="$KEEP_LIST $base "
done
for existing in "$OUT/lean-c/"*.c; do
  [ -e "$existing" ] || continue
  b="$(basename "$existing")"
  case "$KEEP_LIST" in
    *" $b "*) ;;
    *) rm -f "$existing" ;;
  esac
done

XCODEGEN="$(command -v xcodegen || true)"
if [ -z "$XCODEGEN" ] && [ -x "$REPO_ROOT/framework/native/ci/install-xcodegen" ]; then
  XCODEGEN="$("$REPO_ROOT/framework/native/ci/install-xcodegen")"
fi
[ -n "$XCODEGEN" ] || { echo "build-bluetooth-auth-ios: xcodegen not found" >&2; exit 1; }

echo "build-bluetooth-auth-ios: generating Xcode project into $OUT/BluetoothAuth.xcodeproj..."
"$XCODEGEN" generate --quiet --spec "$APP_DIR/project.yml" --project-root "$APP_DIR" --project "$OUT"

BUILD_LOG="$OUT/xcodebuild-iossim.log"
echo "build-bluetooth-auth-ios: xcodebuild build-for-testing (log: $BUILD_LOG)..."
if ! xcodebuild -project "$OUT/BluetoothAuth.xcodeproj" -scheme BluetoothAuth -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$OUT/DerivedData" \
    build-for-testing > "$BUILD_LOG" 2>&1; then
  tail -60 "$BUILD_LOG" >&2
  exit 1
fi

APP_BUNDLE="$OUT/DerivedData/Build/Products/Debug-iphonesimulator/BluetoothAuth.app"
[ -d "$APP_BUNDLE" ] || { echo "build-bluetooth-auth-ios: missing $APP_BUNDLE" >&2; exit 1; }

if nm "$APP_BUNDLE/BluetoothAuth" 2>/dev/null | grep -E 'UiSchema|Lean_Elab'; then
  echo "build-bluetooth-auth-ios: BluetoothAuth binary contains UiSchema or Lean.Elab symbols!" >&2
  exit 1
fi
(cd "$REPO_ROOT" && framework/native/ci/check-no-swift "$BUILD_LOG" "$APP_BUNDLE")
(cd "$REPO_ROOT" && framework/native/ci/check-frameworks --links CoreBluetooth --links LocalAuthentication "$APP_BUNDLE")

if [ "$RUN_TESTS" = 1 ]; then
  RUNTIME="$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
rts = [r for r in json.load(sys.stdin)["runtimes"] if r.get("isAvailable") and "iOS" in r.get("name", "")]
rts.sort(key=lambda r: r["version"])
print(rts[-1]["identifier"] if rts else "")
')"
  [ -n "$RUNTIME" ] || { echo "build-bluetooth-auth-ios: no available iOS Simulator runtime found" >&2; exit 1; }
  DEVTYPE="$(xcrun simctl list devicetypes -j | python3 -c '
import json, sys
dts = [d for d in json.load(sys.stdin)["devicetypes"] if "iPhone" in d.get("name", "")]
for pref in ("iPhone 16 Pro", "iPhone 16", "iPhone 17 Pro", "iPhone 17", "iPhone 15"):
    for d in dts:
        if d["name"] == pref:
            print(d["identifier"]); sys.exit(0)
print(dts[-1]["identifier"] if dts else "")
')"
  [ -n "$DEVTYPE" ] || { echo "build-bluetooth-auth-ios: no iPhone device type found" >&2; exit 1; }

  UDID="$(xcrun simctl create "ln-btauth-throwaway-$$" "$DEVTYPE" "$RUNTIME")"
  cleanup_sim() {
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
    xcrun simctl delete "$UDID" >/dev/null 2>&1 || true
  }
  trap cleanup_sim EXIT

  echo "build-bluetooth-auth-ios: booting throwaway simulator $UDID ($DEVTYPE / $RUNTIME)..."
  xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
  xcrun simctl bootstatus "$UDID" -b

  TEST_LOG="$OUT/xcodebuild-uitest.log"
  echo "build-bluetooth-auth-ios: running BluetoothAuthUITests on $UDID..."
  if ! xcodebuild -project "$OUT/BluetoothAuth.xcodeproj" -scheme BluetoothAuth -configuration Debug \
      -destination "platform=iOS Simulator,id=$UDID" -derivedDataPath "$OUT/DerivedData" \
      test-without-building > "$TEST_LOG" 2>&1; then
    tail -80 "$TEST_LOG" >&2
    exit 1
  fi
  grep -E 'Test Case .* (passed|failed)|TEST SUCCEEDED|TEST FAILED' "$TEST_LOG" || true
  echo "build-bluetooth-auth-ios: UI tests passed; deleting throwaway simulator $UDID..."
fi
