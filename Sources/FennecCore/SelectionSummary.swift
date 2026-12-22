import Foundation

public enum SelectionSummary {
    public static func describe(_ entries: [FileEntry]) -> String {
        let folders = entries.filter(\.isBrowsable).count
        let files = entries.count - folders
        let sizes = entries.compactMap(\.displaySize)
        let folderCount = "\(folders) folder\(folders == 1 ? "" : "s")"
        if files == 0, sizes.isEmpty { return folderCount }

        var count = files == 0 ? folderCount : "\(entries.count) item\(entries.count == 1 ? "" : "s")"
        if files > 0, folders > 0 { count += " (\(folderCount))" }
        return "\(count), \(FileFormatting.bytes(sizes.reduce(0, +)))"
    }
}
