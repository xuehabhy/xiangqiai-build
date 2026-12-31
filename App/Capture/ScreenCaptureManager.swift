import CoreImage
import CoreMedia
import Foundation
import UIKit

#if HAS_SCREENCAPTUREKIT_IOS27
@preconcurrency import ScreenCaptureKit

/// ScreenCaptureKit full-display stream (iOS 27+). Requires physical device, user confirmation in the
/// system picker, `UIBackgroundModes` containing `screen-capture`, and `NSScreenCaptureUsageDescription`.
@available(iOS 27.0, *)
@MainActor
final class ScreenCaptureManager: NSObject, ObservableObject {
    @Published private(set) var isCapturing = false
    @Published private(set) var statusText = "未开启屏幕采集"

    var onFrame: ((CGImage) -> Void)?

    private let picker = SCContentSharingPicker.shared
    private var pickerObserver: CapturePickerObserver?
    private(set) var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "xiangqiai.screen.samples", qos: .userInitiated)
    // Only touched on the serial sampleQueue.
    private nonisolated(unsafe) let ciContext = CIContext(options: [.cacheIntermediates: false])
    private nonisolated(unsafe) var lastFrameTimestamp: CFTimeInterval = 0

    override init() {
        super.init()
    }

    func presentFullDisplayPicker() {
        guard picker.isAvailable else {
            statusText = "当前设备不支持 ScreenCaptureKit 屏幕共享（需真机 iOS 27+）"
            return
        }
        var config = SCContentSharingPickerConfiguration()
        config.showsMicrophoneControl = false
        config.showsCameraControl = false
        picker.defaultConfiguration = config

        let observer = CapturePickerObserver { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let filter):
                    await self.startStream(with: filter)
                case .failure(let error):
                    self.statusText = "屏幕选择器出错：\(error.localizedDescription)"
                }
            }
        }
        if let existing = pickerObserver {
            picker.remove(existing)
        }
        picker.add(observer)
        picker.isActive = true
        pickerObserver = observer
        statusText = "请在系统弹窗中选择“整个屏幕”，然后切到象棋 App"
        picker.present()
    }

    func startStream(with filter: SCContentFilter) async {
        await teardownStream()

        let config = SCStreamConfiguration()
        config.capturesAudio = false
        config.captureMicrophone = false
        // 2 fps is plenty for chess moves and keeps thermal/battery usage low.
        config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        config.pixelFormat = kCVPixelFormatType_32BGRA

        do {
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await stream.startCapture()
            self.stream = stream
            isCapturing = true
            statusText = "屏幕流已连接：切到象棋 App 即可自动识别"
        } catch {
            isCapturing = false
            statusText = "无法开始屏幕流：\(error.localizedDescription)"
        }
    }

    func stopCapture() async {
        await teardownStream()
        picker.isActive = false
        if let observer = pickerObserver { picker.remove(observer) }
        pickerObserver = nil
        isCapturing = false
        statusText = "已停止屏幕采集"
    }

    private func teardownStream() async {
        guard let existing = stream else { return }
        try? await existing.stopCapture()
        stream = nil
        isCapturing = false
    }

    nonisolated fileprivate func consume(sampleBuffer: CMSampleBuffer, type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferIsValid(sampleBuffer),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastFrameTimestamp >= 0.45 else { return }
        lastFrameTimestamp = now

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return }
        let scale = min(1.0, 900.0 / extent.width)
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        if let cgImage = ciContext.createCGImage(scaled, from: scaled.extent) {
            Task { @MainActor [weak self] in
                self?.onFrame?(cgImage)
            }
        }
    }
}

@available(iOS 27.0, *)
extension ScreenCaptureManager: SCStreamOutput {
    nonisolated func stream(_ stream: SCStream,
                            didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                            of type: SCStreamOutputType) {
        consume(sampleBuffer: sampleBuffer, type: type)
    }
}

@available(iOS 27.0, *)
extension ScreenCaptureManager: SCStreamDelegate {
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.isCapturing = false
            self?.statusText = "屏幕流已停止：\(error.localizedDescription)"
        }
    }
}

@available(iOS 27.0, *)
private final class CapturePickerObserver: NSObject, SCContentSharingPickerObserver, @unchecked Sendable {
    enum Result {
        case success(SCContentFilter)
        case failure(Error)
    }

    private let onResult: (Result) -> Void

    init(onResult: @escaping (Result) -> Void) {
        self.onResult = onResult
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker,
                              didUpdateWith filter: SCContentFilter,
                              for stream: SCStream?) {
        onResult(.success(filter))
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        // User dismissed the picker; nothing to do.
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        onResult(.failure(error))
    }
}
#endif
