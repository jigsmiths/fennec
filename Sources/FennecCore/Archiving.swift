import Foundation

/// The archive kinds Fennec expands. Like Archive Utility, it matches on the file name.
public enum ArchiveFormat: Sendable, Equatable {
    case zip
    /// A tar file, plain or compressed with gzip, bzip2 or xz.
    case tar
    /// A single gzip-compressed file.
    case gzip
    /// A single bzip2-compressed file.
    case bzip2

    private static let suffixes: [(suffix: String, format: ArchiveFormat)] = [
        (".tar.gz", .tar), (".tar.bz2", .tar), (".tar.xz", .tar),
        (".tgz", .tar), (".tbz2", .tar), (".tbz", .tar), (".txz", .tar), (".tar", .tar),
        (".zip", .zip), (".gz", .gzip), (".bz2", .bzip2),
    ]

    public init?(url: URL) {
        guard let match = Self.match(url.lastPathComponent) else { return nil }
        self = match.format
    }

    static func match(_ name: String) -> (format: ArchiveFormat, stem: String)? {
        let lower = name.lowercased()
        let longest = suffixes
            .filter { lower.hasSuffix($0.suffix) && lower.count > $0.suffix.count }
            .max { $0.suffix.count < $1.suffix.count }
        return longest.map { ($0.format, String(name.dropLast($0.suffix.count))) }
    }
}

