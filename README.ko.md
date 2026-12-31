# achird notch

[English](README.md) · **한국어**

AI 코딩 도구와 함께 일하는 사람을 위한 macOS 노치 앱입니다. Claude Code, Codex, Antigravity의 승인 요청과 질문에 노치에서 답하고 요금제 한도를 확인합니다. 최근 ChatGPT·Gemini 채팅도 다시 엽니다. 음악, 파일 선반, 클립보드 기록, 시스템 상태, 배터리, 날씨도 노치에서 봅니다.

![승인 요청, Claude Code 세션, ChatGPT 채팅, 시스템·저장공간, 배터리, 날씨 카드](.github/images/cards-ko.webp)

## 설치

1. [최신 릴리스](https://github.com/steven0224-glitch/achird-notch/releases/latest)에서 **achird-notch-0.2.0.dmg**를 받아 엽니다.
2. **achird notch**를 **Applications**로 끌어 넣고 응용 프로그램 폴더에서 엽니다. 처음에는 macOS가 막습니다. **완료**를 누르세요.
3. **시스템 설정 > 개인정보 보호 및 보안**을 열고 아래쪽 **보안**에서 achird notch 옆의 **그래도 열기**를 누릅니다. Mac 암호로 확인합니다.

막히는 까닭은 무료 앱이라 Apple 공증을 받지 않았기 때문입니다. 공증에는 유료 개발자 계정이 필요합니다. 버전마다 한 번만 묻습니다. 내려받은 앱이 미덥지 않으면 [직접 빌드](#소스에서-빌드)할 수 있습니다.

Apple Silicon 맥과 macOS 15 이상이 필요합니다. 유리 바탕은 macOS 26부터 나옵니다.

처음 열면 노치가 스스로 펼쳐져 다섯 단계로 쓰는 법을 안내합니다. 건너뛰어도 되고, 메뉴 막대 아이콘의 **사용법 둘러보기**로 다시 볼 수 있습니다.

노치가 있는 MacBook, macOS 27.3, Xcode 27.3에서 만들고 시험했습니다. 다른 조합은 시험하지 못했습니다.

### 업데이트

앱을 종료하고 새 버전을 받아 응용 프로그램 폴더의 앱을 바꿉니다. 설정과 권한은 남습니다.

## AI 연결

노치에 띄울 AI는 **설정 > AI 연결**에서 고릅니다. 세션 목록은 바로 보입니다. 승인까지 노치에서 하려면 각 AI의 설정 화면에서 훅을 설치합니다. 앱은 무엇을 쓸지 먼저 보여 주고, 백업을 만들고, 자기 항목만 고칩니다.

| AI | 보이는 것 | 노치에서 승인하려면 |
| --- | --- | --- |
| Claude Code | 세션, 작업, 질문, 마지막 답 | `~/.claude/settings.json`에 훅 설치 |
| Codex(ChatGPT 앱과 터미널) | 세션, 모델, 대화창, 요금제 한도 | `~/.codex/hooks.json`에 훅 하나 설치 후 Codex에서 허용 |
| Antigravity | 세션, 요금제 한도 | `~/.gemini/config/hooks.json`에 훅 설치, 도구는 직접 고름 |

Claude의 요금제 한도와 대화창 사용량, 짧은 답장에는 앱에 들어 있는 `achird-bridge` mod도 필요합니다. 설치 명령 두 줄이 **설정 > Claude Code**에 나옵니다.

Codex와 Antigravity 페이지의 ChatGPT·Gemini 탭에는 그 앱에서 나눈 최근 채팅이 나옵니다. 누르면 앱에서 그 대화가 열립니다. **설정 > AI 연결**에서 고르면 ChatGPT, Claude, Gemini 웹사이트를 노치 안에 띄울 수도 있습니다. 로그인은 그 화면에서 직접 하며, Google은 로그인을 막을 수 있습니다.

## 기능

- **라이브 액티비티**: 작업 끝남, 음악, 충전, 이어폰, 타이머, 한 시간 안의 비 소식이 접힌 노치 옆에 잠깐 보입니다.
- **위성**: 노치 옆 작은 원이 AI마다 상태를 보여 줍니다. 포인터를 올리면 세션과 한도가, 오른쪽 클릭하면 숨기기가 나옵니다.
- **선반**: 파일, 사진, 메일 첨부를 노치에 놓아 두었다가 나중에 끌어 냅니다. 오른쪽 클릭으로 이미지 형식을 바꾸고 PDF를 합칩니다.
- **클립보드 기록**: 디스크에 암호화해 저장하며 검색, 고정, 이미지 글자 추출이 됩니다.
- **음악**: Apple Music, Spotify, YouTube Music(Pear), 브라우저 등의 재생을 보이고 재생에 맞춘 가사가 나옵니다. 보일 앱은 **설정 > 음악**에서 고릅니다. 앱별 볼륨, 이퀄라이저, 공간 효과는 **설정 > 오디오**에서 켭니다(처음에는 꺼짐).
- **시스템·저장공간** 카드. 저장공간 정리는 휴지통으로 옮기기만 합니다.
- **배터리**는 12시간 그래프와 쓰는 전력, 최대 용량을, **날씨**는 시간별·5일 예보를 보입니다.

| 단축키 | 동작 |
| --- | --- |
| ⌃⌥N | 노치 펼치기·접기. ← →로 넘기고 Esc로 접음 |
| ⌃⌥V | 클립보드 선택 창 |
| ⌃⌥O | 화면 영역의 글자 복사 |

앱은 맥의 언어를 따릅니다. 한국어면 한국어로, 그 밖에는 영어로 나옵니다. 따로 고르려면 **시스템 설정 > 일반 > 언어 및 지역 > 응용 프로그램**을 쓰세요.

**내 얼굴 인식 테스트** 창도 있습니다. 이 맥 안에서 얼굴을 비교해 보는 실험이며 창을 닫으면 지워집니다. Mac 잠금을 해제하지 않고, 사진으로도 통과할 수 있습니다.

## 권한

꼭 필요한 권한은 없습니다. 기능을 처음 쓸 때 묻고, 거부하면 그 기능만 동작하지 않습니다.

| 권한 | 쓰는 곳 |
| --- | --- |
| 위치 | 지금 있는 곳의 날씨. 도시를 골라도 됩니다 |
| 손쉬운 사용 (macOS 27.3부터 "시스템 및 앱 보호 기능 오버라이드") | 클립보드 항목을 고른 뒤 바로 붙여넣기, 텍스트 스니펫 |
| 입력 모니터링 | 텍스트 스니펫 |
| 화면 및 시스템 오디오 녹음 | ⌃⌥O 글자 추출, 앱별 볼륨과 이퀄라이저 |
| 전체 디스크 접근 (선택) | 저장공간 카드에서 종류를 빠짐없이 나눠 보기 |
| 카메라 | 얼굴 인식 테스트 |
| 데스크탑·다운로드 폴더 | 새 캡처를 선반에 담기, 다운로드 알림(처음에는 꺼짐) |

## 개인정보

분석 도구, 오류 보고, 계정이 없습니다. 앱이 요청을 보내는 곳은 다음뿐입니다.

- 날씨: **Open-Meteo**에 소수 둘째 자리까지의 좌표나 도시 이름을 보냅니다.
- 가사: **LRCLIB**, 일부 곡은 **NetEase Cloud Music**과 **YouTube**에 재생 중인 곡의 제목, 아티스트, 앨범, 길이를 보냅니다. **설정 > 음악**에서 끕니다.
- 앨범 그림: YouTube와 Google 이미지 서버.
- 웹 채팅을 고른 때만: **chatgpt.com, claude.ai, gemini.google.com**과 그 화면이 부르는 사이트. 앱은 화면 내용이나 쿠키를 읽지 않습니다.
- AI 훅과 Pear 음악 플레이어: 이 맥 안(`127.0.0.1`).

Gemini 한도는 Antigravity CLI가 자체 로그인으로 Google에 물어 가져옵니다. 앱은 `~/.codex/auth.json` 같은 로그인 파일을 읽지 않습니다.

ChatGPT·Gemini 탭은 두 앱이 이 맥에 남긴 채팅 목록에서 제목과 시각만 읽고 대화 내용은 읽지 않습니다. Gemini 제목은 Gemini 앱의 옆줄에 보이는 것을 손쉬운 사용으로 읽습니다.

데이터는 `~/Library/Application Support/achird notch`, `~/Library/Logs/achird notch`, `~/Library/Caches/achird notch`에 있습니다. 클립보드 기록은 Keychain에 둔 키로 암호화합니다. 선반 목록은 암호화하지 않은 JSON입니다.

## 제거

1. **설정 > Claude Code·Antigravity·Codex**의 **제거…**로 훅을 지웁니다.
2. 메뉴 막대 아이콘에서 종료하고 응용 프로그램 폴더의 achird notch를 휴지통으로 옮깁니다.
3. 데이터까지 지우려면 위의 세 폴더를 휴지통으로 옮기고 다음을 실행합니다.

```sh
defaults delete local.achird.notch
security delete-generic-password -s local.achird.notch -a clipboard-key
tccutil reset All local.achird.notch
```

## 소스에서 빌드

App Store의 Xcode 26 이상이 필요합니다. 설치가 끝나도록 한 번 열어 주세요. 명령줄 도구만으로는 빌드되지 않습니다.

```sh
git clone https://github.com/steven0224-glitch/achird-notch.git
cd achird-notch
scripts/install.sh
```

스크립트가 앱을 빌드하고 이 맥에서 서명해 `~/Applications/achird notch.app`에 넣은 뒤 엽니다. 직접 빌드한 앱은 macOS가 막지 않습니다. 업데이트하려면 `git pull` 뒤 스크립트를 다시 실행합니다. 이전 버전은 휴지통으로 갑니다.

macOS는 권한을 앱 서명에 묶어 기억합니다. Xcode에 Apple Development 인증서가 있으면 스크립트가 그것으로 서명하고 권한이 남습니다. 인증서가 없으면 빌드할 때마다 권한을 다시 물을 수 있습니다. 인증서를 만들려면 **Xcode > Settings > Accounts**에 무료 Apple ID로 로그인하고 **Manage Certificates**에서 **Apple Development**를 더합니다. 내려받은 앱과 직접 빌드한 앱을 서로 바꿔도 서명이 달라져 권한을 다시 묻습니다.

## 개발

```sh
swift build
swift test
scripts/check-strings.sh       # 영어 번역이 빠진 문구 찾기
scripts/install.sh --stage-only  # 설치하지 않고 앱만 만들기
```

로직과 시험은 `AchirdCore`, 화면은 `AchirdNotch`에 있습니다. 소스의 한국어 문구가 번역 키이고, 영어는 `Resources/Localizable.xcstrings`에 있습니다.

## 라이선스

[GNU AGPL-3.0](LICENSE). boringNotch, Sapphire, Atoll, Glance, CodeIsland, NotchDrop에서 가져온 코드와 uiarc에서 옮긴 화면 요소가 들어 있습니다. 무엇을 어디서 어떤 라이선스로 가져왔는지는 [THIRD_PARTY.md](THIRD_PARTY.md)에 있습니다.

achird notch는 독립 프로젝트입니다. Anthropic, OpenAI, Google, Apple과 제휴하거나 이들의 보증을 받지 않았습니다. Claude, ChatGPT, Codex, Gemini의 이름과 표시는 각 소유자의 상표이며, 함께 동작하는 서비스를 가리키는 데만 씁니다.
