/**
 * [INPUT]: depends on DebugOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides minis-debug and DEBUG minis-hangtest registration, legacy handler, and abort hook declarations
 * [POS]: public interface for debug offloads within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  DebugOffload.h
//  MinisApp
//
//  Native offload handler for `minis-debug`. RPC-backed subcommands are
//  Debug-build-only (they route through DebugLocalDispatch, compiled out in
//  Release). The `logs` subcommand reads the app's own runtime log in-process
//  and is available in ALL builds (T-ios-minis-debug-logs-oslogstore), so the
//  handler is registered unconditionally.
//

#ifndef DebugOffload_h
#define DebugOffload_h

#include <stdbool.h>


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int debug_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

#if DEBUG
/// DEBUG-only cancellation-test handler and abort hook exported for
/// OffloadBridge migration bindings.
int hangtest_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);
bool hangtest_abort_requested(int sig);
#endif

/// Register the minis-debug native handler. Registered in every build so the
/// Release-safe `logs` subcommand is reachable; RPC subcommands self-report as
/// DEBUG-only at dispatch time.
void debug_offload_register(void);

#endif /* DebugOffload_h */
