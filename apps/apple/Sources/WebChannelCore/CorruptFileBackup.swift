import Foundation

/// Preserves corrupt JSON/config files beside their original path before recovery so user data is never silently wiped.
public enum CorruptFileBackup {
    @discardableResult
    public static func preserve(at fileURL: URL, now: Date = Date()) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let stamp = formatter.string(from: now).replacingOccurrences(of: ":", with: "-")
        let parent = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let ext = fileURL.pathExtension
        func backupURL(suffix: String?) -> URL {
            let tag = suffix.map { "\(stamp)-\($0)" } ?? stamp
            let filename = ext.isEmpty ? "\(stem).corrupt.\(tag)" : "\(stem).corrupt.\(tag).\(ext)"
            return parent.appendingPathComponent(filename)
        }
        var candidate = backupURL(suffix: nil)
        var counter = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = backupURL(suffix: "\(counter)")
            counter += 1
        }
        do {
            try fm.copyItem(at: fileURL, to: candidate)
            return candidate
        } catch {
            return nil
        }
    }
}
