import Foundation

public enum MemValueType: String, CaseIterable, Sendable {
    case i8, i16, i32, i64, f32, f64, str, bytes
    public var label: String {
        switch self {
        case .i8: "Int8"; case .i16: "Int16"; case .i32: "Int32"; case .i64: "Int64"
        case .f32: "Float"; case .f64: "Double"; case .str: "String"; case .bytes: "Bytes"
        }
    }
    public var isNumeric: Bool { self != .str && self != .bytes }
}

public enum ScanOp: String, CaseIterable, Sendable {
    case exact, changed, unchanged, increased, decreased
}

public struct ScanResult: Identifiable, Sendable, Equatable {
    public let address: UInt64
    public let value: String
    public var id: UInt64 { address }
}

public enum MemoryError: Error, Equatable {
    case attachFailed, helperMissing, protocolError(String)
}

public protocol HelperChannel: Sendable {
    func send(_ line: String) throws
    func recvLine() throws -> String
    func close()
}
