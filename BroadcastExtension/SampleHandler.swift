import CoreImage
import Darwin
import ReplayKit
import UIKit

/// ReplayKit Broadcast Upload Extension for iOS 12+ (works on iOS 18 without upgrading).
/// Captures full-screen frames via the system broadcast picker and streams downscaled JPEGs
/// to the host app over a 127.0.0.1 loopback TCP socket.
///
/// Why loopback TCP instead of App Group files?
/// - No App Groups entitlement needed, so free Apple ID (Personal Team) signing and
///   Sideloadly / AltStore re-signing are much less likely to fail.
/// - Keeping the engine out of this extension avoids the ~50 MB extension memory limit;
///   Pikafish + NNUE run in the host app process.
final class SampleHandler: RPBroadcastSampleHandler {
    private let host = "127.0.0.1"
    private let port: UInt16 = 49327

    private let ioQueue = DispatchQueue(label: "xiangqi.broadcast.io", qos: .userInitiated)
    private let stateLock = NSLock()
    private var socketFD: Int32 = -1
    private var connecting = false
    private var queuedFrames = 0
    private var lastFrameTime: CFAbsoluteTime = 0

    // Reuse one CIContext to stay well under the ReplayKit memory budget.
    private lazy var ciContext: CIContext = CIContext(options: [.cacheIntermediates: false])

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        scheduleConnect()
    }

    override func broadcastPaused() {
        // Keep socket open; user can resume from Control Center.
    }

    override func broadcastResumed() {
        scheduleConnect()
    }

    override func broadcastFinished() {
        ioQueue.async { [self] in
            stateLock.lock()
            closeSocketLocked()
            stateLock.unlock()
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video else { return }

        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastFrameTime >= 0.5 else { return } // ~2 fps is plenty for board turns

        stateLock.lock()
        let busy = queuedFrames >= 1
        if !busy { queuedFrames += 1 }
        stateLock.unlock()
        guard !busy else { return }

        ioQueue.async { [self] in
            defer {
                stateLock.lock()
                queuedFrames = max(0, queuedFrames - 1)
                stateLock.unlock()
            }

            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let extent = ciImage.extent
            guard extent.width > 64, extent.height > 64 else { return }

            let longest = max(extent.width, extent.height)
            let scale = min(1.0, 1100.0 / longest)
            let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

            guard let cgImage = ciContext.createCGImage(scaled, from: scaled.extent),
                  let jpeg = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.74) else { return }

            sendFrame(jpeg)
        }
    }

    // MARK: - Loopback socket (runs only on ioQueue / stateLock)

    private func scheduleConnect() {
        stateLock.lock()
        if socketFD >= 0 || connecting {
            stateLock.unlock()
            return
        }
        connecting = true
        stateLock.unlock()

        ioQueue.async { [self] in
            _ = connectSocket()
            stateLock.lock()
            connecting = false
            stateLock.unlock()
        }
    }

    private func closeSocketLocked() {
        if socketFD >= 0 {
            close(socketFD)
            socketFD = -1
        }
    }

    private func connectSocket() -> Bool {
        stateLock.lock()
        if socketFD >= 0 {
            stateLock.unlock()
            return true
        }
        stateLock.unlock()

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let result = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            return false
        }

        // Never block ioQueue on send: fail fast and drop the frame instead of stalling ReplayKit.
        var tv = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        stateLock.lock()
        if socketFD < 0 { socketFD = fd } else { close(fd) }
        stateLock.unlock()
        return true
    }

    private func sendFrame(_ data: Data) {
        for attempt in 0..<2 {
            stateLock.lock()
            var fd = socketFD
            stateLock.unlock()

            if fd < 0 {
                guard connectSocket() else { return }
                stateLock.lock()
                fd = socketFD
                stateLock.unlock()
            }
            guard fd >= 0 else { return }

            var length = UInt32(data.count).bigEndian
            let headerOK = withUnsafeBytes(of: &length) { raw -> Bool in
                writeAll(fd: fd, bytes: raw.baseAddress!, count: raw.count)
            }
            if !headerOK {
                stateLock.lock()
                if socketFD == fd { closeSocketLocked() }
                stateLock.unlock()
                continue
            }

            let bodyOK = data.withUnsafeBytes { raw -> Bool in
                writeAll(fd: fd, bytes: raw.baseAddress!, count: raw.count)
            }
            if bodyOK { return }

            stateLock.lock()
            if socketFD == fd { closeSocketLocked() }
            stateLock.unlock()
            if attempt == 1 { return }
        }
    }

    private func writeAll(fd: Int32, bytes: UnsafeRawPointer, count: Int) -> Bool {
        var sent = 0
        while sent < count {
            let n = send(fd, bytes.advanced(by: sent), count - sent, MSG_NOSIGNAL)
            if n <= 0 { return false }
            sent += n
        }
        return true
    }
}