extension FileOperationRunner {
    /// Like Finder, makes "name.zip" from one item or "Archive.zip" from several, next to the first item.
    public func compress(
        _ sources: [URL],
        progress: @escaping @Sendable (OperationProgress) -> Void = { _ in },
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> TransferResult {
        guard let first = sources.first else { return TransferResult() }
        let name = sources.count == 1 ? first.lastPathComponent + ".zip" : "Archive.zip"
        let parent = first.deletingLastPathComponent()
        let size = try await BlockingIO.run {
            sources.reduce(into: (bytes: Int64(0), files: 0)) { sum, url in
                let size = FileItem.measure(url)
                sum.bytes += size.bytes
                sum.files += size.files
            }
        }
        let tracker = ProgressTracker(totalBytes: size.bytes, totalItems: size.files, report: progress)
        tracker.startItem(name: name, bytes: size.bytes, files: size.files)

        let placed = try await BlockingIO.run {
            try Self.withScratchDirectory(preferringVolumeOf: parent) { work in
                let archive = work.appendingPathComponent(name)
                let source: URL
                var options = ["-c", "-k", "--sequesterRsrc"]
                if sources.count == 1 {
                    source = first
                    options.append("--keepParent")
                } else {
                    // ditto archives only one source, so clone the items into one folder first.
                    source = work.appendingPathComponent("Archive", isDirectory: true)
                    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
                    for item in sources {
                        try FileManager.default.copyItem(
                            at: item, to: source.appendingPathComponent(item.lastPathComponent))
                    }
                }
                do {
                    try Subprocess.run("/usr/bin/ditto", options + [source.path, archive.path],
                                       work: work, isCancelled: isCancelled)
                } catch let failure as Subprocess.Failure {
                    throw FileOperationError.cannotCompress(name, reason: failure.message)
                }
                let target = UniqueName.available(for: name, in: parent)
                try FileManager.default.moveItem(at: archive, to: target)
                return target
            }
        }
        tracker.finishAll()
        return TransferResult(steps: [.created(placed)], placed: [placed])
    }

    /// Like Archive Utility, puts one top-level item next to the archive, or several in a folder named after it.
    public func expand(
        _ archives: [URL],
        progress: @escaping @Sendable (OperationProgress) -> Void = { _ in },
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) async throws -> TransferResult {
        let sizes = try await BlockingIO.run { archives.map { FileItem.measure($0).bytes } }
        let tracker = ProgressTracker(
            totalBytes: sizes.reduce(0, +), totalItems: archives.count, report: progress)
        var result = TransferResult()
        for (archive, bytes) in zip(archives, sizes) {
            if isCancelled() || Task.isCancelled { throw FileOperationError.cancelled }
            tracker.startItem(name: archive.lastPathComponent, bytes: bytes, files: 1)
            let placed = try await BlockingIO.run { try Self.expand(archive, isCancelled: isCancelled) }
            result.steps.append(.created(placed))
            result.placed.append(placed)
            tracker.finishItem()
        }
        return result
    }

    private static func expand(_ archive: URL, isCancelled: @escaping @Sendable () -> Bool) throws -> URL {
        let name = archive.lastPathComponent
        guard let (format, stem) = ArchiveFormat.match(name) else {
            throw FileOperationError.cannotExpand(name, reason: "Fennec doesn't recognise this kind of archive.")
        }
        let parent = archive.deletingLastPathComponent()
        return try withScratchDirectory(preferringVolumeOf: parent) { work in
            let contents = work.appendingPathComponent(stem, isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: false)
            do {
                switch format {
                case .zip:
                    try Subprocess.run("/usr/bin/ditto", ["-x", "-k", archive.path, contents.path],
                                       work: work, isCancelled: isCancelled)
                case .tar:
                    try Subprocess.run("/usr/bin/bsdtar", ["-x", "-f", archive.path, "-C", contents.path],
                                       work: work, isCancelled: isCancelled)
                case .gzip:
                    try Subprocess.run("/usr/bin/gzip", ["-d", "-c", archive.path],
                                       output: contents.appendingPathComponent(stem),
                                       work: work, isCancelled: isCancelled)
                case .bzip2:
                    try Subprocess.run("/usr/bin/bzip2", ["-d", "-c", archive.path],
                                       output: contents.appendingPathComponent(stem),
                                       work: work, isCancelled: isCancelled)
                }
            } catch let failure as Subprocess.Failure {
                throw FileOperationError.cannotExpand(name, reason: failure.message)
            }
            let items = try FileManager.default.contentsOfDirectory(atPath: contents.path)
            let expanded = items.count == 1 ? contents.appendingPathComponent(items[0]) : contents
            let target = UniqueName.available(for: expanded.lastPathComponent, in: parent)
            try FileManager.default.moveItem(at: expanded, to: target)
            return target
        }
    }

    private static func withScratchDirectory<T>(preferringVolumeOf folder: URL, _ body: (URL) throws -> T) throws -> T {
        let work: URL
        if let replacement = try? FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true) {
            work = replacement
        } else {
            work = FileManager.default.temporaryDirectory
                .appendingPathComponent("fennec-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: work) }
        return try body(work)
    }
}

enum Subprocess {
    struct Failure: Error {
        let message: String
    }

    // stderr goes to a file because a process blocks when it writes to a full pipe that nobody reads.
    static func run(
        _ tool: String, _ arguments: [String], output: URL? = nil, work: URL,
        isCancelled: @Sendable () -> Bool
    ) throws {
        let errorLog = work.appendingPathComponent("stderr-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: errorLog.path, contents: nil)
        let errors = try FileHandle(forWritingTo: errorLog)
        defer { try? errors.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = errors
        var outputHandle: FileHandle?
        if let output {
            FileManager.default.createFile(atPath: output.path, contents: nil)
            outputHandle = try FileHandle(forWritingTo: output)
            process.standardOutput = outputHandle
        } else {
            process.standardOutput = FileHandle.nullDevice
        }
        defer { try? outputHandle?.close() }

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        while exited.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
            if isCancelled() {
                process.terminate()
                exited.wait()
                throw FileOperationError.cancelled
            }
        }
        guard process.terminationStatus == 0 else {
            let log = (try? String(contentsOf: errorLog, encoding: .utf8)) ?? ""
            let lastLine = log.split(whereSeparator: \.isNewline).last.map(String.init)
            throw Failure(message: lastLine ?? "\(tool) exited with status \(process.terminationStatus).")
        }
    }
}
