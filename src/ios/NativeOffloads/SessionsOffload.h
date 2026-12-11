/**
 * [INPUT]: depends on SessionsOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides minis-sessions-cli registration and legacy handler C declarations
 * [POS]: public interface for the sessions offload within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  SessionsOffload.h
//  MinisApp
//
//  Native offload handler for `minis-sessions-cli` — query chat sessions and messages.
//

#ifndef SessionsOffload_h
#define SessionsOffload_h


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int sessions_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the minis-sessions-cli native handler.
void sessions_offload_register(void);

#endif /* SessionsOffload_h */
