#!/bin/zsh
# SüpürMac (Türkçe) ve SupurMac (İngilizce) paketlerini build/ altına üretir.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/SupurMac"

mkdir -p build
if [[ ! -f build/AppIcon.icns || Tools/make_icon.swift -nt build/AppIcon.icns ]]; then
  ICONSET=build/AppIcon.iconset
  rm -rf "$ICONSET"; mkdir -p "$ICONSET"
  swift Tools/make_icon.swift build/icon_1024.png
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon_1024.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s*2)); sips -z $d $d build/icon_1024.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o build/AppIcon.icns
fi

make_app() {  # $1 görünen ad, $2 paket kimliği, $3 dil
  local APP="build/$1.app"
  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$BIN" "$APP/Contents/MacOS/SupurMac"
  sed -e "s#__NAME__#$1#g" -e "s#__BUNDLE_ID__#$2#g" -e "s#__LANG__#$3#g" Info.template.plist > "$APP/Contents/Info.plist"
  cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  codesign --force --sign - "$APP"
  echo "Hazır: $PWD/$APP"
}
make_app "SüpürMac" "local.supurmac.tr" "tr"
make_app "SupurMac" "local.supurmac.en" "en"
