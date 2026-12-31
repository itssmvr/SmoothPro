import Foundation

// Adhoora kaam disk par, taki app band hone ke baad bhi wahi se chale
struct Job: Codable {
    struct Settings: Codable, Equatable {
        var fps: Int, slow: Int, maxSide: Int
        var high: Bool
        var from: Double, to: Double
    }
    var source: String          // folder ke andar file ka naam
    var mkv: Bool
    var ready = false           // load + MKV remux ho chuka
    var bookmark: Data?         // Files wali asli file, adhoori copy ke liye
    var convert: Settings?      // chal raha conversion

    static let folder: URL = {
        let url = URL.applicationSupportDirectory.appending(path: "job")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private static var file: URL { folder.appending(path: "job.json") }
    var url: URL { Self.folder.appending(path: source) }

    static func load() -> Job? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Job.self, from: $0) }
    }
    func save() { try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic) }

    static func remove(prefix: String = "") {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for url in all where url.lastPathComponent.hasPrefix(prefix) { try? FileManager.default.removeItem(at: url) }
    }
}
