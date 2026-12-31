# Third-party notices

achird notch as a whole is distributed under the [GNU AGPL-3.0](LICENSE). It contains code ported or adapted from the projects below, each under its own license. Parts taken from GPL-3.0 projects (boringNotch, Atoll) stay under GPL-3.0 and are combined with AGPL-3.0 code as section 13 of both licenses allows. Every entry names the source repository, commit, original path and what was used; the details are in Korean.

| Project | License | Used for |
| --- | --- | --- |
| [boringNotch](https://github.com/TheBoredTeam/boring.notch) | GPL-3.0 | Notch shape, music, shelf, settings window |
| [Sapphire](https://github.com/cshariq/Sapphire) | AGPL-3.0 | Audio DSP, sensors, clipboard, storage |
| [Atoll](https://github.com/Ebullioscopic/Atoll) | GPL-3.0 | Battery, weather, wing transitions |
| [Glance](https://github.com/jonnyoo/glance), [CodeIsland](https://github.com/wxtsky/CodeIsland), [NotchDrop](https://github.com/Lakr233/NotchDrop) | MIT | Interaction, agent sessions, shelf |
| [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) | BSD-3-Clause | Now Playing (built from source, not in this repository) |
| Face model (SFace) | Apache-2.0 | Face test, see `Resources/Face` |

외부에서 가져온 코드·바이너리 목록. 항목마다 원 저장소, 커밋/버전, 원경로, 라이선스를 적는다.

## 목록

### boringNotch (TheBoredTeam/boring.notch)
- 커밋 b7611bb, 라이선스 GPL-3.0.
- 펼친 음악 플레이어에서 현재 가사를 한 줄씩 표시하는 배치는 `boringNotch/components/Notch/NotchHomeView.swift`를 참고했다. 아키드의 가사 조회·시간 처리·본문 보기는 별도로 구현했다. 가사 데이터 제공자는 [LRCLIB](https://lrclib.net/docs)과 [NetEase Cloud Music](https://music.163.com/)이다.
- `boringNotch/components/Notch/NotchShape.swift` → `Sources/AchirdCore/Notch/NotchShapeGeometry.swift`: 위쪽 오목 모서리("귀")를 2차 곡선으로 그리는 경로 구조, 귀 반경 값(접힘 6·펼침 19, `sizing/matters.swift`).
- `boringNotch/ContentView.swift` → `Sources/AchirdNotch/Notch/NotchMorph.swift`: 열기 `spring(response: 0.42, dampingFraction: 0.8)`, 닫기 `spring(response: 0.45, dampingFraction: 1.0)` 와 상태 값에 애니메이션을 거는 방식.
- `boringNotch/ContentView.swift`(`computedChinWidth`), `sizing/matters.swift`(`openNotchSize`) → `Sources/AchirdCore/Notch/NotchLayout.swift`: 접힌 날개 폭 = 내용 + 몇 pt 여백 구성과 펼침 최대 너비 640. 좌우 비대칭·페이지별 맞춤은 새로 썼다.
- `boringNotch/extensions/PanGesture.swift` → `Sources/AchirdCore/Notch/PageStrip.swift`(끌기 문턱 4 pt), `Sources/AchirdCore/Notch/WheelPager.swift`(위상 없는 휠은 300 ms 조용하면 동작 끝). 제스처 축소 효과는 가져오지 않았다.
- `boringNotch/managers/BatteryActivityManager.swift` → `Sources/AchirdCore/Battery/BatteryMonitor.swift`, `BatteryInfo.swift`: `IOPSNotificationCreateRunLoopSource` 로 전원 변화를 받는 구조(컨텍스트 포인터로 객체 전달)와 IOPS 설명 사전에서 현재·최대 용량, `Is Charging`, 전원 상태(AC), 완충까지 시간을 읽는 키.
- `boringNotch/components/Live activities/BoringBattery.swift` → `Sources/AchirdNotch/Widgets/BatteryWidget.swift`: 충전 중 번개·전원 연결만 플러그 아이콘 규칙과 방전 중 20% 이하 빨강 / 충전 초록 색 규칙.
- `boringNotch/MediaControllers/YouTube Music Controller/YouTubeMusicNetworking.swift`, `YouTubeMusicAuthentication.swift`, `YouTubeMusicModels.swift` → `Sources/AchirdCore/Music/PearClient.swift`: Pear `api-server` 인증(`POST /auth/<client>` → `accessToken`), `Authorization: Bearer` 헤더, `/api/v1` 명령 경로(play·pause·toggle-play·next·previous·`seek-to {"seconds"}`), 상태 코드 검사, 캐시 끈 짧은 타임아웃, 진행 중인 인증을 한 번만 돌리는 구조. WebSocket·좋아요·볼륨·셔플은 가져오지 않았다.
- `boringNotch/MediaControllers/YouTube Music Controller/YouTubeMusicController.swift` → `Sources/AchirdCore/Music/MusicCoordinator.swift`: 주기적으로 `/song` 을 읽어 상태를 바꾸고 401 이면 토큰을 버린 뒤 다시 인증하는 흐름, 명령 뒤 150 ms 후 다시 읽기.
- `boringNotch/MediaControllers/NowPlayingController.swift` → `Sources/AchirdCore/Music/NowPlayingAdapterClient.swift`: `/usr/bin/perl <mediaremote-adapter.pl> <MediaRemoteAdapter.framework> stream` 를 `Process` 로 실행하고 stdout 의 JSON 줄(`type`·`diff`·`payload`)을 읽어 title·artist·album·duration·elapsedTime·playing·playbackRate·bundleIdentifier(부모 번들 ID 우선)·artworkData(base64) 를 상태로 옮기는 구조. 셔플·반복·볼륨·좋아요는 가져오지 않았다.
- `boringNotch/components/Notch/NotchHomeView.swift`(`MusicSliderView`·`CustomSlider`), `boringNotch/managers/MusicManager.swift`(`estimatedPlaybackPosition`), `boringNotch/components/Music/MusicVisualizer.swift`(`AudioSpectrum`) → `Sources/AchirdNotch/Widgets/MusicWidget.swift`: 드래그 중 굵어지는 진행 막대와 놓을 때 한 번만 seek, 받은 경과 + 흐른 시간으로 위치 보간, 시간 표기, 막대 4개(폭 2·간격 2·높이 14, 0.3초마다 0.35…1.0) 오디오 표시. 막대는 CALayer 대신 SwiftUI 로 다시 썼다.
- `boringNotch/extensions/NSImage+Extensions.swift`(`averageColor`, `ensureMinimumBrightness`), `boringNotch/components/Notch/NotchHomeView.swift`(최소 밝기 0.6·0.8 사용처) → `Sources/AchirdCore/Music/ArtworkTint.swift`: 앨범아트 평균색, 세 채널 모두 0.03 미만이면 회색 0.5, HSB 밝기 0.5 미만이면 색상을 두고 0.5 로 올리는 규칙, 휘도 계수(0.2126/0.7152/0.0722)와 글자 0.6·막대 0.8 최소 밝기. 전체 픽셀 대신 32×32 로 줄여 평균, 투명 픽셀 제외, 이미 밝은 색을 어둡게 하지 않음, 1 에 막히면 흰색을 섞어 목표 휘도에 닿게 함은 새로 썼다.
- `boringNotch/components/Notch/NotchHomeView.swift`(`AlbumArtView`) → `Sources/AchirdNotch/Widgets/MusicWidget.swift`: 일시정지 앨범아트 scale 0.85 + 검은 덮개, 재생 중 아트 사본 글로우(×1.3/×1.4, 92° 회전, blur 40, 불투명도 0.5) 값. 덮개 블러(50)와 `drawingGroup().compositingGroup()` 은 가져오지 않았다.
- `boringNotch/components/Live activities/MarqueeTextView.swift` → `Sources/AchirdCore/Notch/Marquee.swift`, `Sources/AchirdNotch/Notch/MarqueeText.swift`: 넘칠 때만 본문 두 벌을 간격 20 pt 로 이어 30 pt/s 로 흘리고 시작 전 3초 기다리는 규칙. 반복 애니메이션 대신 경과 시간 → 위치 순수 함수와 넘칠 때만 도는 TimelineView 로 다시 썼고, 높이는 같은 글꼴 `Text` 한 줄을 깔아 맞춘다(글꼴 크기 × 1.3 을 쓰지 않음).
- `boringNotch/components/Shelf/Models/ShelfItem.swift`, `Services/ShelfPersistenceService.swift` → `Sources/AchirdCore/Shelf/ShelfItem.swift`, `ShelfStore.swift`: 선반 항목을 파일·텍스트·링크 셋으로 나누는 구조와 Application Support 아래 선반 폴더에 항목 배열을 JSON 하나로 `.atomic` 저장하는 구조. 북마크는 쓰지 않고 경로 URL 을 저장한다.
- `boringNotch/components/Shelf/Views/ShelfItemView.swift`(`DraggableClickHandler`), `ViewModels/ShelfItemViewModel.swift`, `Services/ShelfActionService.swift` → `Sources/AchirdNotch/Widgets/ShelfWidget.swift`: SwiftUI 항목 위에 AppKit 뷰를 겹쳐 3 pt 문턱을 넘는 끌기에서 `beginDraggingSession`, 오른쪽 클릭은 NSMenu 로 처리하는 구조, 메뉴 구성(열기·Finder 에서 보기·경로 복사·공유·빼기)과 각 동작. 여러 개 선택·Quick Look·이미지 처리·이름 바꾸기는 가져오지 않았다.
- `boringNotch/components/Shelf/Services/ThumbnailService.swift` → `Sources/AchirdNotch/Widgets/ShelfThumbnails.swift`: `QLThumbnailGenerator` 로 칸 크기 × 화면 배율 썸네일을 만들고 메모리에 캐시하는 구조. 자리표시(dataless) 파일을 건너뛰는 판정(`Sources/AchirdCore/Shelf/ShelfThumbnail.swift`)과 수정 시각을 넣은 캐시 키, 썸네일만 요청(아이콘 모드 없음)은 새로 썼다.
- `boringNotch/components/Shelf/Services/QuickLookService.swift` → `Sources/AchirdNotch/Widgets/ShelfWidget.swift`: SwiftUI `.quickLookPreview` 에 미리보기 URL 을 묶고 `QLPreviewPanel` 의 `willClose` 를 지켜 닫힘을 아는 방식. 여러 개 선택·보안 범위 URL 은 가져오지 않았고, 미리보기 동안 노치를 붙잡는 것(`NotchHold.quickLook`)과 Space 트리거는 새로 썼다.
- `boringNotch/components/Settings/SettingsWindowController.swift`, `SettingsView.swift` → `Sources/AchirdNotch/Settings/SettingsWindow.swift`: 설정 창을 `NSWindow` + `NSHostingView` 로 직접 만들고 이미 열려 있으면 앞으로 가져오는 구조, `NavigationSplitView` + `List(selection:)` 사이드바(`.toolbar(removing: .sidebarToggle)`, 고정 열 폭). 활성화 정책 전환(`.regular`)·Sparkle·`KeyboardShortcuts`·`LaunchAtLogin` 패키지는 가져오지 않았다(화면 구성·단축키 기록·로그인 항목은 새로 썼다).

### Sapphire (cshariq/Sapphire)
- 커밋 45341a6, 라이선스 AGPL-3.0.
- `Sapphire/Notch/CustomNotchShape.swift` → `Sources/AchirdCore/Notch/NotchShapeGeometry.swift`: Apple 연속 모서리 곡선(`addContinuousCorner`, 계수 1.52866483)과 귀·아래 반경 상한 규칙.
- `Sapphire/Notch/NotchWidgetPlane.swift` → `NotchReveal`(같은 파일): 내용물 불투명도·블러·축소를 모양 진행도의 smoothstep 으로 계산하는 방식.
- `Sapphire/Notch/NotchActivityRegions.swift`, `Sapphire/Notch/NotchConfiguration.swift` → `Sources/AchirdNotch/Notch/NotchMorph.swift`: 크로스페이드 `spring(0.3, 1)`, 페이지 전환 `spring(0.4, 0.95)`.
- `Sapphire/Notch/NotchActivityRegions.swift`(`requiredSize`, leading·trailing 칸) → `Sources/AchirdCore/Notch/NotchLayout.swift`, `Sources/AchirdNotch/Notch/CollapsedWingsView.swift`: 날개 왼쪽·오른쪽 내용을 따로 재서 몸통 크기를 정하는 구조. Sapphire 는 큰 쪽에 맞춰 대칭으로 두지만 achird 는 좌우를 따로 둔다. 바깥 여백 값은 `NotchConfiguration.swift` 의 13 을 참고했다.
- `Sapphire/Notch/TrackpadGestureMonitor.swift` → `Sources/AchirdCore/Notch/WheelPager.swift`: 스크롤 제스처(시작~끝)당 한 번만 처리하고 시작에서 다시 여는 구조.
- `Sapphire/Services/Stats/Stats.swift` → `Sources/AchirdCore/System/SensorSource.swift`: `host_processor_info` 코어별 틱, `host_statistics64` 메모리와 `kern.memorystatus_vm_pressure_level` 압박 단계, IOAccelerator `PerformanceStatistics` GPU 사용률, 메모리 사용량 식(internal − purgeable + wired + compressed), IOKit `Statistics` 의 "Bytes (Read/Write)" 로 디스크 누적 바이트 읽기(`driveStats`).
- `ObjC/Bridging-Header.h` → `Sources/AchirdCore/System/SensorSource.swift`: 비공개 `IOHIDEventSystemClient*`·`IOHIDServiceClientCopyEvent` 심볼 선언과 `AppleSiliconSensors` 의 읽기 순서(PrimaryUsagePage/PrimaryUsage 매칭 → 서비스 순회 → "Product" 이름 + 온도 이벤트 값). 온도 이벤트 타입·필드 값(15, 15 << 16)은 이 Mac 에서 실측한 값.
- `Sapphire/Services/Stats/MenuBarReadoutsManager.swift` → 같은 파일: `NET_RT_IFLIST2` 64비트 인터페이스 바이트 카운터와 제외할 인터페이스 접두어 목록. Sapphire 의 온도 읽기(루트 헬퍼)는 가져오지 않았다.
- `Sapphire/Services/Battery/BatteryManager.swift`, `BatteryMonitor.swift` → `Sources/AchirdCore/Battery/BatteryMonitor.swift`, `BatteryInfo.swift`: `AppleSmartBattery` 서비스를 IORegistry 에서 찾아 `CycleCount`·`AppleRawMaxCapacity`·`DesignCapacity` 를 읽는 방법, `IOPSCopyExternalPowerAdapterDetails` 의 `Watts`, 변화 알림에서 상태를 다시 읽고 같은 값이면 게시하지 않는 구조. 충전 제한·SMC 쓰기·헬퍼·팬 제어는 가져오지 않았다(읽기 전용).
- `Sapphire/Widgets/Battery/BatteryWidgetView.swift` → `Sources/AchirdNotch/Widgets/BatteryWidget.swift`: 위젯에 보이는 항목 구성만 참고(온도·최대 용량 %·사이클). 코드는 새로 썼다.
- `Sapphire/Services/Weather/OpenMeteoService.swift`, `Sapphire/Widgets/Weather/WeatherIconMapper.swift` → `Sources/AchirdCore/Weather/OpenMeteo.swift`: Open-Meteo 요청의 `current`·`hourly`·`daily` 필드 이름, WMO 코드 묶음(0~3·45/48·5x·6x·7x·8x·9x)과 낮/밤 아이콘 짝. 코드는 새로 썼다(TWC 아이콘 번호 표는 가져오지 않고 WMO 코드를 SF Symbol 로 바로 대응).
- `Sapphire/Services/Weather/WeatherService.swift`, `OpenMeteoService.swift` → `Sources/AchirdCore/Weather/WeatherService.swift`, `LocationResolver.swift`: 요청 타임아웃(10초·15초), 실패해도 직전 값을 보여 주는 구조, 갱신 중복 방지, 위치 권한 상태별 분기와 위치 요청 시간 초과. weather.com 키 경로와 `CLGeocoder` 역지오코딩(Apple 서버 호출)은 가져오지 않았다.
- `Sapphire/Widgets/Weather/WeatherWidgetView.swift`, `Sapphire/Services/Weather/WeatherViewModel.swift` → `Sources/AchirdNotch/Widgets/WeatherWidget.swift`: 위젯에 보일 항목 구성(멀티컬러 아이콘·기온·도시·상태 문구·시간별 예보)과 "불러오는 중" 자리표시만 참고. 코드는 새로 썼다.

- `Sapphire/Services/Music/NativeMediaController.swift`, `NowPlayingAdapterIO.swift` → `Sources/AchirdCore/Music/NowPlayingAdapterClient.swift`: 어댑터 실행 인자 `stream --debounce=100 --micros`, `send <번호>`(0 재생·1 일시정지·2 토글·4 다음·5 이전)·`seek <마이크로초>` 명령 번호, 줄 단위 프레이밍과 줄 길이 상한 16 MB, 프로세스가 죽으면 다시 띄우고 계속 죽으면 포기하는 재시작 정책, 앨범아트가 잠깐 비어도 같은 곡이면 이전 것을 쓰는 규칙. 감시용 stdin 파이프는 생각만 가져왔다(앱이 쥔 stdin 이 닫히면 어댑터를 끝내는 감시자 perl 코드는 새로 썼다). 명령 채널 서버, 절전 시 재시작, 수정한 perl 스크립트는 가져오지 않았다. Sapphire 가 번들한 어댑터 바이너리는 쓰지 않고 소스에서 새로 빌드했다.
- `Sapphire/Services/Clipboard/ClipboardHistoryPolicy.swift`(`ClipboardCaptureFilter.shouldIgnore`, 59-101행) → `Sources/AchirdCore/Clipboard/ClipboardPolicy.swift`: 무시 규칙(`org.nspasteboard.TransientType` 항상, `ConcealedType`·`AutoGeneratedType` 은 설정 시, 출처·전면 앱 번들 ID 는 대소문자 무시 비교). 이미지 20 MB·텍스트 1 MB 상한은 새로 더했다.
- `Sapphire/Services/Clipboard/ClipboardSecureStore.swift` → `Sources/AchirdCore/Clipboard/ClipboardStore.swift`: 기록을 암호화해 `.atomic` 으로 쓰는 구조. 항목별 파일·AES 색인·마이그레이션은 가져오지 않고 JSON → ChaChaPoly 봉인 → 파일 하나로 단순화했다.
- `Sapphire/Services/Clipboard/ClipboardManager.swift` → `Sources/AchirdCore/Clipboard/ClipboardMonitor.swift`: `changeCount` 가 바뀔 때만 읽는 구조, 읽는 우선순위(파일 URL → PNG → TIFF → 문자열), 표식 타입으로 자기가 쓴 변경을 건너뛰는 방식, 무시할 항목은 내용을 읽기 전에 타입만 보고 거르는 순서, 저장은 메인 스레드 밖에서 뒤따라 쓰는 구조. 연속성(Continuity)·핀·공유·검색은 가져오지 않았다.
- `Sapphire/Widgets/Clipboard/ClipboardWidgetView.swift` → `Sources/AchirdNotch/Widgets/ClipboardWidget.swift`: 미니 목록 위젯의 구성(종류별 아이콘 · 한 줄 말줄임 · 이미지 썸네일 · 항목을 누르면 다시 복사 · 기록 지우기)만 참고. 코드는 새로 썼다.
- `Sapphire/Services/Focus/FocusSessionShortcutMonitor.swift` → `Sources/AchirdNotch/Hotkeys/GlobalHotkey.swift`: `RegisterEventHotKey` + `InstallEventHandler(kEventHotKeyPressed)` 로 권한 없이 전역 단축키를 받는 구조. 핸들러는 한 번만 설치하고 `EventHotKeyID` 로 갈라 부르도록 바꿨다. 단축키 설정 UI·`KeyCodeTranslator`(문자 → 키 코드)는 가져오지 않았다(값은 Carbon 키 코드·수정자 마스크 그대로 저장).
- `Sapphire/Services/System/PlainTextPasteManager.swift`, `Sapphire/System/GlobalEventTap.swift` → `Sources/AchirdNotch/Hotkeys/SnippetExpander.swift`: keyDown 만 받는 `CGEventTap`, 합성 이벤트에 `eventSourceUserData` 표식을 달아 자기 입력을 건너뛰는 방식, `CGEventSource(.hidSystemState)` + `post(tap: .cghidEventTap)` 로 ⌘V·키를 보내는 방식(`SyntheticKeys`). 탭 중앙 관리자(우선순위·격리·복구)와 붙여넣기 시 클립보드 스냅샷 복원은 가져오지 않았다.
- `Sapphire/Services/Dropbox/UniqueFileName.swift` → `Sources/AchirdCore/Shelf/FileNaming.swift`: 빈 이름 대체, 확장자 없으면 점 생략, 이미 있으면 2 부터 번호를 올리는 구조. 구분자를 "-" 로 바꾸고 접미사·NFC 정규화를 더했다.
- `Sapphire/Services/Dropbox/FileShelfManager.swift` → `Sources/AchirdCore/Shelf/ShelfStore.swift`: 참조로 둘지 선반 폴더에 복사할지 나누는 구조, 새 항목을 앞에 넣는 순서, 선반이 소유하는 것은 복사본뿐이라는 규칙. 24시간 만료·진행률 폴링·임시 위치 감지는 가져오지 않았다.
- `Sapphire/Widgets/Dropbox/FileActionView.swift`, `FileTaskView.swift` → `Sources/AchirdNotch/Widgets/ShelfWidget.swift`: 항목 아이콘을 `NSWorkspace.icon(forFile:)` 로, AirDrop 을 `NSSharingService(named: .sendViaAirDrop)` 로 보내는 방식.
- `Sapphire/App/PermissionsManager.swift`, `Sapphire/Utilities/Extensions.swift`(`SystemPreferencesPane`) → `Sources/AchirdNotch/Hotkeys/ScreenRegionOCR.swift`, `Sources/AchirdNotch/App/SystemPermissions.swift`, `Sources/AchirdCore/Permissions/Permissions.swift`: 권한을 `CGPreflightScreenCaptureAccess()`·`AXIsProcessTrusted()` 로 조용히 확인하고(입력 모니터링은 "아직 묻지 않음"까지 알려 주는 `IOHIDCheckAccess` 로 바꿨다) 요청 API(`CGRequest…`·`AXIsProcessTrustedWithOptions`)를 따로 부르는 나눔, 요청한 적 있는지를 UserDefaults 에 남겨 "아직 묻지 않음"과 "거부"를 가르는 방식(`ScreenRecordingStatusPolicy`, 120초 유예는 가져오지 않음), 개인정보 보호 화면을 `x-apple.systempreferences:com.apple.preference.security?Privacy_…` 로 여는 방식. 요청 시점 판단(`PermissionPolicy`)과 코드는 새로 썼다.
- `Sapphire/Services/Archive/ArchiveExtractor.swift`, `Sapphire/Services/System/ProcessRunner.swift` → `Sources/AchirdCore/Tools/DMGInstaller.swift`: `/usr/bin/ditto` 로 복사하는 방식, 외부 도구를 시간 제한과 함께 부르고(`terminate`, 1초 뒤에도 살아 있으면 `SIGKILL`) 출력 파이프를 따로 읽는 구조, 임시 위치에 먼저 놓고 제자리로 옮기는 순서. 압축 해제·비밀번호·알림·대기열은 가져오지 않았다.
- `Sapphire/App Settings/AppStorageModels.swift` → `Sources/AchirdCore/Storage/StorageScanner.swift`: `DirectorySize.measure` 의 `fts_open(FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR)` 순회와 하드링크(`st_nlink > 1`)를 한 번만 세는 규칙, `StoragePOSIXFileStatus.isDataless`(`st_flags & SF_DATALESS`)로 iCloud 자리표시 파일·폴더를 크기 0 으로 건너뛰는 규칙, `StorageCapacityPresentation` 의 용량 키(`volumeTotalCapacity` · `volumeAvailableCapacityForImportantUsage`). 카테고리 분류·중복 파일 해시·인사이트·캐시는 가져오지 않았다.
- `Sapphire/App Settings/AppStorageModels.swift`(`StorageDeletionPolicy`) → `Sources/AchirdCore/Storage/DeletionPolicy.swift`: 지우기 직전에 종류·inode·수정 시각·크기를 스캔 때 값과 다시 비교하는 규칙(`revalidationReason`), 스캔한 폴더 안의 항목만 허용하는 범위 검사(`rejectionReason(for:within:)`), 홈 밖은 전부 거부하고 볼륨 루트가 아닌 /Volumes 아래만 예외로 두며 홈 루트·홈의 표준 폴더 자체를 거부하는 규칙(`isProtectedLocation`), 링크를 푼 경로 비교(`canonical`), 민감 위치 목록(`isSensitiveLocation`: ~/Library 의 Keychains·Mail·Messages·Accounts·Cookies·MobileSync, *.photoslibrary). 우리가 더한 것(Sapphire 에 없음): 홈 바로 아래 점(.) 항목 통째 거부, Mobile Documents·CloudStorage 를 주의가 아닌 거부로, /Volumes 항목은 홈과 같은 볼륨이면 거부. 영구 삭제 경로·캐시 안전도 분류는 가져오지 않았다(휴지통 이동만).
- `Sapphire/App Settings/AppStorageModels.swift` → `Sources/AchirdNotch/Widgets/StorageDetailWindow.swift`: 설정한 폴더를 스캔해 큰 항목 순으로 보여 주고 고른 항목만 휴지통으로 옮기는 흐름만 참고. 화면·모델은 새로 썼다.
- `Sapphire/App/LaunchAtLoginPolicy.swift` → `Sources/AchirdCore/Settings/LaunchAtLogin.swift`, `Sources/AchirdNotch/Settings/SMLoginItemService.swift`: `SMAppService.Status` 네 값(`enabled`·`requiresApproval`·`notRegistered`·`notFound`)을 앱 쪽 상태로 옮기고 `enabled`·`requiresApproval` 을 "켜짐"으로 보는 규칙. 등록·해제를 부르는 시점(사용자가 스위치를 누를 때만, 시작 때는 상태만 읽음)과 오류 문구는 새로 썼다(Sapphire 의 마지막 적용값·시작 시 재조정 로직은 가져오지 않았다).
- `Sapphire/Notch/NotchExpandedChrome.swift`(`NotchCaffeinateMenu`) → `Sources/AchirdCore/System/Caffeinate.swift`, `Sources/AchirdNotch/App/MenuBarController.swift`: 잠자기 방지 메뉴 구성(기간들 + 무기한, 켜져 있을 때만 끄기). 코드는 새로 썼다.
- `Sapphire/Notch/NotchSatellites.swift` → `Sources/AchirdCore/Notch/SatelliteLayout.swift`, `Sources/AchirdNotch/Notch/SatelliteBubblesView.swift`: 오래 이어지는 활동을 노치 옆 작은 원(위성 거품)으로 따로 띄우는 생각만 참고했다(조사 문서 harvest U23 의 요약을 봤고 원본 코드는 옮기지 않았다). 지름 26·간격 5·노치 왼쪽 한 줄·카메라 → 마이크 → 잠자기 방지 순서·노치 쪽에서 나오는 전환은 사용자가 고른 데모 값이고 코드는 새로 썼다. 거품과 노치를 잇는 허리·좌우 번갈아 배치는 가져오지 않았다.
- 3단계 오디오: Sapphire 에서 Pro·Ultra 인 서라운드·8D 의 DSP 를 공개 AGPL 소스에서 옮김(바이너리 추출·결제 확인 우회 없음). 아래 네 파일의 머리에 `Ported from`/`Adapted from` 줄이 있다.
- `Sapphire/Models/AudioModels.swift` → `Sources/AchirdCore/Audio/AudioEQ.swift`: 31밴드 주파수 표(20 Hz~20 kHz), 게인 범위 ±15 dB, 주파수 라벨, `EQPreset` 10종과 그 게인 값. 표시 밴드 배치는 가져오지 않았고 프리셋 이름은 한국어로 바꿨다(`custom` 은 지금 게인을 그대로 둔다).
- `Sapphire/Services/Audio/GraphicEQ.swift` → `Sources/AchirdCore/Audio/GraphicEQ.swift`: `EQBiquad`·`GraphicEQDesigner`·`GraphicEQProcessor` 를 그대로 옮겼다(밴드별 피킹 필터 설계, 나이퀴스트에 걸리는 밴드 버림, 프리앰프, 설계 값을 잠금 아래 넣고 렌더는 시도만 하는 구조, 꺼질 때 잔향이 빠진 뒤 통과). 시험(`AudioGraphicEQTests`)도 Sapphire 시험을 옮겼다.
- `Sapphire/Services/Audio/MixerSupport.swift` → `Sources/AchirdCore/Audio/MixerSupport.swift`: `GainRamp`(볼륨 램프)·`LookaheadLimiter`(앞보기 리미터, 상한 0.97)·`LatestOnlyMailbox`(마지막 값만 남기는 우편함)·`TapWatchdogState`(멈춤 감시 전이) 본문 그대로. `MeterAccumulator` 는 가져오지 않았다(렌더는 버퍼 최댓값만 원자 변수에 쓴다).
- `Sapphire/Services/Audio/MultiAudioManager.swift` → `Sources/AchirdCore/Audio/Spatial.swift`: `applyEightD`·`applySurround`·`fractionalRead` 의 처리 식, 지연선 길이·방 반사 탭 상수. 같은 파일의 8D 설정 init 기본값(회전 속도 0.10·깊이 0.88 등)은 `Sources/AchirdCore/Audio/AudioSettings.swift` 의 `EightDSettings` 에 옮겼다. Sapphire 의 인스턴스 변수는 처리기마다 `final class`(`EightDProcessor`·`SurroundProcessor`)의 저장 속성으로 옮기고 지연선 메모리는 init 에서 한 번 잡는다. 앱 묶기·tap 관리·`Volume/` 디렉터리 코드는 가져오지 않았다.
- `Sapphire/Services/Audio/MixerEngine.swift`(`setDefaultDevice`) → `Sources/AchirdNotch/Audio/CoreAudioHAL.swift`(`setDefaultOutput`): 출력 장치를 바꿀 때 `kAudioHardwarePropertyDefaultOutputDevice` 와 `DefaultSystemOutputDevice` 를 둘 다 쓰는 방식만 참고(설계 §5.8). 코드는 새로 썼다.

### Atoll (Ebullioscopic/Atoll)
- 커밋 b685d25, 라이선스 GPL-3.0.
- `DynamicIsland/managers/MacBatteryManager.swift` → `Sources/AchirdCore/Battery/BatteryMonitor.swift`, `BatteryInfo.swift`: 전원 소스 목록에서 내장 배터리(`kIOPSInternalBatteryType`)만 고르는 방식과 현재/최대 용량으로 퍼센트를 내는 식.
- `DynamicIsland/managers/StatsManager.swift` → `Sources/AchirdCore/System/SensorSource.swift`: IOKit 레지스트리를 훑어 `PerformanceStatistics` 사전에서 값을 읽는 방식(GPU).
- `DynamicIsland/managers/StatsManager.swift`(`collectDiskDevices`) → `Sources/AchirdCore/Storage/StorageScanner.swift`(`volumeCapacity`), `Sources/AchirdNotch/Widgets/StorageWidget.swift`: 디스크 위젯이 쓰는 용량 키 조합과 여유/전체로 사용률을 구하는 방식만 참고. 볼륨 목록·이동식 구분은 가져오지 않았다(홈 폴더가 있는 볼륨 하나).
- `DynamicIsland/managers/LockScreenWeatherManager.swift` → `Sources/AchirdCore/Weather/OpenMeteo.swift`, `LocationResolver.swift`: `current` 에 `is_day` 를 더해 낮/밤 아이콘을 고르는 방식(`symbolAdjustedForDaylight`), 예보 응답을 `Decodable` 로 읽는 구조, `requestLocation()` 한 번에 `CheckedContinuation` 하나를 매다는 위치 제공자.

- `DynamicIsland/MediaControllers/NowPlayingController.swift` → `Sources/AchirdCore/Music/NowPlayingAdapterClient.swift`: `--micros` 를 쓰는 이유(기본 `timestamp` 는 초 단위로 잘림)와 `elapsedTimeMicros` + `timestampEpochMicros` 기준점으로 경과를 추정하는 방식.

- `DynamicIsland/managers/ClipboardManager.swift` → `Sources/AchirdCore/Clipboard/ClipboardMonitor.swift`: 0.5초 `Timer` 로 `NSPasteboard.changeCount` 를 보는 단순한 감시 주기.

- `DynamicIsland/ContentView.swift`(`triggerHapticIfAllowed`, 2482-2488행) → `Sources/AchirdCore/Notch/HapticThrottle.swift`: 햅틱 최소 간격 300 ms.
- `DynamicIsland/ContentView.swift`(383-391행) → `Sources/AchirdNotch/Notch/NotchMorph.swift`(`NotchMotion.wingSwap`), `Sources/AchirdNotch/Notch/CollapsedWingsView.swift`: 접힌 날개 내용 교체의 비대칭 전환 값(들어올 때 opacity + scale 0.965·spring(0.34, 0.88), 나갈 때 opacity + scale 0.92·smooth 0.22). 전환을 거는 방식(활동 종류 `.id`, 동작 줄이기면 페이드만)은 새로 썼다.
- `DynamicIsland/components/Clipboard/ClipboardPanel.swift` → `Sources/AchirdNotch/Widgets/ClipboardPicker.swift`: 키 창이 될 수 있는 비활성 `NSPanel`(`.nonactivatingPanel` + `canBecomeKey`)과 화면 안으로 원점을 밀어 넣는 `clampedOrigin`. 창 모양·목록 뷰·키 처리는 새로 썼다.
- `DynamicIsland/models/Constants.swift`(`CaffeinateDuration`) → `Sources/AchirdCore/System/Caffeinate.swift`: 잠자기 방지 기간 목록(15·30분, 1·2·4시간, 무기한). 코드는 새로 썼다.
- `DynamicIsland/managers/MicrophoneMonitor.swift`, `CameraMonitor.swift` → `Sources/AchirdCore/System/PrivacyMonitor.swift`: 기본 입력 장치의 `kAudioDevicePropertyDeviceIsRunningSomewhere` 를 듣고 기본 입력이 바뀌면 다시 거는 방식, CoreMediaIO 장치마다 `kCMIODevicePropertyDeviceIsRunningSomewhere` 를 듣는 방식. 코드는 새로 썼다(블록 리스너, 사용 앱 찾기 없음).
- `DynamicIsland/audio/PerAppVolume/AppVolumeTap.swift` → `Sources/AchirdNotch/Audio/TapSession.swift`(머리에 `Adapted from` 줄): 앱 하나의 tap·집합 장치·IOProc 생명주기 중 두 가지만 참고했다. ① 집합 장치를 만든 뒤 `kAudioDevicePropertyDeviceIsAlive` 가 참이 될 때까지 기다렸다가 IOProc 를 시작한다(살아나기 전에 시작하면 원래 소리는 이미 꺼졌는데 무음만 온다. Atoll 은 리스너로 기다리고 여기서는 20 ms 마다 읽으며 상한 2초). ② 해체 순서: `AudioDeviceStop` → `AudioDeviceDestroyIOProcID` → 집합 장치 지우기 → tap 지우기. 집합 장치 설명 사전·형식 처리·렌더 사슬·HAL 직렬 큐는 새로 썼다.

### Glance (jonnyoo/glance)
- 커밋 b97f521, 라이선스 MIT, Copyright (c) 2026 Jonathan Zhou.
- `glance/NotchOverlay/NotchOverlayView.swift`(289행 그림자), `glance/NotchOverlay/NotchGeometry.swift`(`notchShadowPadding`) → `Sources/AchirdCore/Notch/NotchShapeGeometry.swift`, `Sources/AchirdNotch/Notch/NotchRootView.swift`: 펼친 때만 그림자(접힘 0), 검정 0.3 · 포인터가 안이면 0.55, 반경 9 고정, 패널 여유 24 pt. 그리는 코드는 새로 썼다(잘리는 층 밖에 같은 모양을 한 번 더 그린다).

### CodeIsland (wxtsky/CodeIsland)
- 커밋 03c77e9, 라이선스 MIT, Copyright (c) 2026 wxtsky.
- `Sources/CodeIsland/NotchPanelView.swift`(24·27행) → `Sources/AchirdCore/Notch/NotchShapeGeometry.swift`(`prehoverGrowth` 7 pt), `Sources/AchirdNotch/Notch/NotchMorph.swift`(`NotchMotion.hover` easeOut 0.21 초): 펼치기 전 hover 때 몸통 폭을 늘리는 값. 배율 1.004 는 쓰지 않았다.
- 2단계(Claude 연동)에서 옮긴 것. 파일 머리에 `Ported from`(거의 그대로) 또는 `Adapted from`(생각·값만) 을 적었다.
  - `Sources/CodeIsland/JSONMinimalEditor.swift` → `Sources/AchirdCore/Claude/JSONMinimalEditor.swift` (Ported): 최상위 키 값 하나만 바꾸고 나머지 텍스트는 바이트 그대로 두는 settings.json 편집기.
  - `Sources/CodeIslandCore/ClaudeDesktopCodeSession.swift` → `Sources/AchirdCore/Claude/ClaudeDeepLink.swift` (Ported): `local_` 세션 id 검사(`^local_[A-Za-z0-9-]{1,64}$`)와 `claude://code/continue?session=` 링크. 데스크탑 앱을 앞으로 가져오는 쪽(`Sources/AchirdNotch/Claude/ClaudeWidget.swift` 의 `ClaudeDesktop`)은 새로 썼다.
  - `Sources/CodeIsland/AppState+ToolUseCache.swift`, `Sources/CodeIsland/AppState.swift` → `Sources/AchirdCore/Claude/HookResponse.swift`: 이번만 허용·결정 없음 응답 문자열(Ported), 세션 규칙 허용(`claudeAlwaysAllowResponse`)과 AskUserQuestion `updatedInput` 모양(Adapted).
  - `Sources/CodeIsland/AppState+ToolUseCache.swift`(`step`), `Sources/CodeIsland/AppState.swift`(`drainQuestions`) → `Sources/AchirdCore/Claude/RequestQueue.swift` (Adapted): 다른 곳(데스크탑 앱·Logi)에서 답한 요청을 다음 훅 이벤트로 닫는 규칙과 질문 카드를 넓게 닫는 규칙.
  - `Sources/CodeIslandCore/Models.swift` → `Sources/AchirdCore/Claude/HookEvent.swift` (Adapted): 훅 본문 필드 이름(`hook_event_name`·`session_id`·`tool_use_id`·`agent_id`).
  - 생각만 빌림(코드 복사 없음): 설정 훅 설치기(`ConfigInstaller` → `Sources/AchirdCore/Claude/HookInstaller.swift`), 여러 개 고르기 답을 ", " 로 잇는 규칙(`NotchPanelView.swift` → `HookResponse.multiSelectAnswer`, `Sources/AchirdCore/Claude/ClaudeQuestionForm.swift`).
- 라이선스 전문:

```text
MIT License

Copyright (c) 2026 wxtsky

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

### NotchDrop (Lakr233/NotchDrop)
- 커밋 e70b3d7, 라이선스 MIT, Copyright (c) 2024 Lakr Aream.
- `NotchDrop/NotchViewModel+Events.swift`(75-93행) → `Sources/AchirdCore/Notch/HapticThrottle.swift`, `Sources/AchirdNotch/Notch/NotchController.swift`: 햅틱 중복 막기(throttle)와 마우스 단추를 누른 채면 햅틱을 생략하는 규칙.
- `NotchDrop/TrayDrop+DropItemView.swift`(41-61행), `NotchDrop/EventMonitors.swift`(44-52행) → `Sources/AchirdNotch/Widgets/ShelfWidget.swift`: Option 을 누르고 있는 동안 항목마다 × 배지를 띄워 바로 빼는 동작과 수정키를 `.flagsChanged` 전역 모니터로 읽는 방식. 만료 정리의 "0 이하 간격은 끔" 가드(`TrayDrop.swift`)도 같은 출처의 생각이다(`ShelfStore.expired`). 배지 대신 썸네일을 PNG 로 JSON 에 넣는 저장 방식은 가져오지 않았다.

### 얼굴 비교 모델과 노치 인터랙션 (2026-11-19)

- 앱에 포함한 SFace는 OpenCV Zoo의 얼굴 비교 모델을 NotchUnlock에서 Core ML로 변환한 파일이다. 모델 출처, 변환본의 Git 리비전과 Apache-2.0 전문은 설치본에도 들어간다. [원본 모델](https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface) · [변환본 출처](Resources/Face/NOTICE.txt) · [라이선스](Resources/Face/LICENSE.txt)
- 사용자가 눌러 얼굴 인식을 시작하는 동작은 NotchUnlock에서, 일반 잠금 해제와 독립적인 얼굴 시험과 고개 움직임 안내는 Gaze에서 참고했다. 페이지 이름을 알 수 있는 탭은 Atoll, Claude 전용 실패 표시는 Notchi의 구분을 참고해 기존 SwiftUI 화면과 Claude 훅에 연결했다. [NotchUnlock](https://github.com/Bargi20/NotchUnlock) · [Gaze](https://gazeunlock.com/releases/v0.1.12) · [Atoll](https://github.com/Atoll-Labs/Atoll) · [Notchi](https://github.com/sk-ruban/notchi)

### mediaremote-adapter (ungive/mediaremote-adapter)
- 버전 v0.7.7(커밋 e3ff502), 라이선스 BSD-3-Clause, Copyright (c) 2025 Jonas van den Berg and contributors.
- 수정 없이 `scripts/build-adapter.sh` 가 소스에서 빌드한다: `bin/mediaremote-adapter.pl` 과 `MediaRemoteAdapter.framework`(`src/` 의 Objective-C 를 CMakeLists.txt 와 같은 소스·플래그로 clang 직접 빌드, 이 Mac 에 cmake 가 없음). 결과는 git 에 올리지 않는 `Resources/MediaRemoteAdapter/` 에 두고 `scripts/install.sh` 가 앱 `Contents/Resources/` 로 복사한다. 라이선스 전문은 `LICENSE-mediaremote-adapter` 로 함께 둔다.
- 앱은 이 코드를 링크하지 않고 `/usr/bin/perl` 로 스크립트를 실행한다(`Sources/AchirdCore/Music/NowPlayingAdapterClient.swift`).

### 참고만 한 소스 (코드 복사 없음)
- boringNotch (TheBoredTeam/boring.notch @b7611bb, GPL-3.0): 날씨 기능이 없어 날씨 작업에서는 참고할 코드가 없었다(저장소 전체에서 weather 검색 결과 0건).
- Atoll (Ebullioscopic/Atoll @b685d25, GPL-3.0): 모양·스프링이 boringNotch 와 같아 비교에만 썼다.
- Sapphire (@45341a6, AGPL-3.0)·Atoll (@b685d25, GPL-3.0): 서비스별 `os.Logger(subsystem:category:)` 를 쓰는 방식만 참고했다(`Sources/AchirdCore/Diagnostics/EventLog.swift`). 코드는 옮기지 않았다.
- NOOTCH / NotchNook (lo-cafe/nootch-oc @526ee98, PolyForm Noncommercial 1.0.0, Required Notice: "Copyright (c) 2024-2026 lo.cafe (Igor Marcossi) — https://github.com/lo-cafe/nootch-oc"): `NotchNook/components/Notch/TopBar/liveActivities/activities/MediaPlayer/` 의 음악 날개 구성(왼쪽 작은 앨범아트·오른쪽 오디오 표시)만 참고했다(`Sources/AchirdNotch/Widgets/MusicWidget.swift`). 코드는 옮기지 않았다.
- Sapphire (@45341a6, AGPL-3.0) `Sapphire/Services/Music/MusicReliabilityPolicies.swift`: 캐시 키를 SHA256 16진 문자열로 짓는 방식만 참고했다(`Sources/AchirdCore/Music/ArtworkCache.swift`). 코드는 새로 썼다.
- Atoll (@b685d25, GPL-3.0) `MarqueeTextView.swift`: 두 벌 묶음이 아니라 한 벌 폭으로 넘침을 판정해 짧은 글을 흘리지 않는다는 생각만 조사 메모(`harvest/notch-harvest.md` U6)에서 가져왔다(`Sources/AchirdNotch/Notch/MarqueeText.swift`). 코드는 옮기지 않았다.
- Atoll (@b685d25, GPL-3.0) `DynamicIsland/MediaControllers/YouTube Music Controller/`: boringNotch 와 같은 계열 코드라 비교에만 썼다.
- NOOTCH / NotchNook (lo-cafe/nootch-oc @526ee98, PolyForm Noncommercial 1.0.0): 귀를 몸통 밖에 붙이는 배치 아이디어만 썼다. 코드는 옮기지 않았다.
- Sapphire (@45341a6, AGPL-3.0) `Sapphire/Services/Clipboard/PasteboardLane.swift`: 클립보드 읽기를 전용 큐에서 시간 제한을 두고 하는 방식을 읽기만 했다. 이 앱은 메인 스레드에서 읽는다. 코드는 옮기지 않았다.
- NOOTCH / NotchNook (lo-cafe/nootch-oc @526ee98, PolyForm Noncommercial 1.0.0): 저장소에 클립보드 기록 기능이 없어(`Tray`·공유 코드만 있음) 클립보드 작업에서는 참고할 코드가 없었다.
- NOOTCH / NotchNook (lo-cafe/nootch-oc @526ee98, PolyForm Noncommercial 1.0.0): 선반에서 끌어낼 때 복사만 허용하는 동작을 보고 참고했다. 지금 코드는 AppKit 이 요구하는 `NSDraggingSource` 메서드를 Apple 문서대로 구현한 것이고, 그 저장소의 코드는 들어 있지 않다.
- Atoll (@b685d25, GPL-3.0) `DynamicIsland/components/Notch/NotchShelfView.swift`: boringNotch `ShelfView` 를 그대로 감싸는 파일이라 비교에만 썼다.
- Sapphire (@45341a6, AGPL-3.0): OCR 은 유료 스텁뿐이다(`Sapphire/Stubs/CircleToSearchManager.swift` 는 빈 클래스). `Sapphire/Notch/NotchController.swift`·`Sapphire/Services/Audio/MultiAudioManager.swift` 는 ScreenCaptureKit 을 import 하지만 영역 캡처·글자 인식 코드는 없다. `Sapphire/App Settings/DebugTestDisplay.swift` 의 `SCShareableContent` 로 `SCDisplay` 를 `displayID` 로 찾는 부분만 읽었고 코드는 새로 썼다.
- NOOTCH / NotchNook (lo-cafe/nootch-oc @526ee98, PolyForm Noncommercial 1.0.0, Required Notice: "Copyright (c) 2024-2026 lo.cafe (Igor Marcossi) — https://github.com/lo-cafe/nootch-oc") `NotchNook/components/BetterWindow.swift`: `SCContentFilter` + `SCStreamConfiguration`(해상도 `.best`, 커서 숨김) → `SCScreenshotManager.captureImage` 호출 형태만 읽었다(`Sources/AchirdNotch/Hotkeys/ScreenRegionOCR.swift`). 코드는 옮기지 않았다. 글자 인식(`VNRecognizeTextRequest`)은 이 저장소에 없다.
- boringNotch (@b7611bb, GPL-3.0)·Atoll (@b685d25, GPL-3.0): `VNRecognizeTextRequest`·`SCScreenshotManager` 검색 결과 0건이라 OCR 작업에서는 참고할 코드가 없었다. `Sources/AchirdCore/Tools/TextRecognizer.swift` 는 Apple 문서의 Vision API 로 새로 썼다.
- Sapphire (@45341a6, AGPL-3.0): `MediaOptimizer` 는 공개 저장소에 없고(`Sapphire/Services/MediaOptimizer/` 없음, `Stubs/` 에도 없음) `docs/parity/vorssaint-gap-map.md` #12 가 EXIF 방향·색 프로필 손실, PDF 쪽이 Letter 로 잘림을 결함으로 적었다. 그 결함만 피했다(`Sources/AchirdCore/Tools/MediaOptimizer.swift`). `Sapphire/Services/Dropbox/FileConversionManager.swift` 의 "원본 속성을 대상 속성으로 넘기는" 방식만 읽었고 코드는 옮기지 않았다.
- boringNotch (@b7611bb, GPL-3.0)·Atoll (@b685d25, GPL-3.0) `components/Shelf/Services/ImageProcessingService.swift`: `NSImage` → 다시 인코딩 방식이라 방향·색 프로필이 사라지고 PDF 는 옵션 없는 `dataRepresentation()` 이라 용량 줄이기에 쓸 수 없어 비교에만 썼다. 코드는 옮기지 않았다.
- Sapphire (@45341a6, AGPL-3.0): DMG 설치기(`DMGInstallerManager`)는 공개 저장소에 스텁뿐이다(`Sapphire/Stubs/PremiumFeatureModels.swift` 41–54행). `docs/parity/vorssaint-gap-map.md` #11 이 적은 결함(꺼내기를 메인 스레드에서 기다림, 손으로 복사해 프레임워크 심볼릭 링크가 폴더로 바뀌어 서명이 깨짐)만 피했다(`Sources/AchirdCore/Tools/DMGInstaller.swift`, `DMGInstallFlow.swift`). 진행 아이콘 이름(`externaldrive.fill.badge.plus`)은 읽기만 했다.
- boringNotch (@b7611bb, GPL-3.0)·Atoll (@b685d25, GPL-3.0)·NOOTCH (@526ee98, PolyForm Noncommercial 1.0.0): `hdiutil`·DMG 설치 검색 결과 0건이라 DMG 설치 작업에서는 참고할 코드가 없었다. FaceMac (c1osed1/FaceMac @a808fb3, GPL-3.0) `scripts/make-dmg.sh` 는 DMG 를 만드는 스크립트라 설치에는 쓰지 않았고, 이미지 구성(앱 + `/Applications` 심볼릭 링크)만 시험용 DMG 에 참고했다. 코드는 옮기지 않았다.
- NOOTCH / NotchNook (lo-cafe/nootch-oc @526ee98, PolyForm Noncommercial 1.0.0, Required Notice: "Copyright (c) 2024-2026 lo.cafe (Igor Marcossi) — https://github.com/lo-cafe/nootch-oc") `components/Notch/QuickPeeksView.swift`·boringNotch (@b7611bb, GPL-3.0) `BoringViewCoordinator.swift`·MewNotch (monuk7735/mew-notch @666a16d, GPL-3.0) `HUDView/NowPlayingTextHUDView.swift`: 곡이 바뀌면 접힌 노치 아래로 곡명 띠를 잠깐(MewNotch 기본 3초) 내리는 생각만 조사 메모(`harvest/notch-harvest.md` F7)에서 가져왔다(`Sources/AchirdNotch/Notch/CollapsedWingsView.swift`, `Sources/AchirdNotch/Widgets/MusicWidget.swift`, `Sources/AchirdCore/Music/NowPlaying.swift` `TrackPeek`). 코드는 옮기지 않았다.
- boringNotch (@b7611bb, GPL-3.0) `boringNotch/helpers/ApplicationRelauncher.swift`: 메뉴 "다시 시작" 이 자기 자신을 다시 여는 기능이라는 것만 참고했다. 그 코드는 새 인스턴스를 바로 띄우고 종료해 잠깐 두 인스턴스가 겹치므로, 이 앱은 옛 프로세스가 끝나기를 기다렸다 여는 셸로 새로 썼다(`Sources/AchirdCore/System/Relaunch.swift`).

## MIT License text

Applies to the parts taken from Glance (Copyright (c) 2026 Jonathan Zhou), uiarc (Copyright (c) 2026 Elia Kuratli), CodeIsland (Copyright (c) 2026 wxtsky) and NotchDrop (Copyright (c) 2024 Lakr Aream).

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
- uiarc (kuratlielia/uiarc @f2f7a34, MIT, Copyright (c) 2026 Elia Kuratli): 부품의 움직임 값과 동작을 SwiftUI 로 다시 썼다. `reorderable-list`(`Sources/AchirdNotch/Settings/SettingsComponents.swift`), `line-chart` 십자선(`Sources/AchirdNotch/Widgets/TrendLine.swift`), `elastic-slider`(`MusicWidget.swift`), `hold-to-confirm`(`ClipboardWidget.swift`), `file-dropzone` 그림(`ShelfWidget.swift`), `bar-chart` 칸 표시(`WeatherWidget.swift`).
