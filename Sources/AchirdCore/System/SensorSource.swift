// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Stats/Stats.swift (AGPL-3.0): CPU ticks, memory, GPU.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Stats/MenuBarReadoutsManager.swift (AGPL-3.0): interface byte counters.
// Adapted from cshariq/Sapphire @45341a6 Sapphire/Services/Stats/Stats.swift (AGPL-3.0): disk "Statistics" (Bytes (Read/Write)) from the IOKit registry.
// Adapted from cshariq/Sapphire @45341a6 ObjC/Bridging-Header.h (AGPL-3.0): private IOHIDEventSystemClient read path (AppleSiliconSensors).
// Adapted from Ebullioscopic/Atoll @b685d25 DynamicIsland/managers/StatsManager.swift (GPL-3.0): IOKit registry walk for GPU.
// 온도는 Sapphire 의 루트 헬퍼 대신 사용자 권한으로 읽는 비공개 IOHIDEventSystemClient 경로(2026-11-05 실측)를 쓴다.
import Darwin
import Foundation
import IOKit

public protocol SensorSource: Sendable {
    func cpuTicks() -> [CPUTicks]
    func temperatures() -> [TemperatureReading]
    func gpuUtilization() -> Int?
    func memory() -> (used: UInt64, total: UInt64, pressure: Int)
    /// 읽기에 실패하면 nil. 0 으로 대신하면 다음 정상 읽기가 "0 → 누적 전체" 급증으로 보인다.
    func networkBytes() -> (inBytes: UInt64, outBytes: UInt64)?
    func diskBytes() -> (read: UInt64, write: UInt64)?
}

// MARK: - 비공개 IOHID 심볼 (루트 불필요, 사용자 권한으로 PMU 센서가 읽힌다)

@_silgen_name("IOHIDEventSystemClientCreate")
private func hidClientCreate(_ allocator: CFAllocator?) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventSystemClientSetMatching")
private func hidClientSetMatching(_ client: AnyObject, _ matching: CFDictionary) -> Int32
@_silgen_name("IOHIDEventSystemClientCopyServices")
private func hidClientCopyServices(_ client: AnyObject) -> Unmanaged<CFArray>?
@_silgen_name("IOHIDServiceClientCopyProperty")
private func hidServiceCopyProperty(_ service: AnyObject, _ key: CFString) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOHIDServiceClientCopyEvent")
private func hidServiceCopyEvent(_ service: AnyObject, _ type: Int64, _ options: Int32, _ timestamp: Int64) -> Unmanaged<AnyObject>?
@_silgen_name("IOHIDEventGetFloatValue")
private func hidEventGetFloat(_ event: AnyObject, _ field: Int32) -> Double

/// 온도 센서 목록과 이름은 한 번만 받아 두고 값만 다시 읽는다. 매번 새로 받으면 읽기 시간의 3분의 2가 목록에 든다.
/// 읽히는 센서가 줄면(잠자기 뒤 센서가 새로 등록되는 등) 목록을 다시 받는다.
private final class TemperatureSensors: @unchecked Sendable { // 상태는 모두 lock 안에서만 만진다.
    private static let eventType: Int64 = 15 // kIOHIDEventTypeTemperature
    private let lock = NSLock()
    private var client: AnyObject?
    private var services: [(service: AnyObject, name: String)] = []
    private var readable = 0

    func read() -> [TemperatureReading] {
        lock.withLock {
            var values = readings()
            if values.isEmpty || values.count < readable {
                load()
                values = readings()
                readable = values.count
            }
            return values
        }
    }

    private func load() {
        services = []
        client = hidClientCreate(kCFAllocatorDefault)?.takeRetainedValue()
        guard let client else { return }
        let matching: [String: Int] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]
        _ = hidClientSetMatching(client, matching as CFDictionary)
        let found = hidClientCopyServices(client)?.takeRetainedValue() as? [AnyObject] ?? []
        services = found.map { ($0, (hidServiceCopyProperty($0, "Product" as CFString)?.takeRetainedValue() as? String) ?? "?") }
    }

    private func readings() -> [TemperatureReading] {
        services.compactMap { service, name in
            guard let event = hidServiceCopyEvent(service, Self.eventType, 0, 0)?.takeRetainedValue() else { return nil }
            return TemperatureReading(name: name, celsius: hidEventGetFloat(event, Int32(Self.eventType << 16)))
        }
    }
}

