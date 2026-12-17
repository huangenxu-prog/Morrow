import Foundation

// A queue part has one permanent message identity. A media part acquires its
// server body only after upload; that body is journaled before message POST.
struct OutboxPart: Codable, Equatable {
    let id: String
    let kind: String
    let replyTo: String?
    var body: String?
    var duration: Double? = nil
    var samples: [Double]? = nil
}

struct OutboxJournal {
    let directory: URL
    private var protectedWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtection]
        #else
        return [.atomic]
        #endif
    }
    private var manifest: URL { directory.appendingPathComponent("queue.json") }
    func open() throws -> [OutboxPart] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var folder = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
        let parts = try JSONDecoder().decode([OutboxPart].self, from: Data(contentsOf: manifest))
        guard Set(parts.map(\.id)).count == parts.count,
              parts.allSatisfy({ UUID(uuidString: $0.id) != nil && ["text", "image", "video", "audio"].contains($0.kind) }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return parts
    }
    func write(_ parts: [OutboxPart]) throws {
        let data = try JSONEncoder().encode(parts)
        try data.write(to: manifest, options: protectedWriteOptions)
    }
    func mediaURL(_ id: String) -> URL {
        directory.appendingPathComponent(id + ".media")
    }
    func stage(_ data: Data, id: String) throws {
        guard UUID(uuidString: id) != nil, !data.isEmpty, data.count <= 50 * 1024 * 1024 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        try data.write(to: mediaURL(id), options: protectedWriteOptions)
    }
    func removeMedia(_ id: String) {
        try? FileManager.default.removeItem(at: mediaURL(id))
    }
    func cleanOrphans(keeping parts: [OutboxPart]) {
        let keep = Set(parts.map { $0.id + ".media" })
        if let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for url in urls where url.pathExtension == "media" && !keep.contains(url.lastPathComponent) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
