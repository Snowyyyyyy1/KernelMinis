/**
 * [INPUT]: depends on Foundation NSObject/NSLock
 * [OUTPUT]: exports MinisExecutionMigrationSeam to Swift and Objective-C
 * [POS]: migration feature seam in src/ios/Execution; Swipterm coordinator marks the new backend active and ISHKernel consults it before legacy offload registration
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation

@objc(MinisExecutionMigrationSeam)
public final class MinisExecutionMigrationSeam: NSObject {
    private static let stateLock = NSLock()
    nonisolated(unsafe) private static var swiptermActive = false

    @objc public class func setSwiptermExecutionActive(_ active: Bool) {
        stateLock.lock()
        swiptermActive = active
        stateLock.unlock()
    }

    @objc public class func isSwiptermExecutionActive() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return swiptermActive
    }

    /// Objective-C-readable negative form used by the narrow legacy ISH seam.
    @objc public class func shouldRegisterLegacyISHOffloads() -> Bool {
        !isSwiptermExecutionActive()
    }
}
