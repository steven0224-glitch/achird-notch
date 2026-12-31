#!/bin/bash
# Usage: scripts/install.sh [--adhoc] [--no-launch] [--stage-only]
# Builds achird notch from source, signs it and installs it to ~/Applications.
# 소스에서 빌드해 서명하고 ~/Applications/achird notch.app 에 설치한 뒤 연다.
#   --adhoc       sign without a certificate / 인증서 없이 서명
#   --no-launch   install but do not open / 설치만 하고 열지 않음
#   --stage-only  build the app bundle but do not install / 앱만 만들고 설치하지 않음
set -euo pipefail

ADHOC=0 LAUNCH=1 STAGE_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --adhoc) ADHOC=1 ;;
    --no-launch) LAUNCH=0 ;;
    --stage-only) STAGE_ONLY=1 ;;
    *) sed -n '2,7s/^# //p' "$0" >&2; exit 64 ;;
  esac
done

KO=0
case "$(defaults read -g AppleLanguages 2>/dev/null | tr -d '() \n"')" in ko*) KO=1 ;; esac
say() { if [ "$KO" -eq 1 ]; then echo "$1"; else echo "$2"; fi; }
fail() { say "$1" "$2" >&2; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# 1. 필요한 것 확인
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || fail "macOS 15 이상이 필요합니다." "macOS 15 or later is required."

# 명령줄 도구만으로는 SwiftUI 매크로와 xcstringstool 이 없어 빌드되지 않는다. 고른 것이 명령줄 도구면 설치된 Xcode 를 찾아 쓴다.
if [ -z "${DEVELOPER_DIR:-}" ] && ! xcode-select -p 2>/dev/null | grep "\.app/" >/dev/null; then
  for app in /Applications/Xcode*.app; do
    if [ -d "$app/Contents/Developer" ]; then export DEVELOPER_DIR="$app/Contents/Developer"; fi
  done
  [ -n "${DEVELOPER_DIR:-}" ] || fail \
    "Xcode 가 필요합니다(명령줄 도구만으로는 빌드되지 않습니다). App Store 에서 Xcode 를 설치해 한 번 연 뒤 다시 실행하세요." \
    "Xcode is required (the Command Line Tools alone cannot build this app). Install Xcode from the App Store, open it once, then run this again."
fi
XCODE="$(xcodebuild -version 2>/dev/null | sed -n 's/^Xcode \([0-9]*\).*/\1/p')" || true
[ -n "$XCODE" ] || fail \
  "Xcode 를 쓸 수 없습니다. Xcode 를 한 번 열어 약관에 동의하고 추가 구성 요소를 설치한 뒤 다시 실행하세요." \
  "Xcode is not ready. Open Xcode once, accept its license and let it install its components, then run this again."
[ "$XCODE" -ge 26 ] || fail "Xcode 26 이상이 필요합니다(지금 $XCODE)." "Xcode 26 or later is required (found $XCODE)."

# 2. 빌드
say "빌드하는 중입니다. 처음에는 몇 분 걸립니다." "Building. The first build takes a few minutes."
swift build -c release
BIN="$(swift build -c release --show-bin-path)/AchirdNotch"
MEDIA="Resources/MediaRemoteAdapter"
if [ ! -s "$MEDIA/mediaremote-adapter.pl" ] || [ ! -s "$MEDIA/MediaRemoteAdapter.framework/MediaRemoteAdapter" ]; then
  scripts/build-adapter.sh
fi

# 3. 앱 묶기. 만들 때마다 새 폴더를 써서 지울 것이 없다.
STAGE_DIR="$ROOT/.build/bundle-$(date +%m%d-%H%M%S)"
STAGE="$STAGE_DIR/achird notch.app"
RES="$STAGE/Contents/Resources"
mkdir -p "$STAGE/Contents/MacOS" "$RES/ko.lproj"
cp "$BIN" "$STAGE/Contents/MacOS/AchirdNotch"
cp Resources/Info.plist "$STAGE/Contents/Info.plist"
# AppIcon.icns·Assets.car 는 Resources/AppIcon.icon 에서 만든다. 아이콘을 고치면 다시 만들어 함께 커밋한다:
# xcrun actool Resources/AppIcon.icon --compile Resources --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon --output-partial-info-plist /dev/null
cp Resources/AppIcon.icns Resources/Assets.car Resources/MenuBarIconTemplate.svg LICENSE THIRD_PARTY.md "$RES/"
cp -R mod "$RES/"
cp -R "$MEDIA/." "$RES/"
# 문구의 키가 한국어라 한국어 표는 비어 있다. 그래도 두 파일이 다 있어야 한국어 맥에서 영어로 나오지 않는다.
for table in Localizable InfoPlist; do
  xcrun xcstringstool compile "Resources/$table.xcstrings" --output-directory "$RES"
done
: > "$RES/ko.lproj/Localizable.strings"
plutil -create xml1 "$RES/ko.lproj/Localizable.stringsdict"

cp -R Resources/Face "$RES/"

# 4. 서명. 인증서로 서명하면 다시 설치해도 권한과 Keychain 허용이 남는다.
IDENTITY="-"
if [ "$ADHOC" -eq 0 ]; then
  CERT="$(security find-identity -v -p codesigning | awk '/Apple Development/ && !found { print $2; found = 1 }')"
  IDENTITY="${CERT:--}"
fi
codesign --force --deep -s "$IDENTITY" "$STAGE"
codesign --verify --deep --strict "$STAGE"
if [ "$IDENTITY" = "-" ]; then
  say "인증서 없이 서명했습니다. 새 버전을 설치할 때마다 권한을 다시 허용해야 할 수 있습니다. Xcode 설정 > Accounts 에 Apple ID(무료)로 로그인하고 Manage Certificates 에서 Apple Development 인증서를 만들면 유지됩니다." \
      "Signed without a certificate. You may have to allow permissions again after each update. To keep them, sign in with a free Apple ID in Xcode Settings > Accounts and create an Apple Development certificate under Manage Certificates."
fi
if [ "$STAGE_ONLY" -eq 1 ]; then echo "$STAGE"; exit 0; fi

# 5. 바꿔 넣기. 앞의 앱이 끝날 때까지 기다린다(10초가 지나면 강제로 끝낸다). 앞의 앱은 휴지통으로 간다.
DEST="$HOME/Applications/achird notch.app"
pkill -x AchirdNotch 2>/dev/null || true
for _ in $(seq 50); do pgrep -x AchirdNotch >/dev/null || break; sleep 0.2; done
pkill -9 -x AchirdNotch 2>/dev/null || true
mkdir -p "$HOME/Applications"
if [ -e "$DEST" ]; then /usr/bin/trash "$DEST"; fi
mv "$STAGE" "$DEST"
rmdir "$STAGE_DIR"

if [ "$LAUNCH" -eq 1 ]; then open "$DEST"; fi
say "설치했습니다: $DEST" "Installed: $DEST"
