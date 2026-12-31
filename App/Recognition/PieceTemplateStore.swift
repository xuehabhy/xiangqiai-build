import Foundation

/// Self-learning template store: corrections made by the user on a specific chess app's skin
/// are saved as compact ink-feature vectors, so subsequent recognition uses fast cosine matching
/// before attempting OCR.
final class PieceTemplateStore: @unchecked Sendable {
    struct Entry: Codable {
        let pieceCode: String
        let featureData: Data
    }

    private var entries: [Entry] = []
    private let lock = NSLock()
    private let fileURL: URL
    private let maxPerCode = 12
    private let maxTotal = 180

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("xiangqi_piece_templates.json")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([Entry].self, from: data) else { return }
        entries = decoded
    }

    private func saveLocked() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func encode(_ vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func decode(_ data: Data) -> [Float] {
        guard !data.isEmpty else { return [] }
        return data.withUnsafeBytes { raw -> [Float] in
            let count = raw.count / MemoryLayout<Float>.stride
            guard let base = raw.baseAddress?.assumingMemoryBound(to: Float.self) else { return [] }
            return Array(UnsafeBufferPointer(start: base, count: count))
        }
    }

    static func normalize(_ vector: [Float]) -> [Float] {
        guard !vector.isEmpty else { return vector }
        let mean = vector.reduce(0, +) / Float(vector.count)
        var centered = vector.map { $0 - mean }
        let norm = sqrt(centered.reduce(0) { $0 + $1 * $1 })
        guard norm > 1e-6 else { return centered }
        for i in centered.indices { centered[i] /= norm }
        return centered
    }

    func add(pieceCode: String, feature: [Float]) {
        let normalized = Self.normalize(feature)
        guard !normalized.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        entries.append(Entry(pieceCode: pieceCode, featureData: Self.encode(normalized)))
        compactLocked()
        saveLocked()
    }

    private func compactLocked() {
        // Keep up to maxPerCode variants per piece type (different squares / lighting).
        let grouped = Dictionary(grouping: entries, by: { $0.pieceCode })
        var result: [Entry] = []
        for (_, list) in grouped.sorted(by: { $0.key < $1.key }) {
            result.append(contentsOf: list.suffix(maxPerCode))
        }
        entries = Array(result.suffix(maxTotal))
    }

    func match(feature: [Float], isRed: Bool) -> (code: String, score: Float)? {
        let vector = Self.normalize(feature)
        guard !vector.isEmpty else { return nil }

        lock.lock()
        let snapshot = entries.filter { entry in
            guard let first = entry.pieceCode.first else { return false }
            let entryIsRed = String(first).uppercased() == String(first)
            return entryIsRed == isRed
        }
        lock.unlock()

        var best: (String, Float)? = nil
        for entry in snapshot {
            let template = Self.decode(entry.featureData)
            guard template.count == vector.count else { continue }
            var dot: Float = 0
            for i in vector.indices { dot += vector[i] * template[i] }
            if best == nil || dot > best!.1 {
                best = (entry.pieceCode, dot)
            }
        }
        return best
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return entries.count
    }

    func removeAll() {
        lock.lock()
        entries.removeAll()
        saveLocked()
        lock.unlock()
    }
}
