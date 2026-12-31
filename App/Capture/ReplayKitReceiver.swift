import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import UIKit

/// Receives screen JPEG frames from the ReplayKit upload extension over 127.0.0.1:49327.
/// Pure POSIX sockets: no App Groups entitlement, no local-network permission prompt.
final class ReplayKitReceiver: @unchecked Sendable {
    static let port: UInt16 = 49327

    private var listenFD: Int32 = -1
    private var clientFD: Int32 = -1
    private let fdLock = NSLock()
    private var isRunning = false
    private var acceptThread: Thread?

    var onFrame: ((CGImage) -> Void)?
    var onClientStateChange: ((Bool) -> Void)?

    func start() -> Bool {
        fdLock.lock()
        defer { fdLock.unlock() }
        if isRunning { return true }

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let bound = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 4) == 0 else {
            Darwin.close(fd)
            return false
        }

        listenFD = fd
        isRunning = true
        let t = Thread { [weak self] in self?.acceptLoop() }
        t.name = "xiangqi.replaykit.accept"
        t.qualityOfService = .userInitiated
        acceptThread = t
        t.start()
        return true
    }

    func stop() {
        fdLock.lock()
        isRunning = false
        let lfd = listenFD
        let cfd = clientFD
        listenFD = -1
        clientFD = -1
        fdLock.unlock()

        if lfd >= 0 { Darwin.close(lfd) }
        if cfd >= 0 { Darwin.close(cfd) }
        DispatchQueue.main.async { [weak self] in
            self?.onClientStateChange?(false)
        }
    }

    private func acceptLoop() {
        while true {
            fdLock.lock()
            let running = isRunning
            let lfd = listenFD
            fdLock.unlock()
            guard running, lfd >= 0 else { break }

            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &addr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(lfd, sa, &len)
                }
            }
            guard cfd >= 0 else {
                if isRunning { Thread.sleep(forTimeInterval: 0.2) }
                continue
            }

            fdLock.lock()
            let old = clientFD
            clientFD = cfd
            fdLock.unlock()
            if old >= 0 { Darwin.close(old) }

            DispatchQueue.main.async { [weak self] in
                self?.onClientStateChange?(true)
            }
            receiveFrames(from: cfd)

            fdLock.lock()
            if clientFD == cfd { clientFD = -1 }
            fdLock.unlock()
            Darwin.close(cfd)
            DispatchQueue.main.async { [weak self] in
                self?.onClientStateChange?(false)
            }
        }
    }

    private func receiveFrames(from fd: Int32) {
        var header = [UInt8](repeating: 0, count: 4)
        while isRunning {
            guard readExact(fd, buffer: &header, count: 4) else { return }
            let length = header.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
            guard length > 32, length < 8_000_000 else { return }

            var payload = [UInt8](repeating: 0, count: Int(length))
            guard readExact(fd, buffer: &payload, count: Int(length)) else { return }
            let data = Data(payload)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let image = UIImage(data: data)?.cgImage {
                    self.onFrame?(image)
                }
            }
        }
    }

    private func readExact(_ fd: Int32, buffer: inout [UInt8], count: Int) -> Bool {
        var received = 0
        while received < count {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                recv(fd, raw.baseAddress!.advanced(by: received), count - received, 0)
            }
            if n <= 0 { return false }
            received += n
        }
        return true
    }
}

/// Keeps the host app alive in the background while ReplayKit runs, so it can keep
/// analyzing positions and speaking moves after the user switches to the chess app.
/// Uses an inaudible, ultra-low-amplitude 18 Hz loop via the existing `audio` background mode.
final class BackgroundAudioKeeper {
    private var player: AVAudioPlayer?

    func start() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
        try? session.setActive(true)

        guard let url = makeInaudibleLoopURL() else { return }
        player = try? AVAudioPlayer(contentsOf: url)
        player?.numberOfLoops = -1
        player?.volume = 1.0
        player?.prepareToPlay()
        player?.play()
    }

    func stop() {
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    private func makeInaudibleLoopURL() -> URL? {
        let sampleRate = 44100
        let seconds = 4
        let count = sampleRate * seconds
        var data = Data()
        data.reserveCapacity(count * 2)
        for i in 0..<count {
            // 18 Hz sine with tiny amplitude (~ -58 dBFS): keeps audio hardware active, inaudible to humans.
            let value = Int16(sin(2.0 * Double.pi * 18.0 * Double(i) / Double(sampleRate)) * 50.0)
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        var wav = Data()
        func appendASCII(_ s: String) { wav.append(contentsOf: s.utf8) }
        func appendUInt32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) } }
        func appendUInt16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) } }

        appendASCII("RIFF")
        appendUInt32(UInt32(36 + data.count))
        appendASCII("WAVEfmt ")
        appendUInt32(16)
        appendUInt16(1)              // PCM
        appendUInt16(1)              // mono
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2)              // block align
        appendUInt16(16)             // bits per sample
        appendASCII("data")
        appendUInt32(UInt32(data.count))
        wav.append(data)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("xiangqi_keepalive.wav")
        do {
            try wav.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
