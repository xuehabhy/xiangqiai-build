import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Foundation
import SwiftUI
import UIKit

/// Floating tactical card shown over other apps through Picture in Picture.
///
/// Rendering notes (learned the hard way on iOS 18):
/// - Pixel buffers handed to AVSampleBufferDisplayLayer MUST be IOSurface-backed, otherwise
///   the layer silently shows nothing and the PiP window stays pure black.
/// - The control timebase must be running (rate 1) and every enqueued frame carries the
///   current timebase time as its presentation timestamp.
/// - Frames are drawn with CoreGraphics (CGImage into the pixel buffer) instead of relying on
///   an offscreen SwiftUI ImageRenderer, and the layer is attached to a real view in the key window.
@MainActor
final class PictureInPicturePresenter: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var statusMessage = ""

    private let renderWidth = 480
    private let renderHeight = 300

    private var pipController: AVPictureInPictureController?
    private let displayLayer = AVSampleBufferDisplayLayer()
    private let playbackDelegate = PiPPlaybackDelegate()
    private var hostView: UIView?
    private var timebase: CMTimebase?
    private var timer: Timer?
    private var currentImage: UIImage?
    private var frameTick: Int64 = 0

    /// True while a PiP session has been started (even before the system reports "did start").
    var isPresenting: Bool { pipController != nil }

    override init() {
        super.init()
        playbackDelegate.controllerDidChangeState = { [weak self] _ in
            Task { @MainActor in self?.pipController?.invalidatePlaybackState() }
        }
        playbackDelegate.onPlayingChange = { [weak self] playing in
            Task { @MainActor in
                guard let self else { return }
                if let tb = self.timebase {
                    CMTimebaseSetRate(tb, rate: playing ? 1.0 : 0.0)
                }
                if playing { self.enqueueCurrentFrame() }
            }
        }
    }

    // MARK: - Setup

    private func activeWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow }) { return key }
        }
        for scene in scenes {
            if let visible = scene.windows.first(where: { !$0.isHidden && $0.alpha > 0 }) { return visible }
        }
        return scenes.first?.windows.first
    }

    private func prepareLayer() {
        // A running control timebase is required; without it AVSampleBufferDisplayLayer
        // holds every enqueued frame and the PiP window stays black.
        if timebase == nil {
            var tb: CMTimebase?
            let status = CMTimebaseCreateWithMasterClock(allocator: kCFAllocatorDefault,
                                                         masterClock: CMClockGetHostTimeClock(),
                                                         timebaseOut: &tb)
            if status == noErr, let tb {
                CMTimebaseSetTime(tb, time: .zero)
                CMTimebaseSetRate(tb, rate: 1.0)
                timebase = tb
            }
        }
        if let timebase {
            displayLayer.controlTimebase = timebase
            CMTimebaseSetRate(timebase, rate: 1.0)
        }
        displayLayer.videoGravity = .resizeAspect
        displayLayer.frame = CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight)
        displayLayer.preventsDisplaySleepDuringVideoPlayback = false

        guard hostView == nil, let window = activeWindow() else { return }
        // The layer has to live inside the view hierarchy. Keep the carrier view almost
        // invisible so it doesn't cover the app UI; PiP reads the layer's contents directly.
        let host = UIView(frame: CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight))
        host.backgroundColor = .clear
        host.alpha = 0.01
        host.clipsToBounds = false
        host.isUserInteractionEnabled = false
        host.layer.addSublayer(displayLayer)
        window.addSubview(host)
        hostView = host
        window.bringSubviewToFront(host)
    }

    // MARK: - Public control

    func start(with image: UIImage) {
        stop()
        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            statusMessage = "当前设备不支持画中画"
            return
        }

        // Keep the audio session alive so the app keeps running in the background.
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

        // Push several frames before the system grabs the layer snapshot.
        enqueueCurrentFrame()
        enqueueCurrentFrame()

        controller.startPictureInPicture()

        for delay in [0.3, 1.0, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    if let tb = self.timebase { CMTimebaseSetRate(tb, rate: 1.0) }
                    self.enqueueCurrentFrame()
                    self.pipController?.invalidatePlaybackState()
                }
            }
        }

        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enqueueCurrentFrame() }
        }
    }

    func update(image: UIImage) {
        currentImage = image
        if pipController != nil { enqueueCurrentFrame() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pipController?.stopPictureInPicture()
        pipController = nil
        teardown()
    }

    private func teardown() {
        displayLayer.flushAndRemoveImage()
        hostView?.removeFromSuperview()
        hostView = nil
        isActive = false
    }

    // MARK: - Frame rendering

    private func makePixelBuffer() -> CVPixelBuffer? {
        let ioSurfaceProps: [CFString: Any] = [:]
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: ioSurfaceProps as CFDictionary,
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
        ]
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, renderWidth, renderHeight,
                                         kCVPixelFormatType_32BGRA, attrs as CFDictionary,
                                         &pixelBuffer)
        guard status == kCVReturnSuccess else { return nil }
        return pixelBuffer
    }

    private func render(_ image: UIImage, into buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let ctx = CGContext(
                  data: base, width: renderWidth, height: renderHeight, bitsPerComponent: 8,
                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
              ) else { return false }

        ctx.setFillColor(UIColor(red: 0.09, green: 0.10, blue: 0.12, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight))

        if let cg = image.cgImage {
            ctx.saveGState()
            // CGContext origin is bottom-left; flip so the card is upright.
            ctx.translateBy(x: 0, y: CGFloat(renderHeight))
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight))
            ctx.restoreGState()
        } else {
            UIGraphicsPushContext(ctx)
            image.draw(in: CGRect(x: 0, y: 0, width: renderWidth, height: renderHeight))
            UIGraphicsPopContext()
        }
        return true
    }

    private func enqueueCurrentFrame() {
        guard let image = currentImage,
              let buffer = makePixelBuffer(),
              render(image, into: buffer) else { return }

        var formatDesc: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &formatDesc
        ) == noErr, let formatDesc else { return }

        let now = timebase.map { CMTimebaseGetTime($0) }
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

        if displayLayer.status == .failed || displayLayer.requiresFlushToResumeDecoding {
            if let error = displayLayer.error {
                statusMessage = "悬浮窗渲染异常已重置：\(error.localizedDescription)"
            }
            displayLayer.flush()
        }
        displayLayer.enqueue(sampleBuffer)
    }
}

extension PictureInPicturePresenter: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.isActive = true
            self.statusMessage = "悬浮战术卡已开启（双指捏合可缩放大小，拖到棋盘外不遮挡的位置）"
            if let tb = self.timebase { CMTimebaseSetRate(tb, rate: 1.0) }
            self.enqueueCurrentFrame()
            self.pipController?.invalidatePlaybackState()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        Task { @MainActor in
            self.timer?.invalidate()
            self.timer = nil
            self.pipController = nil
            self.teardown()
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
    var onPlayingChange: ((Bool) -> Void)?

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    setPlaying playing: Bool) {
        paused = !playing
        controllerDidChangeState?(paused)
        onPlayingChange?(playing)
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
