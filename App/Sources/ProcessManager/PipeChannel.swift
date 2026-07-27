import Foundation

/// Owns a `pmhelper mem <pid>` process and speaks the line protocol over pipes.
public final class PipeChannel: HelperChannel, @unchecked Sendable {
    private let proc = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private var buffer = Data()

    public init(pid: Int32) throws {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/pmhelper")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw MemoryError.helperMissing }
        proc.executableURL = helper
        proc.arguments = ["mem", "\(pid)"]
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        try proc.run()
        let first = try recvLine()
        if first.hasPrefix("ERR attach") { throw MemoryError.attachFailed }
        guard first.hasPrefix("OK") else { throw MemoryError.protocolError(first) }
    }
    public func send(_ line: String) throws {
        stdinPipe.fileHandleForWriting.write(Data((line + "\n").utf8))
    }
    public func recvLine() throws -> String {
        while !buffer.contains(0x0A) {
            let chunk = stdoutPipe.fileHandleForReading.availableData
            if chunk.isEmpty { throw MemoryError.protocolError("helper closed") }
            buffer.append(chunk)
        }
        let idx = buffer.firstIndex(of: 0x0A)!
        let line = String(decoding: buffer[..<idx], as: UTF8.self)
        buffer.removeSubrange(...idx)
        return line
    }
    public func stop() { try? send("quit"); proc.terminate() }
}
