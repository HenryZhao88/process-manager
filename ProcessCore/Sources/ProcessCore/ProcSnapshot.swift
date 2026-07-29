import Foundation

public struct ProcID: Hashable, Sendable {
    public let pid: Int32
    public let startTime: TimeInterval
    public init(pid: Int32, startTime: TimeInterval) { self.pid = pid; self.startTime = startTime }
}

public struct ProcSnapshot: Sendable, Equatable {
    public let pid: Int32
    public let ppid: Int32
    public let uid: UInt32
    public let name: String
    public let path: String
    public let cpuNanos: UInt64
    public let residentBytes: UInt64
    public let threadCount: UInt32
    public let status: UInt32
    public let startTime: TimeInterval
    public let taskInfoValid: Bool
    /// True if the memory editor can attach to this process with SIP on (not a
    /// platform/hardened binary, or has get-task-allow).
    public let attachable: Bool
    /// Raw code-signing status flags (0 if unreadable); used to explain the
    /// attachability reason.
    public let codeSignFlags: UInt32

    public init(pid: Int32, ppid: Int32, uid: UInt32, name: String, path: String,
                cpuNanos: UInt64, residentBytes: UInt64, threadCount: UInt32,
                status: UInt32, startTime: TimeInterval, taskInfoValid: Bool = true,
                attachable: Bool = true, codeSignFlags: UInt32 = 0) {
        self.pid = pid; self.ppid = ppid; self.uid = uid; self.name = name
        self.path = path; self.cpuNanos = cpuNanos; self.residentBytes = residentBytes
        self.threadCount = threadCount; self.status = status; self.startTime = startTime
        self.taskInfoValid = taskInfoValid; self.attachable = attachable
        self.codeSignFlags = codeSignFlags
    }

    public var id: ProcID { ProcID(pid: pid, startTime: startTime) }
}
