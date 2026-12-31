import Foundation

/// `CATapDescription` 으로 옮길 값(설계 §5.2·§5.5). 앱 쪽이 이 값대로 tap 을 만든다.
public struct TapRecipe: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// `initStereoMixdownOfProcesses`.
        case processes([UInt32])
        /// `initStereoGlobalTapButExcludeProcesses`.
        case allExcept([UInt32])
    }

    public let source: Source
    /// 참이면 `CATapMutedWhenTapped`, 거짓이면 `CATapUnmuted`.
    public let mutesWhileTapped: Bool
    public let isPrivate: Bool
    public let name: String

    /// 앱 하나의 프로세스 묶음. 우리가 읽는 동안에만 원래 소리를 끈다.
    public static func app(ownerID: String, processObjects: [UInt32]) -> TapRecipe {
        TapRecipe(source: .processes(processObjects.sorted()), mutesWhileTapped: true, isPrivate: true,
                  name: "achird audio \(ownerID)")
    }

    /// 권한 시험 tap. 다른 앱 소리를 끄지 않는다.
    public static func probe(excluding own: [UInt32]) -> TapRecipe {
        TapRecipe(source: .allExcept(own), mutesWhileTapped: false, isPrivate: true, name: "achird audio probe")
    }
}

/// tap 하나를 실제 출력 장치에 잇는 비공개 stacked 집합 장치 사전(설계 §5.5).
public enum AggregateDescription {
    public static func newUID() -> String {
        OutputDevices.ownAggregatePrefix + UUID().uuidString
    }

    /// 키는 SDK `AudioHardware.h` 의 `kAudioAggregateDevice*Key`·`kAudioSubDeviceUIDKey`·`kAudioSubTap*Key` 문자열.
    /// `autoStart` 가 참이면 tap 에 첫 소리가 올 때까지 IOProc 가 불리지 않는다. 권한 시험은 아무 앱도 소리를 안 내도
    /// 끝나야 하므로 끈다.
    public static func make(name: String, uid: String, outputUID: String, tapUID: String,
                            autoStart: Bool = true) -> [String: Any] {
        [
            "name": name,
            "uid": uid,
            "master": outputUID,
            "clock": outputUID,
            "private": true,
            "stacked": true,
            "tapautostart": autoStart,
            "subdevices": [["uid": outputUID]],
            "taps": [["uid": tapUID, "drift": false] as [String: Any]],
        ]
    }
}

/// 집합 장치 IOProc 입력 목록에서 tap 스트림의 자리(설계 §5.5). 집합 장치는 하위 장치(출력 장치)의 입력 스트림,
/// 예를 들어 헤드셋 마이크도 함께 내놓는다. 하위 장치 스트림이 tap 앞인지 뒤인지는 HAL 이 문서로 정하지 않아
/// 스트림 형식으로 두 경우를 맞춰 보고 하나만 맞을 때만 그 자리를 쓴다.
public enum AudioTapStreams {
    /// 스트림 하나가 IOProc 버퍼 목록에서 차지하는 버퍼 수(비인터리브는 채널마다 하나).
    public static func bufferCount(_ f: AudioBufferFormat) -> Int { f.isInterleaved ? 1 : max(f.channels, 1) }

    /// tap 스트림 첫 버퍼 번호. 못 가리면 nil 이고 부르는 쪽은 tap 을 만들지 않는다(소리는 원래 경로).
    /// shortcut: 하위 장치 입력과 tap 의 배치가 같으면(2ch float 마이크) 가리지 못해 막는다, 실기에서 순서가 확인되면 그쪽으로 고정.
    public static func firstBuffer(aggregateInputs: [AudioBufferFormat], deviceInputs: [AudioBufferFormat],
                                   tap: AudioBufferFormat) -> Int? {
        // 입력이 하나뿐이어도 장치 입력이 있으면 그 하나가 마이크일 수 있어 가리지 못한다.
        if aggregateInputs.count == 1 { return deviceInputs.isEmpty ? 0 : nil }
        guard aggregateInputs.count == deviceInputs.count + 1 else { return nil }
        let k = deviceInputs.count
        let tapFirst = sameLayout(aggregateInputs[0], tap)
            && zip(aggregateInputs.dropFirst(), deviceInputs).allSatisfy(sameLayout)
        let tapLast = sameLayout(aggregateInputs[k], tap)
            && zip(aggregateInputs.prefix(k), deviceInputs).allSatisfy(sameLayout)
        switch (tapFirst, tapLast) {
        case (true, false): return 0
        case (false, true): return deviceInputs.reduce(0) { $0 + bufferCount($1) }
        default: return nil
        }
    }

    public static func sameLayout(_ a: AudioBufferFormat, _ b: AudioBufferFormat) -> Bool {
        a.isFloat32 == b.isFloat32 && a.channels == b.channels && a.isInterleaved == b.isInterleaved
    }
}
