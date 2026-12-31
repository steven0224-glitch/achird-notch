import AchirdCore
import AppKit
@preconcurrency import AVFoundation
import SwiftUI

@MainActor @Observable
final class FaceTestModel {
    enum Stage: Equatable {
        case intro, requesting, enrolling, ready, comparing, matched, different, denied, error(String)
    }

    private let progress: TaskProgressCenter
    private let activityID = TaskProgressCenter.faceScanID
    private(set) var stage: Stage = .intro
    var requireMovement = true
    private(set) var guidance = ""
    private(set) var enrolledCount = 0
    private(set) var camera: FaceScanCamera?
    @ObservationIgnored private var samples = FaceMatchSession()
    @ObservationIgnored private var runID = UUID()
    @ObservationIgnored private var attemptCount = 0
    @ObservationIgnored private var permissionTask: Task<Void, Never>?
    @ObservationIgnored private var scanDeadline: Task<Void, Never>?
    @ObservationIgnored private var sessionDeadline: Task<Void, Never>?

    init(progress: TaskProgressCenter) { self.progress = progress }

    var hasEnrollment: Bool { samples.isEnrolled }

    func begin() {
        guard camera == nil, permissionTask == nil else { return }
        let id = UUID()
        runID = id
        if !samples.isEnrolled {
            sessionDeadline?.cancel()
            sessionDeadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
                self?.end()
                self?.stage = .error(String(localized: "시험 시간이 끝났습니다. 새로 등록해 주세요."))
            }
        }
        stage = .requesting
        permissionTask = Task { [weak self] in
            let status = AVCaptureDevice.authorizationStatus(for: .video)
            let approved: Bool
            if status == .notDetermined {
                approved = await AVCaptureDevice.requestAccess(for: .video)
            } else { approved = status == .authorized }
            guard let self, !Task.isCancelled, runID == id else { return }
            permissionTask = nil
            guard approved else { end(); stage = .denied; return }
            startCapture(id)
        }
    }

    private func startCapture(_ id: UUID) {
        attemptCount = 0
        samples.resetAttempt()
        enrolledCount = samples.enrollmentCount
        stage = samples.isEnrolled ? .comparing : .enrolling
        progress.begin(activityID, title: samples.isEnrolled ? String(localized: "얼굴 비교 중") : String(localized: "얼굴 등록 중"))
        guidance = String(localized: "카메라를 준비하고 있습니다.")
        let camera = FaceScanCamera(onFrame: { [weak self] frame in
            guard let self, runID == id else { return }
            apply(frame)
        }, onFailure: { [weak self] message in
            guard let self, runID == id else { return }
            finish(.error(message))
        })
        self.camera = camera
        camera.start()
        scanDeadline?.cancel()
        scanDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, runID == id else { return }
            if stage == .comparing, attemptCount > 0 {
                finish(.different)
            } else {
                finish(.error(String(localized: "15초 동안 판정을 마치지 못했습니다. 조명과 얼굴 위치를 확인해 주세요.")))
            }
        }
    }

    func apply(_ frame: FaceFrameResult) {
        guard stage == .enrolling || stage == .comparing else { return }
        switch frame {
        case .embedding(let vector, let yaw):
            if stage == .enrolling {
                let done = samples.enroll(vector)
                enrolledCount = samples.enrollmentCount
                guidance = String(localized: "잠시 그대로 카메라를 바라봐 주세요.")
                if done { finish(.ready) }
            } else {
                attemptCount += 1
                if samples.matches(vector, yaw: yaw, requireMovement: requireMovement) {
                    finish(.matched)
                } else if requireMovement {
                    guidance = switch samples.movementStep {
                    case .center: String(localized: "먼저 카메라를 정면으로 바라봐 주세요.")
                    case .turn: String(localized: "고개를 한쪽으로 살짝 돌려 주세요.")
                    case .returnToCenter: String(localized: "이제 다시 정면을 바라봐 주세요.")
                    case .checking: String(localized: "잠시 그대로 있어 주세요. 얼굴을 비교하고 있습니다.")
                    }
                } else {
                    guidance = String(localized: "등록한 얼굴과 비교하고 있습니다.")
                    if attemptCount >= 9 { finish(.different) }
                }
            }
            return
        case .noFace: guidance = String(localized: "얼굴이 보이도록 카메라를 바라봐 주세요.")
        case .multipleFaces: guidance = String(localized: "한 사람만 화면에 나오도록 해 주세요.")
        case .adjustPosition: guidance = String(localized: "얼굴을 정면에 두고 밝은 쪽을 바라봐 주세요.")
        }
        samples.resetAttempt()
        enrolledCount = samples.enrollmentCount
    }

    private func finish(_ result: Stage) {
        runID = UUID()
        scanDeadline?.cancel()
        scanDeadline = nil
        camera?.stop()
        camera = nil
        stage = result
        switch result {
        case .ready: progress.finish(activityID, title: String(localized: "얼굴 등록됨"))
        case .matched: progress.finish(activityID, title: String(localized: "얼굴 일치"))
        case .different: progress.finish(activityID, title: String(localized: "얼굴 다시 확인"), outcome: .failure)
        case .error: progress.finish(activityID, title: String(localized: "얼굴 시험 중단"), outcome: .failure)
        default: progress.end(activityID)
        }
    }

    func end() {
        permissionTask?.cancel()
        permissionTask = nil
        sessionDeadline?.cancel()
        sessionDeadline = nil
        finish(.intro)
        samples.clear()
        requireMovement = true
        enrolledCount = 0
        guidance = ""
    }
}

@MainActor
final class FaceTestController: NSObject, NSWindowDelegate {
    private let settings: SettingsStore
    private let model: FaceTestModel
    private var window: NSWindow?
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []

    init(settings: SettingsStore, progress: TaskProgressCenter) {
        model = FaceTestModel(progress: progress)
        self.settings = settings
        super.init()
        observeContinuously({ [weak settings] in _ = settings?.settings.presentationMode }, onChange: { [weak self] in
            if self?.settings.settings.presentationMode == true { self?.close() }
        })
    }

    func show() {
        guard !settings.settings.presentationMode else { return }
        if window == nil {
            let view = FaceTestView(model: model, close: { [weak self] in self?.close() })
            let hosting = NSHostingController(rootView: view)
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.title = String(localized: "내 얼굴 인식 테스트")
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.sharingType = .none
            window.setContentSize(NSSize(width: 418, height: 400))
            window.delegate = self
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
                let visible = screen.visibleFrame
                window.setFrameTopLeftPoint(NSPoint(x: visible.midX - window.frame.width / 2, y: visible.maxY - 28))
            } else { window.center() }
            self.window = window
            let workspace = NSWorkspace.shared.notificationCenter
            observe(workspace, NSWorkspace.willSleepNotification)
            observe(workspace, NSWorkspace.screensDidSleepNotification)
            observe(workspace, NSWorkspace.sessionDidResignActiveNotification)
            observe(DistributedNotificationCenter.default(), .init("com.apple.screenIsLocked"))
            observe(.default, NSApplication.didHideNotification)
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        observations.append((center, token))
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        model.end()
        for (center, token) in observations { center.removeObserver(token) }
        observations.removeAll()
        self.window = nil
    }
}
