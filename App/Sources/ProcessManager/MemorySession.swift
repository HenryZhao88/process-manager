import Foundation
import Observation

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
    public init() {}

    public func attach(pid: Int32, name: String, makeClient: (Int32) throws -> MemoryClient) {
        client?.close()
        do {
            client = try makeClient(pid)
            attachedPID = pid; processName = name; status = .attached; errorMessage = nil
            resultCount = 0; resultPage = []
        } catch {
            status = .error
            errorMessage = (error as? MemoryError) == .attachFailed
                ? "Protected process — editing its memory requires disabling SIP."
                : "Attach failed: \(error)"
        }
    }
    public func firstScan(value: String) async {
        guard let client else { return }
        status = .scanning
        let vt = valueType
        let result: Result<(count: Int, capped: Bool), Error> =
            await Task.detached { do { return .success(try client.firstScan(type: vt, value: value)) }
                                  catch { return .failure(error) } }.value
        switch result {
        case .success(let r): resultCount = r.count; capped = r.capped; status = .attached; errorMessage = nil
        case .failure(let e): status = .attached; errorMessage = "\(e)"
        }
        await loadPage(offset: 0)
    }
    public func nextScan(value: String?) async {
        guard let client else { return }
        status = .scanning
        let op = self.op
        let result: Result<Int, Error> =
            await Task.detached { do { return .success(try client.nextScan(op: op, value: value)) }
                                  catch { return .failure(error) } }.value
        switch result {
        case .success(let count): resultCount = count; status = .attached; errorMessage = nil
        case .failure(let e): status = .attached; errorMessage = "\(e)"
        }
        await loadPage(offset: 0)
    }
    public func loadPage(offset: Int) async {
        guard let client else { return }
        let page: [ScanResult] =
            await Task.detached { (try? client.results(offset: offset, limit: 200)) ?? [] }.value
        resultPage = page
    }
    public func write(address: UInt64, value: String) async {
        do { try client?.write(address: address, type: valueType, value: value); errorMessage = nil }
        catch { errorMessage = "Write failed: \(error)" }
        await loadPage(offset: 0)
    }
    public func toggleFreeze(address: UInt64, value: String) async {
        guard let client else { return }
        do {
            if frozen[address] != nil { try client.unfreeze(address: address); frozen[address] = nil }
            else { try client.freeze(address: address, type: valueType, value: value); frozen[address] = value }
            errorMessage = nil
        } catch { errorMessage = "Freeze toggle failed: \(error)" }
    }
    public func detach() {
        client?.close()
        client = nil; attachedPID = nil; status = .idle; resultPage = []; resultCount = 0; frozen = [:]
    }
}
