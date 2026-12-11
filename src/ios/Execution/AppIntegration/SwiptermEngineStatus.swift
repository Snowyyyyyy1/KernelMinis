/**
 * [INPUT]: depends on SwiptermKit LinuxRuntime for the JIT switches and the AOT block statistics
 * [OUTPUT]: exports SwiptermEngineStatus.snapshot(), a plain dictionary of the execution engine's code-generation state
 * [POS]: read-only view of how fast guest code can run (AOT blocks linked into the app, JIT preparation); the debug RPC and the Rootfs settings page read it, nothing writes through it
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
import Foundation
import SwiptermKit

enum SwiptermEngineStatus {
    static func snapshot() -> [String: Any] {
        let aot = LinuxRuntime.aotStatistics
        return [
            "aotEnabled": LinuxRuntime.isAOTEnabled,
            "aotTablePages": aot.tablePages,
            "aotTableBlocks": aot.tableBlocks,
            "aotDecodedPages": aot.decodedPages,
            "aotBoundPages": aot.boundPages,
            "aotBoundBlocks": aot.boundBlocks,
            "aotJitCompiledBlocks": aot.jitBlocks,
            "aotTableState": String(describing: LinuxRuntime.aotTableState),
            "jitPrepared": LinuxRuntime.isJITPrepared,
            "jitEnabled": LinuxRuntime.isJITEnabled,
        ]
    }
}
