/**
 * [INPUT]: depends on Foundation NSLock and Data
 * [OUTPUT]: provides MergedLineCallback
 * [POS]: internal lock-protected merged stdout/stderr line callback state for OpenMinis/Execution
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

/// Serializes chunk processing for the compatibility merged-line callback.
/// Pipe pumps are concurrent, so the lock makes callback emission ordered with
/// respect to the splitter even though no cross-pipe temporal ordering can be
/// stronger than observation order.
final class MergedLineCallback: @unchecked Sendable {
    private let lock = NSLock()
    private var splitter = UTF8LineSplitter()
    private let callback: @Sendable (String) -> Void

    init(callback: @escaping @Sendable (String) -> Void) {
        self.callback = callback
    }

    func append(_ chunk: Data) {
        lock.lock()
        let lines = splitter.append(chunk)
        lock.unlock()
        for line in lines {
            callback(line)
        }
    }

    func finish() {
        lock.lock()
        let lines = splitter.finish()
        lock.unlock()
        for line in lines {
            callback(line)
        }
    }
}
