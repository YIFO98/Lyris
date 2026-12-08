#!/usr/bin/env bash
# Builds Lyris.app from the Swift package.
#
#   scripts/build-app.sh            build .build/Lyris.app
#   scripts/build-app.sh --install  also copy it to /Applications and open it
#   scripts/build-app.sh --zip      also write .build/Lyris.zip, built for
#                                   both Apple Silicon and Intel (for sharing)
#
# Signing: set LYRIS_SIGN_IDENTITY, or the first "Apple Development" or
# "Developer ID Application" identity in the keychain is used. Without one
# the app is signed ad hoc, and macOS asks again for the Spotify
# automation permission after every rebuild.
set -euo pipefail

cd "$(dirname "$0")/.."
INSTALL=0
ZIP=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    --zip) ZIP=1 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

if [[ "$(uname)" != "Darwin" ]]; then
  echo "Lyris.app 只能在 macOS 上打包。" >&2
  exit 1
fi

APP=".build/Lyris.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ "$ZIP" == 1 ]]; then
  # A package for other people: one app that runs on Apple Silicon and Intel.
  SLICES=()
  for ARCH in arm64 x86_64; do
    echo "› 编译（release，${ARCH}）"
    swift build -c release --arch "$ARCH" --product Lyris
    SLICES+=("$(swift build -c release --arch "$ARCH" --show-bin-path)/Lyris")
  done
  lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/Lyris"
else
  echo "› 编译（release）"
  swift build -c release --product Lyris
  BIN_DIR="$(swift build -c release --show-bin-path)"
  cp "$BIN_DIR/Lyris" "$APP/Contents/MacOS/Lyris"
fi
echo "› 架构：$(lipo -archs "$APP/Contents/MacOS/Lyris")"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
cp Packaging/Lyris.icns "$APP/Contents/Resources/Lyris.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

IDENTITY="${LYRIS_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -F'"' '/Apple Development|Developer ID Application/ { print $2; exit }')"
fi
if [[ -n "$IDENTITY" ]]; then
  echo "› 签名：$IDENTITY"
  codesign --force --options runtime --timestamp=none \
    --entitlements Packaging/Lyris.entitlements --sign "$IDENTITY" "$APP"
else
  echo "› 签名：临时签名（ad hoc）"
  codesign --force --entitlements Packaging/Lyris.entitlements --sign - "$APP"
fi
codesign --verify --strict "$APP"
echo "✓ $APP"

if [[ "$ZIP" == 1 ]]; then
  rm -f .build/Lyris.zip
  ditto -c -k --keepParent "$APP" .build/Lyris.zip
  echo "✓ .build/Lyris.zip"
fi

if [[ "$INSTALL" == 1 ]]; then
  pkill -x Lyris 2>/dev/null && sleep 1 || true
  rm -rf /Applications/Lyris.app
  ditto "$APP" /Applications/Lyris.app
  # 让访达和启动台重新读取图标，不必重启访达或程序坞。
  touch /Applications/Lyris.app
  LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  [[ -x "$LSREGISTER" ]] && "$LSREGISTER" -f /Applications/Lyris.app || true
  echo "✓ 已安装到 /Applications/Lyris.app"
  open /Applications/Lyris.app
fi
