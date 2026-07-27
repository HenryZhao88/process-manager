import Foundation

public enum KillSignal: Int32, Sendable { case term = 15, kill = 9 }

public enum KillError: Error, Equatable, Sendable {
    case permissionDenied, noSuchProcess, failed(Int32)
}

public protocol Killer: Sendable {
    func terminate(pid: Int32, signal: KillSignal) async throws
}

public struct DirectKiller: Killer {
    public init() {}
    public func terminate(pid: Int32, signal: KillSignal) async throws {
        if kill(pid, signal.rawValue) == 0 { return }
        switch errno {
        case EPERM: throw KillError.permissionDenied
        case ESRCH: throw KillError.noSuchProcess
        default:    throw KillError.failed(errno)
        }
    }
}

public func isOwnUser(_ uid: UInt32) -> Bool { uid == getuid() }
