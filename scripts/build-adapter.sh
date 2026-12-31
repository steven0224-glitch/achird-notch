#!/bin/bash
# Usage: scripts/build-adapter.sh
# ungive/mediaremote-adapter v0.7.7 (BSD-3) 을 소스에서 빌드해 Resources/MediaRemoteAdapter/ 에 둔다.
#   mediaremote-adapter.pl, MediaRemoteAdapter.framework, LICENSE, VERSION
# 이 폴더는 git 에 안 올라가고 scripts/install.sh 가 앱 Resources 로 복사한다. 남의 바이너리는 쓰지 않는다.
#
# README 의 절차는 cmake 를 쓰지만 따로 설치하지 않아도 되게 했다. 같은 소스·같은 플래그(CMakeLists.txt)로 clang 을 직접 부른다:
#   -fobjc-arc -fvisibility=default, universal(arm64 + x86_64), Foundation·AppKit·UniformTypeIdentifiers 링크,
#   프레임워크 번들 배치(Versions/A + Current 링크)와 ad-hoc 서명.
set -euo pipefail

TAG="v0.7.7"
REPO="https://github.com/ungive/mediaremote-adapter"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Resources/MediaRemoteAdapter"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/mra-build.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$TAG" "$REPO" "$WORK/src"
COMMIT="$(git -C "$WORK/src" rev-parse HEAD)"
SRC="$WORK/src"

# CMakeLists.txt 의 ADAPTER_SOURCES 를 그대로 읽는다(목록이 바뀌어도 따라가도록).
SOURCES=()
while IFS= read -r f; do SOURCES+=("$SRC/$f"); done < <(grep -oE 'src/[A-Za-z_/]+\.m' "$SRC/CMakeLists.txt" | grep -v '^src/test/')

FW="$WORK/MediaRemoteAdapter.framework"
mkdir -p "$FW/Versions/A/Resources"
xcrun clang -dynamiclib -fobjc-arc -fvisibility=default -mmacosx-version-min=15.0 \
  -arch arm64 -arch x86_64 -I "$SRC/include" -I "$SRC/src" \
  -install_name "@rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter" \
  -framework Foundation -framework AppKit -framework UniformTypeIdentifiers -framework CoreFoundation -framework ImageIO \
  "${SOURCES[@]}" -o "$FW/Versions/A/MediaRemoteAdapter"

cat > "$FW/Versions/A/Resources/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple Computer//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>English</string>
	<key>CFBundleExecutable</key><string>MediaRemoteAdapter</string>
	<key>CFBundleIdentifier</key><string>com.vandenbe.MediaRemoteAdapter</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>MediaRemoteAdapter</string>
	<key>CFBundlePackageType</key><string>FMWK</string>
	<key>CFBundleVersion</key><string>0.1.0</string>
	<key>CFBundleShortVersionString</key><string>0.1</string>
</dict>
</plist>
PLIST
ln -s A "$FW/Versions/Current"
ln -s Versions/Current/MediaRemoteAdapter "$FW/MediaRemoteAdapter"
ln -s Versions/Current/Resources "$FW/Resources"
codesign --force --deep --sign - "$FW"

rm -rf "$OUT"
mkdir -p "$OUT"
cp "$SRC/bin/mediaremote-adapter.pl" "$OUT/mediaremote-adapter.pl"
cp "$SRC/LICENSE" "$OUT/LICENSE-mediaremote-adapter"
ditto "$FW" "$OUT/MediaRemoteAdapter.framework"
echo "$TAG $COMMIT" > "$OUT/VERSION"

echo "빌드 완료: $OUT ($TAG ${COMMIT:0:7})"
