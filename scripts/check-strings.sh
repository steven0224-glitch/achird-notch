#!/bin/bash
# Usage: scripts/check-strings.sh
# 화면 문구는 한국어가 키이고 영어는 Resources/Localizable.xcstrings에 있다.
# 컴파일러로 코드의 문구를 뽑아, 영어가 없는 것·더는 쓰지 않는 것·번역할 수 없게 적힌 것을 알린다. 문제가 있으면 1 로 끝난다.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=".build/strings"
mkdir -p "$OUT/core" "$OUT/app"
FLAGS=(-swift-version 6 -sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macosx15.0" -parse-as-library -wmo -Onone -c -suppress-warnings -emit-localized-strings)
xcrun swiftc "${FLAGS[@]}" -module-name AchirdCore -emit-module -emit-module-path "$OUT/AchirdCore.swiftmodule" \
  -emit-localized-strings-path "$OUT/core" -o "$OUT/core.o" $(find Sources/AchirdCore -name '*.swift')
xcrun swiftc "${FLAGS[@]}" -module-name AchirdNotch -I "$OUT" \
  -emit-localized-strings-path "$OUT/app" -o "$OUT/app.o" $(find Sources/AchirdNotch -name '*.swift')
check() { /usr/bin/python3 - "$1" "$2" <<'PY'
import glob, json, os, re, sys
hangul = re.compile("[가-힣]")
used = {}
for path in glob.glob(sys.argv[1] + "/*/*.stringsdata"):
    data = json.load(open(path))
    if not os.path.exists(data["source"]): continue   # 지운 소스가 남긴 결과
    for entries in data["tables"].values():
        for e in entries:
            if hangul.search(e["key"]) or re.fullmatch(r"[a-z]+\.[a-zA-Z.]+", e["key"]):
                used.setdefault(e["key"], f'{data["source"]}:{e["location"]["startingLine"]}')
catalog = json.load(open(sys.argv[2]))["strings"]
same = {"가A", "init(coder:) 는 쓰지 않는다"}  # 글자 높이를 구하는 표본과 보이지 않는 문구
missing = [k for k in used if k not in catalog and k not in same]
unused = [k for k in catalog if k not in used]
for k in missing: print(f"영어 없음: {used[k]}: {k!r}")
for k in unused: print(f"쓰지 않음: {k!r}")
print(f"{sys.argv[2]}: 문구 {len(used)}개, 영어 없음 {len(missing)}개, 쓰지 않음 {len(unused)}개")
sys.exit(bool(missing or unused))
PY
}
FAILED=0
check "$OUT" Resources/Localizable.xcstrings || FAILED=1

exit "$FAILED"
