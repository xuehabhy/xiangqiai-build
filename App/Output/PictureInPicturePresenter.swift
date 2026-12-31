import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Foundation
import SwiftUI
import UIKit

@MainActor
final class PictureInPicturePresenter: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var statusMessage = ""

    private var pipController: AVPictureInPictureController?
    private let displayLayer = AVSampleBufferDisplayLayer()
    private let playbackDelegate = PiPPlaybackDelegate()
    private var hostView: UIView?
    private var timer: Timer?
    private var currentImage: UIImage?
    private var frameTick: Int64 = 0

    override init() {
        super.init()
        playbackDelegate.controllerDidChangeState = { [weak self] _ in
            Task { @MainActor in self?.pipController?.invalidatePlaybackState() }
        }
    }

    private func prepareLayer(size: CGSize = CGSize(width: 480, height: 300)) {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = CGRect(origin: .zero, size: size)
        // Without a running control timebase, AVSampleBufferDisplayLayer holds enqueued
        // frames indefinitely and the PiP window stays pure black.
        if displayLayer.controlTimebase == nil {
            var tb: CMTimebase?
            if CMTimebaseCreateWithMasterClock(allocator: kCFAllocatorDefault,
                                               masterClock: CMClockGetHostTimeClock(),
                                               timebaseOut: &tb) == noErr, let tb {
                displayLayer.controlTimebase = tb
                CMTimebaseSetTime(tb, time: .zero)
                CMTimebaseSetRate(tb, rate: 1.0)
            }
        }

        guard hostView == nil,
              let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let window = scene.windows.first else { return }
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        host.alpha = 0.01
        host.isUserInteractionEnabled = false
        host.layer.addSublayer(displayLayer)
        window.addSubview(host)
        hostView = host
    }

    func start(with image: UIImage) {
        stop()
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            statusMessage = "当前设备不支持画中画"
            return
        }

        // Configure audio session so PiP stays alive above other apps (requires audio background mode).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)

        currentImage = image
        prepareLayer()

        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: displayLayer,
            playbackDelegate: playbackDelegate
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.requiresLinearPlayback = true
        pipController = controller

        enqueueCurrentFrame()
        controller.startPictureInPicture()

        // iOS sometimes keeps PiP playback paused until the state is invalidated.
        for delay in [0.3, 1.0, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak controller] in
                controller?.invalidatePlaybackState()
            }
        }

        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enqueueCurrentFrame() }
        }
    }

    func update(image: UIImage) {
        currentImage = image
        if isActive { enqueueCurrentFrame() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pipController?.stopPictureInPicture()
        pipController = nil
        displayLayer.flushAndRemoveImage()
        displayLayer.controlTimebase = nil
        hostView?.removeFromSuperview()
        hostView = nil
        isActive = false
    }

    private func enqueueCurrentFrame() {
        guard let image = currentImage else { return }
        let width = 480, height = 300
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ]
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA, attrs as CFDictionary,
                                  &pixelBuffer) == kCVReturnSuccess, let buffer = pixelBuffer else { return }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let ctx = CGContext(
                  data: base, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
              ) else { return }

        ctx.setFillColor(UIColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPushContext(ctx)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        UIGraphicsPopContext()

        var formatDesc: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &formatDesc
        ) == noErr, let formatDesc else { return }

        let now = displayLayer.controlTimebase.map { CMTimebaseGetTime($0) }
            ?? CMTime(value: frameTick * 3, timescale: 10)
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 3, timescale: 10),
            presentationTimeStamp: now,
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer,
            formatDescription: formatDesc, sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return }

        frameTick += 1
        if displayLayer.status == .failed { displayLayer.flush() }
        displayLayer.enqueue(sampleBuffer)
    }
}

extension PictureInPicturePresenter: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.isActive = true
            self.statusMessage = "悬浮战术卡已开启（双指捏合可缩放大小，拖到棋盘外不遮挡的位置）"
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.stop()
        }
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController,
                                                failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in
            self.isActive = false
            self.statusMessage = "画中画启动失败：\(error.localizedDescription)"
        }
    }
}

private final class PiPPlaybackDelegate: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    var paused = false
    var controllerDidChangeState: ((Bool) -> Void)?

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    setPlaying playing: Bool) {
        paused = !playing
        controllerDidChangeState?(paused)
    }

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        paused
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    skipByInterval skipInterval: CMTime,
                                    completion: () -> Void) {
        completion()
    }

    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        false
    }
}
