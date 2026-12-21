import Foundation
import Testing
@testable import FennecCore

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func read(_ url: URL) throws -> String {
    String(decoding: try Data(contentsOf: url), as: UTF8.self)
}

private func names(in dir: TempDir) throws -> Set<String> {
    Set(try FileManager.default.contentsOfDirectory(atPath: dir.url.path))
}

private func shell(_ command: String, in dir: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = dir
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
}

struct ArchiveFormatTests {
    @Test(arguments: [
        ("a.zip", ArchiveFormat.zip, "a"),
        ("Photos.tar.gz", .tar, "Photos"),
        ("x.TGZ", .tar, "x"),
        ("x.tar.bz2", .tar, "x"),
        ("x.tbz2", .tar, "x"),
        ("x.tar.xz", .tar, "x"),
        ("x.tar", .tar, "x"),
        ("notes.txt.gz", .gzip, "notes.txt"),
        ("notes.txt.bz2", .bzip2, "notes.txt"),
    ])
    func matchesSuffix(name: String, format: ArchiveFormat, stem: String) {
        let match = ArchiveFormat.match(name)
        #expect(match?.format == format)
        #expect(match?.stem == stem)
    }

    @Test(arguments: ["notes.txt", ".zip", "zip", "a.zipx", "disk.dmg"])
    func ignoresOtherNames(name: String) {
        #expect(ArchiveFormat.match(name) == nil)
    }
}

struct CompressTests {
    @Test func oneItemBecomesNameDotZipAndRoundTrips() async throws {
        let dir = try TempDir()
        let folder = dir.url.appendingPathComponent("Project")
        try write("hello", to: folder.appendingPathComponent("a.txt"))

        let result = try await FileOperationRunner().compress([folder])
        let archive = dir.url.appendingPathComponent("Project.zip")
        #expect(result.placed == [archive])
        #expect(result.steps == [.created(archive)])

        try FileManager.default.removeItem(at: folder)
        let expanded = try await FileOperationRunner().expand([archive])
        #expect(expanded.placed.map(\.path) == [folder.path])
        #expect(try read(folder.appendingPathComponent("a.txt")) == "hello")
    }

    @Test func severalItemsBecomeArchiveDotZipWithItemsAtTheTop() async throws {
        let dir = try TempDir()
        try write("1", to: dir.url.appendingPathComponent("one.txt"))
        try write("2", to: dir.url.appendingPathComponent("two.txt"))

        let result = try await FileOperationRunner().compress([
            dir.url.appendingPathComponent("one.txt"), dir.url.appendingPathComponent("two.txt"),
        ])
        #expect(result.placed.map(\.lastPathComponent) == ["Archive.zip"])
        #expect(try names(in: dir) == ["one.txt", "two.txt", "Archive.zip"])

        let expanded = try await FileOperationRunner().expand(result.placed)
        let folder = dir.url.appendingPathComponent("Archive")
        #expect(expanded.placed.map(\.path) == [folder.path])
        #expect(try read(folder.appendingPathComponent("one.txt")) == "1")
        #expect(try read(folder.appendingPathComponent("two.txt")) == "2")
    }

    @Test func picksAFreeName() async throws {
        let dir = try TempDir()
        try write("x", to: dir.url.appendingPathComponent("a.txt"))
        try dir.file("a.txt.zip")

        let result = try await FileOperationRunner().compress([dir.url.appendingPathComponent("a.txt")])
        #expect(result.placed.map(\.lastPathComponent) == ["a.txt 2.zip"])
    }
}

struct ExpandTests {
    @Test func loneItemLandsNextToArchiveWithAFreeName() async throws {
        let dir = try TempDir()
        try write("x", to: dir.url.appendingPathComponent("src/report.txt"))
        try shell("cd src && zip -q ../bundle.zip report.txt", in: dir.url)
        try write("existing", to: dir.url.appendingPathComponent("report.txt"))

        let result = try await FileOperationRunner().expand([dir.url.appendingPathComponent("bundle.zip")])
        #expect(result.placed.map(\.lastPathComponent) == ["report 2.txt"])
        #expect(try read(result.placed[0]) == "x")
    }

    @Test func tarGzWithSeveralItemsLandsInAFolderNamedAfterIt() async throws {
        let dir = try TempDir()
        try write("1", to: dir.url.appendingPathComponent("src/a.txt"))
        try write("2", to: dir.url.appendingPathComponent("src/b.txt"))
        try shell("tar -czf Photos.tar.gz -C src a.txt b.txt", in: dir.url)

        let result = try await FileOperationRunner().expand([dir.url.appendingPathComponent("Photos.tar.gz")])
        let folder = dir.url.appendingPathComponent("Photos")
        #expect(result.placed.map(\.path) == [folder.path])
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["a.txt", "b.txt"])
    }

    @Test func singleGzipFileDecompresses() async throws {
        let dir = try TempDir()
        try write("plain", to: dir.url.appendingPathComponent("notes.txt"))
        try shell("gzip notes.txt", in: dir.url)

        let result = try await FileOperationRunner().expand([dir.url.appendingPathComponent("notes.txt.gz")])
        #expect(result.placed.map(\.lastPathComponent) == ["notes.txt"])
        #expect(try read(result.placed[0]) == "plain")
    }

    @Test func corruptArchiveThrowsAndLeavesNothingBehind() async throws {
        let dir = try TempDir()
        try write("not a zip", to: dir.url.appendingPathComponent("broken.zip"))

        await #expect {
            _ = try await FileOperationRunner().expand([dir.url.appendingPathComponent("broken.zip")])
        } throws: { error in
            if case FileOperationError.cannotExpand("broken.zip", _) = error { return true }
            return false
        }
        #expect(try names(in: dir) == ["broken.zip"])
    }

    @Test func undoTrashesTheExpandedItem() async throws {
        let dir = try TempDir()
        let trash = dir.url.appendingPathComponent(".test-trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let runner = FileOperationRunner(trash: { urls in
            try urls.map { url in
                let target = trash.appendingPathComponent(url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: target)
                return target
            }
        })
        try write("x", to: dir.url.appendingPathComponent("a.txt"))
        let archive = try await runner.compress([dir.url.appendingPathComponent("a.txt")])
        try runner.undo(archive.steps)
        #expect(try names(in: dir) == [".test-trash", "a.txt"])
    }
}
