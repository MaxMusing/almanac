import Foundation

/// Runs a program with fixed arguments (never through a shell), so tests can fake it.
protocol DriveProcessRunning: Sendable {
    func run(_ executable: URL, arguments: [String]) async throws -> DriveProcessOutput
}

struct DriveProcessOutput: Equatable, Sendable {
    var status: Int32
    var output: String
}

/// The real thing: `Process`, terminated if the task is cancelled.
struct SystemProcessRunner: DriveProcessRunning {
    func run(_ executable: URL, arguments: [String]) async throws -> DriveProcessOutput {
        let box = RunningProcess()
        let work = Task.detached(priority: .utility) { () throws -> DriveProcessOutput in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            guard try box.start(process) else { throw CancellationError() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try Task.checkCancellation()
            return DriveProcessOutput(status: process.terminationStatus, output: String(decoding: data.suffix(4_000), as: UTF8.self))
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            box.terminate()
            work.cancel()
        }
    }

    /// The process being run, so cancelling can stop it from another thread.
    private final class RunningProcess: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        /// Launches `process` unless it was already cancelled (false).
        func start(_ process: Process) throws -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else { return false }
            try process.run()
            self.process = process
            return true
        }

        func terminate() {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
            if process?.isRunning == true { process?.terminate() }
        }
    }
}

/// `Install Almanac.dmg` for an Almanac drive: a fresh disk image of the running app, made on
/// this Mac with `ditto --noqtn` and `hdiutil create`, so it carries no download flag and opens on
/// the other Mac without Gatekeeper's warning for downloaded apps. Never a copy of the DMG this
/// Mac downloaded, which may be flagged.
struct DriveDiskImage: Sendable {
    static let fileName = "Install Almanac.dmg"
    static let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
    static let ditto = URL(fileURLWithPath: "/usr/bin/ditto")

    enum Failure: Error, Equatable {
        case copyFailed(String)
        case imageFailed(String)

        var message: String {
            "The installer disk image couldn't be made, so the drive has your Library but not Almanac itself. Try again to add it."
        }
    }

    var runner: any DriveProcessRunning = SystemProcessRunner()

    /// Builds the image of `app` inside `workFolder` (made empty first) and returns it.
    func build(app: URL, in workFolder: URL) async throws -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: workFolder)
        let staging = workFolder.appendingPathComponent("Almanac", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let appCopy = staging.appendingPathComponent("Almanac.app", isDirectory: true)
        let copied = try await runner.run(Self.ditto, arguments: Self.dittoArguments(app: app, to: appCopy))
        guard copied.status == 0, fm.fileExists(atPath: appCopy.path) else { throw Failure.copyFailed(copied.output) }
        try fm.createSymbolicLink(
            at: staging.appendingPathComponent("Applications"), withDestinationURL: URL(fileURLWithPath: "/Applications"))
        let image = workFolder.appendingPathComponent("Almanac.dmg")
        let made = try await runner.run(Self.hdiutil, arguments: Self.hdiutilArguments(source: staging, image: image))
        guard made.status == 0, fm.fileExists(atPath: image.path) else { throw Failure.imageFailed(made.output) }
        return image
    }

    /// A copy of the app without the quarantine flag.
    static func dittoArguments(app: URL, to destination: URL) -> [String] {
        ["--noqtn", app.path, destination.path]
    }

    /// The same image `Scripts/release.sh` falls back to: compressed, HFS+, named Almanac.
    static func hdiutilArguments(source: URL, image: URL) -> [String] {
        ["create", "-volname", "Almanac", "-srcfolder", source.path, "-fs", "HFS+", "-format", "UDZO", "-ov", image.path]
    }

    /// Room the image takes while it's made and copied: about twice the app, with some to spare.
    static func estimatedBytes(app: URL) -> Int64 {
        2 * folderBytes(app) + 16_000_000
    }

    static func folderBytes(_ url: URL) -> Int64 {
        guard
            let files = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey], options: [])
        else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        return total
    }
}
