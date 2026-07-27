import Foundation

public final class MemoryClient: Sendable {
    private let ch: HelperChannel
    public init(channel: HelperChannel) { self.ch = channel }

    private func expectOK(_ line: String) throws -> String {
        if line.hasPrefix("OK") { return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
        throw MemoryError.protocolError(line)
    }

    public func firstScan(type: MemValueType, value: String, limit: Int = 0) throws -> (count: Int, capped: Bool) {
        let cmd = limit > 0 ? "scan first \(type.rawValue) \(value) \(limit)"
                            : "scan first \(type.rawValue) \(value)"
        try ch.send(cmd)
        let rest = try expectOK(try ch.recvLine())
        let parts = rest.split(separator: " ")
        let count = Int(parts.first ?? "0") ?? 0
        return (count, rest.contains("CAPPED"))
    }
    public func nextScan(op: ScanOp, value: String?) throws -> Int {
        if op == .exact, let v = value { try ch.send("scan next exact \(v)") }
        else { try ch.send("scan next \(op.rawValue)") }
        let rest = try expectOK(try ch.recvLine())
        return Int(rest.split(separator: " ").first ?? "0") ?? 0
    }
    public func results(offset: Int, limit: Int) throws -> [ScanResult] {
        try ch.send("results \(offset) \(limit)")
        let header = try ch.recvLine()
        guard header.hasPrefix("RES ") else { throw MemoryError.protocolError(header) }
        let n = Int(header.dropFirst(4)) ?? 0
        var out: [ScanResult] = []
        for _ in 0..<n {
            let line = try ch.recvLine()
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[0].hasPrefix("0x"),
                  let addr = UInt64(parts[0].dropFirst(2), radix: 16) else {
                throw MemoryError.protocolError(line)
            }
            out.append(ScanResult(address: addr, value: String(parts[1])))
        }
        return out
    }
    public func write(address: UInt64, type: MemValueType, value: String) throws {
        try ch.send("write 0x\(String(address, radix: 16)) \(type.rawValue) \(value)")
        _ = try expectOK(try ch.recvLine())
    }
    public func freeze(address: UInt64, type: MemValueType, value: String) throws {
        try ch.send("freeze 0x\(String(address, radix: 16)) \(type.rawValue) \(value)")
        _ = try expectOK(try ch.recvLine())
    }
    public func unfreeze(address: UInt64) throws {
        try ch.send("unfreeze 0x\(String(address, radix: 16))")
        _ = try expectOK(try ch.recvLine())
    }
    public func close() { ch.close() }
}
