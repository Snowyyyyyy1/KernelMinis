//
//  BrowserUseOffload.h
//  MinisApp
//

/**
 * [INPUT]: depends on the C bool type and Objective-C block syntax
 * [OUTPUT]: provides the minis-browser-use registration, legacy handler, explicit-session handler, and cancellation-check type
 * [POS]: the public migration surface of the browser-use offload; BrowserUseOffload.m supplies the implementation
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

#ifndef BrowserUseOffload_h
#define BrowserUseOffload_h

#include <stdbool.h>

/// Returns true when the migration bridge has cancelled this invocation.
typedef bool (^BrowserUseOffloadCancellationCheck)(void);

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0]. The non-explicit entry retains the iSH fs_context
/// compatibility path and must not be used for migrated registrations.
int browser_use_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Explicit-context migration entry point. `caller_session_id` is the exact
/// invoking session (NULL means deliberately sessionless); no fs_context or
/// process-global mounted-session state is consulted.
int browser_use_handler_explicit_session(int argc, char **argv,
                                         int stdin_fd, int stdout_fd, int stderr_fd,
                                         const char *caller_session_id,
                                         BrowserUseOffloadCancellationCheck cancellation_check);

/// Register the minis-browser-use native handler.
void browser_use_offload_register(void);

#endif /* BrowserUseOffload_h */
