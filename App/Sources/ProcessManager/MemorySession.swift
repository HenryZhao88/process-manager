import Foundation
import Observation
import AppKit

@MainActor
@Observable
public final class MemorySession {
    public enum Status: Equatable { case idle, attached, scanning, error }
    public private(set) var status: Status = .idle
    public private(set) var attachedPID: Int32?
    public private(set) var processName = ""
    public private(set) var resultCount = 0
    public private(set) var capped = false
    public var limitEnabled = false
    public var limit = 1_000_000
    public private(set) var resultPage: [ScanResult] = []
    public private(set) var frozen: [UInt64: String] = [:]
    public private(set) var errorMessage: String?
    public var valueType: MemValueType = .i32
    public var op: ScanOp = .exact

    private var client: MemoryClient?
    private var busy = false
    private var generation = 0

    public init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.detach() }
        }
    }

    public func attach(pid: Int32, name: String, makeClient: (Int32) throws -> MemoryClient) {
        generation += 1
        client?.close()
        frozen = [:]; capped = false; resultCount = 0; resultPage = []
        do {
            client = try makeClient(pid)
            attachedPID = pid; processName = name; status = .attached; errorMessage = nil
        } catch {
            client = nil
            status = .error
            errorMessage = (error as? MemoryError) == .attachFailed
                ? "Protected process — editing its memory requires disabling SIP."
                : "Attach failed: \(error)"
        }
    }
    private func reloadPage(offset: Int) async {
        guard let client else { return }
        let gen = generation
        let page = await Task.detached { (try? client.results(offset: offset, limit: 200)) ?? [] }.value
        guard gen == generation else { return }
        resultPage = page
    }

    public func loadPage(offset: Int) async {
        guard !busy else { return }
        busy = true
        let gen = generation
        await reloadPage(offset: offset)
        guard gen == generation else { return }
        busy = false
    }

    public func firstScan(value: String) async {
        guard let client, !busy else { return }
        busy = true
        let gen = generation
        status = .scanning
        let vt = valueType
        let lim = limitEnabled ? limit : 0
        let result: Result<(count: Int, capped: Bool), Error> =
            await Task.detached { do { return .success(try client.firstScan(type: vt, value: value, limit: lim)) }
                                  catch { return .failure(error) } }.value
        guard gen == generation else { return }
        switch result {
        case .success(let r): resultCount = r.count; capped = r.capped; status = .attached; errorMessage = nil
        case .failure(let e): status = .attached; errorMessage = "\(e)"
        }
        await reloadPage(offset: 0)
        guard gen == generation else { return }
        busy = false
    }

    public func nextScan(value: String?) async {
        guard let client, !busy else { return }
        busy = true
        let gen = generation
        status = .scanning
        let op = self.op; let v = value
        let result: Result<Int, Error> =
            await Task.detached { do { return .success(try client.nextScan(op: op, value: v)) }
                                  catch { return .failure(error) } }.value
        guard gen == generation else { return }
        switch result {
        case .success(let n): resultCount = n; status = .attached; errorMessage = nil
        case .failure(let e): status = .attached; errorMessage = "\(e)"
        }
        await reloadPage(offset: 0)
        guard gen == generation else { return }
        busy = false
    }

    public func write(address: UInt64, value: String) async {
        guard let client, !busy else { return }
        busy = true
        let gen = generation
        let vt = valueType
        let err: Error? = await Task.detached {
            do { try client.write(address: address, type: vt, value: value); return nil }
            catch { return error } }.value
        guard gen == generation else { return }
        errorMessage = err.map { "Write failed: \($0)" }
        await reloadPage(offset: 0)
        guard gen == generation else { return }
        busy = false
    }

    public func toggleFreeze(address: UInt64, value: String) async {
        guard let client, !busy else { return }
        busy = true
        let gen = generation
        let vt = valueType; let isFrozen = frozen[address] != nil
        let err: Error? = await Task.detached {
            do { if isFrozen { try client.unfreeze(address: address) }
                 else { try client.freeze(address: address, type: vt, value: value) }
                 return nil } catch { return error } }.value
        guard gen == generation else { return }
        if let err { errorMessage = "Freeze toggle failed: \(err)" }
        else { frozen[address] = isFrozen ? nil : value; errorMessage = nil }
        busy = false
    }
    /// Write the same value to every given address (serialized via the busy guard).
    public func writeAll(addresses: [UInt64], value: String) async {
        for a in addresses { await write(address: a, value: value) }
    }

    /// Freeze every given address not already frozen at `value`. If the helper's
    /// 256-slot table fills, `toggleFreeze` surfaces the `ERR frozenfull` error.
    public func freezeAll(addresses: [UInt64], value: String) async {
        for a in addresses where frozen[a] == nil { await toggleFreeze(address: a, value: value) }
    }

    public func detach() {
        generation += 1
        busy = false
        client?.close()
        client = nil; attachedPID = nil; status = .idle
        resultPage = []; resultCount = 0; frozen = [:]; capped = false; errorMessage = nil
    }
}
