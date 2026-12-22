import Foundation

public struct FolderStats: Sendable, Hashable {
    public var logicalBytes: Int64
    /// Differs from logical size for compressed, sparse and cloned files.
    public var allocatedBytes: Int64
    public var files: Int64
    public var subfolders: Int64
    public var newestModification: Date?
    public var calculated: Date
    public var durationMilliseconds: Int64
    public var incomplete: Bool

    public init(
        logicalBytes: Int64 = 0, allocatedBytes: Int64 = 0, files: Int64 = 0, subfolders: Int64 = 0,
        newestModification: Date? = nil, calculated: Date, durationMilliseconds: Int64 = 0, incomplete: Bool = false
    ) {
        self.logicalBytes = logicalBytes
        self.allocatedBytes = allocatedBytes
        self.files = files
        self.subfolders = subfolders
        self.newestModification = newestModification
        self.calculated = calculated
        self.durationMilliseconds = durationMilliseconds
        self.incomplete = incomplete
    }

    public static func apply(_ stats: [String: FolderStats], to entries: [FileEntry]) -> [FileEntry] {
        entries.map { entry in
            guard entry.isDirectory else { return entry }
            var updated = entry
            updated.folderStats = stats[FolderStatsStore.normalized(entry.name)]
            return updated
        }
    }
}