/// 이 Mac 의 실제 센서. 이 값은 상태가 없어 어느 스레드에서 불러도 된다. 읽기에 실패한 항목은 빈 값·nil·0 을 돌려준다.
public struct HostSensorSource: SensorSource {
    private static let physicalPageSize = UInt64(getpagesize())

    public init() {}

    // MARK: CPU

    public func cpuTicks() -> [CPUTicks] {
        var cores: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let stride = Int(CPU_STATE_MAX)
        func tick(_ core: Int, _ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[core * stride + Int(state)])) }
        return (0 ..< Int(cores)).map {
            CPUTicks(user: tick($0, CPU_STATE_USER), system: tick($0, CPU_STATE_SYSTEM),
                     idle: tick($0, CPU_STATE_IDLE), nice: tick($0, CPU_STATE_NICE))
        }
    }

    // MARK: 온도

    private static let sensors = TemperatureSensors()

    public func temperatures() -> [TemperatureReading] { Self.sensors.read() }

    // MARK: GPU

    public func gpuUtilization() -> Int? {
        var best: Int?
        forEachRegistryEntry("IOAccelerator") { props in
            guard let stats = props["PerformanceStatistics"] as? [String: Any],
                  let util = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? Int else { return }
            best = max(best ?? 0, util)
        }
        return best
    }

    // MARK: 메모리

    /// 사용량 = 앱(internal − purgeable) + 와이어드 + 압축 (활동 모니터의 "사용한 메모리"). 압박은 1 정상·2 경고·4 위험.
    public func memory() -> (used: UInt64, total: UInt64, pressure: Int) {
        let total = ProcessInfo.processInfo.physicalMemory
        var pressure: Int32 = 1
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) != 0 { pressure = 1 }

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, total, Int(pressure)) }
        let appPages = UInt64(stats.internal_page_count) > UInt64(stats.purgeable_count)
            ? UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count) : 0
        let pages = appPages + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return (min(pages * Self.physicalPageSize, total), total, Int(pressure))
    }

    // MARK: 네트워크

    private static let excludedInterfacePrefixes = [
        "lo", "gif", "stf", "awdl", "llw", "nan", "utun", "bridge",
        "ap", "anpi", "p2p", "XHC", "vmenet", "tap", "tun",
    ]

    /// 루프백·가상 인터페이스를 뺀 합계. 읽기에 실패하면 nil. 64비트 카운터(NET_RT_IFLIST2)라 4GB 에서 넘치지 않는다.
    public func networkBytes() -> (inBytes: UInt64, outBytes: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return nil }
        length += 512
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return nil }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = base.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let messageLength = Int(header.ifm_msglen)
                guard messageLength > 0, offset + messageLength <= length else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, messageLength >= MemoryLayout<if_msghdr2>.size {
                    let message = base.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let flags = Int32(message.ifm_flags)
                    // IFF_UP 로 거르지 않는다. 내려가 있던 인터페이스가 올라올 때 누적치가 한꺼번에 합에 들어와 급증이 생긴다.
                    if flags & IFF_LOOPBACK == 0, Self.includesInterface(index: message.ifm_index) {
                        totalIn += message.ifm_data.ifi_ibytes
                        totalOut += message.ifm_data.ifi_obytes
                    }
                }
                offset += messageLength
            }
        }
        return (totalIn, totalOut)
    }

    private static func includesInterface(index: UInt16) -> Bool {
        var name = [CChar](repeating: 0, count: Int(IFNAMSIZ))
        guard if_indextoname(UInt32(index), &name) != nil else { return false }
        let s = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return !s.isEmpty && !excludedInterfacePrefixes.contains { s.hasPrefix($0) }
    }

    // MARK: 디스크

    /// 모든 블록 장치 드라이버의 누적 읽기·쓰기 바이트 합. 디스크 이미지를 빼면 합이 줄어 속도 계산이 그 구간을 버린다.
    public func diskBytes() -> (read: UInt64, write: UInt64)? {
        var read: UInt64 = 0
        var write: UInt64 = 0
        let ok = forEachRegistryEntry("IOBlockStorageDriver") { props in
            guard let stats = props["Statistics"] as? [String: Any] else { return }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            write += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return ok ? (read, write) : nil
    }

    // MARK: IOKit 레지스트리

    /// 서비스 목록을 얻는 데 성공하면 true.
    @discardableResult
    private func forEachRegistryEntry(_ className: String, _ body: ([String: Any]) -> Void) -> Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS
        else { return false }
        defer { IOObjectRelease(iterator) }
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var unmanaged: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let props = unmanaged?.takeRetainedValue() as? [String: Any] else { continue }
            body(props)
        }
        return true
    }
}
