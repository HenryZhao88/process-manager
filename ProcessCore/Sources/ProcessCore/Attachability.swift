/// macOS code-signing status flags relevant to `task_for_pid` attachability.
public enum CodeSignFlags {
    public static let platformBinary: UInt32 = 0x0400_0000  // Apple platform binary
    public static let hardenedRuntime: UInt32 = 0x0001_0000  // CS_RUNTIME
    public static let getTaskAllow: UInt32 = 0x0000_0004     // debuggable
}

/// A human-readable explanation of why a process can or can't be attached to by
/// the memory editor (with SIP on + the root helper), derived from its
/// code-signing flags.
public func attachabilityReason(flags: UInt32, attachable: Bool) -> String {
    if flags == 0 {
        return attachable ? "Attachable" : "Unknown — couldn't read the code signature"
    }
    if flags & CodeSignFlags.getTaskAllow != 0 {
        return "Attachable — debuggable (get-task-allow)"
    }
    if flags & CodeSignFlags.platformBinary != 0 {
        return "Not attachable — Apple platform binary (requires disabling SIP)"
    }
    if flags & CodeSignFlags.hardenedRuntime != 0 {
        return "Not attachable — hardened runtime (requires disabling SIP)"
    }
    return "Attachable — not hardened, not an Apple binary"
}
