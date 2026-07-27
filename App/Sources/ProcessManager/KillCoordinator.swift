import Foundation
import Observation
import ProcessCore

/// Terminates processes. Own-user processes are killed in-process via
/// `DirectKiller` (`kill(2)`). For root / other-user processes — which the
/// unprivileged GUI cannot signal — it shells out to the setuid-root `pmhelper`
/// CLI (bundled at `Contents/Helpers/pmhelper`). macOS forbids setuid GUI apps,
/// so this split (normal GUI + tiny setuid CLI helper) is how we get root power.
@MainActor
@Observable
final class KillCoordinator {
    var lastError: String?
    private let killer: Killer = DirectKiller()

    /// URL of the bundled setuid helper.
    static var helperURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/pmhelper")
    }

    /// True when the helper exists and is setuid-root — i.e. full control is available.
    static var helperReady: Bool {
        let path = helperURL.path
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        return st.st_uid == 0 && (st.st_mode & S_ISUID) != 0
    }

    func kill(_ snapshot: ProcSnapshot, signal: KillSignal) async {
        do {
            do {
                try await killer.terminate(pid: snapshot.pid, signal: signal)
            } catch KillError.permissionDenied {
                // Root / other-user process: route through the setuid helper.
                try killViaHelper(pid: snapshot.pid, signal: signal)
            }
            lastError = nil
        } catch KillError.noSuchProcess {
            lastError = nil // already gone
        } catch {
            lastError = "Failed to kill \(snapshot.name) (\(snapshot.pid)): \(error). "
                + (Self.helperReady ? "" : "Run ./scripts/install.sh to enable killing root processes.")
        }
    }

    private func killViaHelper(pid: Int32, signal: KillSignal) throws {
        let helper = Self.helperURL
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw KillError.permissionDenied
        }
        let proc = Process()
        proc.executableURL = helper
        proc.arguments = ["kill", "\(pid)", "\(signal.rawValue)"]
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw KillError.failed(proc.terminationStatus)
        }
    }
}
