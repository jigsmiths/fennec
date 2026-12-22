import Foundation
import Testing
@testable import FennecCore

@Suite struct FolderWalkerTests {
    private func walk(_ url: URL) throws -> [String: FolderStats] {
        let walk = try FolderWalker.walk(url)
        var paths: [String] = []
        for folder in walk.folders {
            guard let parent = folder.parent else {
                paths.append("")
                continue
            }
            paths.append((paths[parent].isEmpty ? "" : paths[parent] + "/") + folder.name)
        }
        return Dictionary(uniqueKeysWithValues: zip(paths, walk.folders.map(\.stats)))
    }

    @Test func totalsEveryFolderFromItsContents() throws {
        let dir = try TempDir()
        try dir.folder("sub/deep")
        try dir.file("a.txt", bytes: 5)
        try dir.file("sub/b.txt", bytes: 10)
        try dir.file("sub/deep/c.txt", bytes: 20)

        let stats = try walk(dir.url)

        #expect(stats.keys.sorted() == ["", "sub", "sub/deep"])
        #expect(stats[""]?.logicalBytes == 35)
        #expect(stats[""]?.files == 3)
        #expect(stats[""]?.subfolders == 2)
        #expect(stats["sub"]?.logicalBytes == 30)
        #expect(stats["sub"]?.files == 2)
        #expect(stats["sub"]?.subfolders == 1)
        #expect(stats["sub/deep"]?.logicalBytes == 20)
        #expect(stats["sub/deep"]?.subfolders == 0)
        #expect(try #require(stats[""]?.allocatedBytes) > 0)
        #expect(stats[""]?.incomplete == false)
    }

    @Test func listsParentsBeforeChildren() throws {
        let dir = try TempDir()
        try dir.folder("a/b/c")
        try dir.folder("d")

        let walk = try FolderWalker.walk(dir.url)

        #expect(walk.folders.first?.parent == nil)
        for (index, folder) in walk.folders.enumerated().dropFirst() {
            #expect(try #require(folder.parent) < index)
        }
    }

    @Test func countsHiddenFiles() throws {
        let dir = try TempDir()
        try dir.file(".env", bytes: 4)
        try dir.folder(".config")
        try dir.file(".config/settings.json", bytes: 6)

        let stats = try walk(dir.url)

        #expect(stats[""]?.logicalBytes == 10)
        #expect(stats[".config"]?.files == 1)
    }

    @Test func doesNotFollowSymlinks() throws {
        let outside = try TempDir()
        try outside.file("big.bin", bytes: 10_000)
        let dir = try TempDir()
        try FileManager.default.createSymbolicLink(
            at: dir.url.appendingPathComponent("Link"), withDestinationURL: outside.url)

        let stats = try walk(dir.url)

        #expect(stats.keys.sorted() == [""])
        #expect(stats[""]?.files == 1)
        #expect(try #require(stats[""]?.logicalBytes) < 10_000)
    }

    @Test func recordsPackagesButNotTheFoldersInside() throws {
        let dir = try TempDir()
        try dir.folder("Tool.app/Contents/MacOS")
        try dir.file("Tool.app/Contents/MacOS/tool", bytes: 7)

        let stats = try walk(dir.url)

        #expect(stats.keys.sorted() == ["", "Tool.app"])
        #expect(stats["Tool.app"]?.logicalBytes == 7)
        #expect(stats["Tool.app"]?.subfolders == 2)
        #expect(stats[""]?.logicalBytes == 7)
    }

    @Test func walkingAPackageRecordsOnlyThePackage() throws {
        let dir = try TempDir()
        try dir.folder("Tool.app/Contents/MacOS")
        try dir.file("Tool.app/Contents/MacOS/tool", bytes: 7)

        let stats = try walk(dir.url.appendingPathComponent("Tool.app"))

        #expect(stats.keys.sorted() == [""])
        #expect(stats[""]?.logicalBytes == 7)
    }

    @Test func tracksTheNewestModificationInside() throws {
        let dir = try TempDir()
        try dir.folder("sub")
        try dir.file("sub/new.txt")
        let date = Date(timeIntervalSince1970: 2_000_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: date], ofItemAtPath: dir.url.appendingPathComponent("sub/new.txt").path)

        let stats = try walk(dir.url)

        #expect(stats[""]?.newestModification == date)
        #expect(stats["sub"]?.newestModification == date)
    }

    @Test func marksFoldersItCannotReadAsIncomplete() throws {
        let dir = try TempDir()
        try dir.folder("locked")
        try dir.file("locked/secret.txt", bytes: 3)
        let locked = dir.url.appendingPathComponent("locked").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }

        let stats = try walk(dir.url)

        #expect(stats["locked"]?.incomplete == true)
        #expect(stats[""]?.incomplete == true)
        #expect(stats[""]?.logicalBytes == 0)
    }

    @Test func reportsProgressAsItGoes() throws {
        let dir = try TempDir()
        try dir.folder("a/b")
        try dir.file("top.txt", bytes: 1)
        try dir.file("a/one.txt", bytes: 10)
        try dir.file("a/b/two.txt", bytes: 100)

        var reports: [FolderWalker.Progress] = []
        _ = try FolderWalker.walk(dir.url, progressInterval: .zero) { reports.append($0) }

        #expect(reports.map(\.folder) == ["", "a", "a/b"])
        #expect(reports.map(\.files) == [1, 2, 3])
        #expect(reports.last?.bytes == 111)
    }

    @Test func progressFractionIsCappedBelowDone() {
        let halfway = FolderWalker.Progress(files: 50, bytes: 0, folder: "")
        let past = FolderWalker.Progress(files: 150, bytes: 0, folder: "")

        #expect(halfway.fraction(ofExpected: 100) == 0.5)
        #expect(past.fraction(ofExpected: 100) == FolderWalker.Progress.maxFractionBeforeDone)
        #expect(halfway.fraction(ofExpected: nil) == nil)
        #expect(halfway.fraction(ofExpected: 0) == nil)
    }

    @Test func stopsWhenCancelled() throws {
        let dir = try TempDir()
        try dir.folder("a/b")

        var checks = 0
        #expect(throws: CancellationError.self) {
            try FolderWalker.walk(dir.url) { checks += 1; return checks > 1 }
        }
    }

    @Test func readerFlagsMountPoints() throws {
        var dev: BulkReader.Entry?
        _ = BulkReader(details: true).list("/") { entry in
            if entry.name == "dev" { dev = entry }
            return true
        }

        #expect(try #require(dev?.details).isMountPoint)
    }
}
