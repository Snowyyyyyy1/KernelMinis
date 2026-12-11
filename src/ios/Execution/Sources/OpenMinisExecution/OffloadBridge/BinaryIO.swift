/**
 * [INPUT]: depends on Foundation Data and os OSAllocatedUnfairLock
 * [OUTPUT]: exports binary stream protocols, memory stream implementations, and stream copy helpers
 * [POS]: binary-safe stdio vocabulary for Execution/OffloadBridge; adapters connect these protocols to SwiptermKit pipes or legacy file descriptors
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import os

public enum OffloadStreamError: Error, Equatable, Sendable {
    case closed
    case invalidUTF8
}

/// A binary-safe input stream. `nil` means EOF. Implementations must not
/// transcode bytes through String and must preserve ordering and backpressure.
public protocol OffloadBinaryInputStream: Sendable {
    func read() async throws -> Data?
    func close()
}

/// A binary-safe output stream. `write` completes only after all bytes were
/// accepted by the downstream transport.
public protocol OffloadBinaryOutputStream: Sendable {
    func write(_ data: Data) async throws
    func close()
}

public extension OffloadBinaryOutputStream {
    func writeUTF8(_ string: String) async throws {
        try await write(Data(string.utf8))
    }
}

/// Input stream that is already at EOF.
public struct EmptyOffloadInputStream: OffloadBinaryInputStream {
    public init() {}
    public func read() async throws -> Data? { nil }
    public func close() {}
}

/// Simple memory-backed input used by tests and by migration adapters that
/// must inject fixed stdin payloads. It is binary-safe but does not provide
/// streaming backpressure beyond chunk boundaries.
public final class MemoryOffloadInputStream: OffloadBinaryInputStream, @unchecked Sendable {
    private struct State {
        var chunks: [Data]
        var closed = false
    }

    private let state: OSAllocatedUnfairLock<State>

    public init(_ data: Data = Data()) {
        state = OSAllocatedUnfairLock(initialState: State(chunks: data.isEmpty ? [] : [data]))
    }

    public init(chunks: [Data]) {
        state = OSAllocatedUnfairLock(initialState: State(chunks: chunks))
    }

    public func read() async throws -> Data? {
        state.withLock { state in
            if state.closed || state.chunks.isEmpty {
                return nil
            }
            return state.chunks.removeFirst()
        }
    }

    public func close() {
        state.withLock { state in
            state.closed = true
            state.chunks.removeAll()
        }
    }
}

/// Memory-backed output used by tests. Bytes are never coerced to UTF-8.
public final class MemoryOffloadOutputStream: OffloadBinaryOutputStream, @unchecked Sendable {
    private struct State {
        var storage = Data()
        var closed = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var data: Data {
        state.withLock { $0.storage }
    }

    public var byteCount: Int {
        state.withLock { $0.storage }.count
    }

    public func write(_ data: Data) async throws {
        try state.withLock { state in
            if state.closed {
                throw OffloadStreamError.closed
            }
            state.storage.append(data)
        }
    }

    public func close() {
        state.withLock { $0.closed = true }
    }
}

public enum OffloadStreamCopy {
    /// Copy until input EOF. The input is closed only if `closeInput` is true;
    /// the output is left open so callers can coordinate EOF ordering.
    @discardableResult
    public static func copy(
        from input: any OffloadBinaryInputStream,
        to output: any OffloadBinaryOutputStream,
        closeInput: Bool = false
    ) async throws -> UInt64 {
        var total: UInt64 = 0
        while let chunk = try await input.read() {
            if !chunk.isEmpty {
                try await output.write(chunk)
                total += UInt64(chunk.count)
            }
        }
        if closeInput {
            input.close()
        }
        return total
    }
}
