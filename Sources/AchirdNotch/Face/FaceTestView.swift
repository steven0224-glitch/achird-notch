import Accessibility
import AchirdCore
import AVFoundation
import SwiftUI

struct FaceTestView: View {
    @Bindable var model: FaceTestModel
    let close: () -> Void
    private let accent = Color(red: 0.52, green: 0.90, blue: 0.78)
    private let surface = Color(white: 0.045)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("얼굴 인식 테스트")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(model.camera == nil ? "카메라 꺼짐" : "카메라 사용 중")
                    .font(.caption)
                    .foregroundStyle(model.camera == nil ? Color.secondary : accent)
                    .accessibilityIdentifier("faceCameraStatus")
            }
            .padding(.bottom, 6)

            ZStack {
                if let camera = model.camera {
                    FaceCameraPreview(layer: camera.previewLayer)
                        .clipped()
                        .mask {
                            LinearGradient(stops: [
                                .init(color: .clear, location: 0), .init(color: .black, location: 0.15),
                                .init(color: .black, location: 0.85), .init(color: .clear, location: 1)
                            ], startPoint: .top, endPoint: .bottom)
                        }
                    Image(systemName: "viewfinder")
                        .resizable().fontWeight(.ultraLight)
                        .foregroundStyle(.white).shadow(color: .black.opacity(0.65), radius: 1)
                        .frame(width: 112, height: 124)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(model.stage == .matched || model.stage == .ready ? accent : .white.opacity(0.82))
                        .accessibilityHidden(true)
                }
                if model.stage == .enrolling {
                    VStack {
                        Spacer()
                        ProgressView(value: Double(model.enrolledCount), total: Double(FaceMatchSession.enrollmentSamples))
                            .progressViewStyle(.linear).tint(accent).frame(width: 94)
                            .accessibilityLabel("등록 진행")
                            .padding(.bottom, 9)
                    }
                }
            }
            .frame(maxWidth: .infinity).frame(height: offersMovement ? 138 : 160)
            .padding(.horizontal, -22)

            Text(title)
                .font(.system(size: 23, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
            Text(detail)
                .font(.system(size: 13)).foregroundStyle(.secondary).lineSpacing(2)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity).padding(.top, 6)
            if offersMovement {
                Toggle("고개 움직임 확인", isOn: $model.requireMovement)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 12)).fixedSize().frame(maxWidth: .infinity).padding(.top, 12)
                    .help("고개를 돌리기 어려울 때는 끄고 얼굴만 비교할 수 있습니다.")
            }
            Spacer(minLength: 6)
            HStack {
                if model.stage == .ready || model.stage == .matched || model.stage == .different {
                    Button("새로 등록") { model.end() }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Spacer()
                Button("닫기", action: close).keyboardShortcut(.cancelAction)
                if model.stage == .denied {
                    Button("카메라 설정 열기") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                            NSWorkspace.shared.open(url)
                        }
                    }.buttonStyle(.borderedProminent)
                    Button("다시 확인") { model.begin() }
                } else if let actionTitle {
                    Button(actionTitle) { model.begin() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(surface.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .onChange(of: model.stage == .enrolling || model.stage == .comparing ? model.guidance : title) { _, message in
            if NSWorkspace.shared.isVoiceOverEnabled, !message.isEmpty {
                AccessibilityNotification.Announcement(message).post()
            }
        }
    }

    private var title: String {
        switch model.stage {
        case .intro: String(localized: "내 얼굴을 알아볼까요?")
        case .requesting: String(localized: "카메라 접근 확인 중")
        case .enrolling: String(localized: "기준 얼굴 등록")
        case .ready: String(localized: "얼굴이 등록됐습니다")
        case .comparing: String(localized: "얼굴 비교")
        case .matched: String(localized: "등록한 얼굴과 일치합니다")
        case .different: String(localized: "얼굴을 확인하지 못했습니다")
        case .denied: String(localized: "카메라 권한이 필요합니다")
        case .error: String(localized: "시험을 멈췄습니다")
        }
    }

    private var detail: String {
        switch model.stage {
        case .intro: String(localized: "내장 카메라로 얼굴을 등록한 뒤 다시 비교합니다. 얼굴 정보는 이 창에서만 사용하며 90초 뒤 지워집니다.")
        case .requesting: String(localized: "macOS 카메라 권한 창이 뜨면 허용을 선택해 주세요.")
        case .enrolling, .comparing: model.guidance
        case .ready: String(localized: "얼굴 위치를 조금 바꾼 뒤 비교를 시작해 보세요.")
        case .matched: String(localized: "이 창에 등록한 얼굴과 특징이 비슷합니다. 사진이나 영상도 일치할 수 있습니다.")
        case .different: String(localized: "움직임이나 얼굴이 충분히 확인되지 않았습니다. 조명을 살피거나 고개 움직임 확인을 끄고 다시 시도해 보세요.")
        case .denied: String(localized: "시스템 설정에서 achird notch의 카메라 접근을 허용한 뒤 다시 확인해 주세요.")
        case .error(let message): message
        }
    }

    private var symbol: String {
        switch model.stage {
        case .requesting: "camera"
        case .ready: "person.badge.checkmark"
        case .matched: "checkmark.circle"
        case .different: "person.crop.circle.badge.questionmark"
        case .denied: "camera.fill.badge.ellipsis"
        case .error: "exclamationmark.circle"
        default: "face.dashed"
        }
    }

    private var offersMovement: Bool {
        guard model.hasEnrollment else { return false }
        switch model.stage {
        case .ready, .matched, .different, .error: return true
        default: return false
        }
    }

    private var actionTitle: String? {
        switch model.stage {
        case .intro: String(localized: "얼굴 등록 시작")
        case .ready: String(localized: "얼굴 비교 시작")
        case .matched, .different: String(localized: "다시 비교")
        case .error: model.hasEnrollment ? String(localized: "다시 비교") : String(localized: "다시 등록")
        default: nil
        }
    }
}

private struct FaceCameraPreview: NSViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer

    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.wantsLayer = true
        view.layer?.addSublayer(layer)
        view.cameraLayer = layer
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ view: PreviewView, context: Context) {
        if view.cameraLayer !== layer {
            view.cameraLayer?.removeFromSuperlayer()
            view.layer?.addSublayer(layer)
            view.cameraLayer = layer
        }
    }
    final class PreviewView: NSView {
        weak var cameraLayer: AVCaptureVideoPreviewLayer?
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            cameraLayer?.frame = bounds
            CATransaction.commit()
        }
    }
}
