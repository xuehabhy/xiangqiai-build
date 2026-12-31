import CoreGraphics
import Foundation

/// Runs auto-calibration and recognition off the main thread and drops frames instead of queuing up under load.
final class RecognitionWorker: @unchecked Sendable {
    let recognizer = BoardRecognizer()

    private let queue = DispatchQueue(label: "xiangqiai.recognition", qos: .userInitiated)
    private let lock = NSLock()
    private var inProgress = false
    private var lastFingerprint: [UInt8] = []
    private var lastAppliedCalibration: BoardCalibration?

    func submit(image: CGImage,
                calibration: BoardCalibration,
                autoCalibrate: Bool,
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
            var detected: BoardCalibration?
            if autoCalibrate,
               let auto = BoardAutoCalibrator.calibrate(image: image),
               auto.confidence >= 0.08,
               auto.discHits >= 4 {
                let clean = auto.calibration.sanitized()
                // Ignore sub-pixel jitter so the calibration doesn't churn every frame.
                let drift = max(abs(clean.minX - calibration.minX),
                                abs(clean.maxX - calibration.maxX),
                                abs(clean.minY - calibration.minY),
                                abs(clean.maxY - calibration.maxY))
                if drift > 0.004 || clean.blackAtBottom != calibration.blackAtBottom {
                    detected = clean
                }
            }
            let effective = detected ?? calibration
            let fingerprint = recognizer.fingerprint(image: image, calibration: effective)

            lock.lock()
            let calChanged = lastAppliedCalibration != effective
            let previousFingerprint = lastFingerprint
            lock.unlock()

            if !force && !calChanged {
                let diff = BoardRecognizer.meanDifference(fingerprint, previousFingerprint)
                if diff < 0.8 {
                    lock.lock(); inProgress = false; lock.unlock()
                    completion(nil)
                    return
                }
            }

            var result = recognizer.recognize(image: image, calibration: effective)
            result.autoCalibration = detected

            lock.lock()
            lastFingerprint = fingerprint
            lastAppliedCalibration = effective
            inProgress = false
            lock.unlock()
            completion(result)
        }
    }
}
