import Foundation

/// File names for a batch of scans: `prefix0001.tif`, `prefix0002.tif`… starting at `start`, skipping every number
/// whose file already exists in any of the formats, so a scan never overwrites an earlier one.
public enum FileNames {
    public static func next(
        count: Int, prefix: String, start: Int, format: FileFormat, existing: Set<String>
    ) -> [String] {
        var taken = Set<String>()
        for name in existing {
            let base = (name as NSString).deletingPathExtension.lowercased()
            taken.insert(base)
        }
        var out: [String] = []
        var n = max(start, 0)
        while out.count < count {
            let base = prefix + String(format: "%04d", n)
            if !taken.contains(base.lowercased()) {
                out.append(base)
                taken.insert(base.lowercased())
            }
            n += 1
        }
        return out
    }

    /// The names already in a folder (empty if it does not exist yet).
    public static func existing(in folder: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }
}
