import Foundation
import Observation
import ProcessCore

/// Terminates processes via `kill(2)`. Because the app runs as root (setuid
/// launcher), `DirectKiller` succeeds against ANY process — no helper/XPC or
/// ownership routing is needed. A `permissionDenied` only occurs when the app
/// was launched WITHOUT the setuid step (e.g. run from Xcode as your user),
/// which is a useful dev-mode signal.
@MainActor
@Observable
final class KillCoordinator {
    var lastError: String?
    private let killer: Killer = DirectKiller()

    func kill(_ snapshot: ProcSnapshot, signal: KillSignal) async {
        do {
            try await killer.terminate(pid: snapshot.pid, signal: signal)
            lastError = nil
        } catch KillError.permissionDenied {
            lastError = "Permission denied killing \(snapshot.name) (\(snapshot.pid)). "
                + "The app must run as root — run scripts/install.sh and launch it from the Dock."
        } catch KillError.noSuchProcess {
            lastError = nil // already gone
        } catch {
            lastError = "Failed to kill \(snapshot.name) (\(snapshot.pid)): \(error)"
        }
    }
}
