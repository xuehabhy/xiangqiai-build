import CoreGraphics
import Foundation

/// Runs recognition off the main thread and drops frames instead of queuing up under load.
final class RecognitionWorker: @unchecked Sendable {
    let recognizer = BoardRecognizer()

    private let queue = DispatchQueue(label: "xiangqiai.recognition", qos: .userInitiated)
    private let lock = NSLock()
    private var inProgress = false
    private var lastFingerprint: [UInt8] = []

    func submit(image: CGImage,
                calibration: BoardCalibration,
                force: Bool,
                completion: @escaping (RecognitionResult?) -> Void) {
        lock.lock()
        guard !inProgress else {
            lock.unlock()
            completion(nil)
            return
        }
        inProgress = true
        lock.unlock()

        queue.async { [self] in
            let fingerprint = recognizer.fingerprint(image: image, calibration: calibration)
            if !force {
                let diff = BoardRecognizer.meanDifference(fingerprint, lastFingerprint)
                if diff < 0.8 {
                    lock.lock(); inProgress = false; lock.unlock()
                    completion(nil)
                    return
                }
            }

            let result = recognizer.recognize(image: image, calibration: calibration)
            lock.lock()
            lastFingerprint = fingerprint
            inProgress = false
            lock.unlock()
            completion(result)
        }
    }
}
