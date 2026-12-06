import Foundation

/// Loads and saves `SafetySettings` as JSON at a file the caller chooses.
struct SafetySettingsStore {
    /// Where a loaded value came from.
    enum Source: Equatable {
        /// Read from the file.
        case file
        /// No file yet; these are the fresh-install defaults.
        case missing
        /// The file exists but could not be read or decoded; these are the locked-down settings.
        case corrupt(reason: String)
    }

    struct LoadResult: Equatable {
        let settings: SafetySettings
        let source: Source
    }

    let url: URL

    init(url: URL) {
        self.url = url
    }

    /// Never throws and never writes. A missing file gives `SafetySettings.defaults`.
    /// A file that is unreadable, not valid JSON or holds an invalid value gives
    /// `SafetySettings.lockedDown`, so damage can only make the server stricter.
    func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return LoadResult(settings: .defaults, source: .missing)
        }
        do {
            let data = try Data(contentsOf: url)
            return LoadResult(settings: try JSONDecoder().decode(SafetySettings.self, from: data), source: .file)
        } catch {
            return LoadResult(settings: .lockedDown, source: .corrupt(reason: String(describing: error)))
        }
    }

    /// Writes the settings atomically (to a temporary file that then replaces the old one),
    /// creating the folder if needed.
    func save(_ settings: SafetySettings) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(settings)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
