/**
 * [INPUT]: depends on ConfigOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides minis-config registration and legacy handler C declarations
 * [POS]: public interface for the config offload within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  ConfigOffload.h
//  MinisApp
//
//  Native offload handler for `minis-config` — read and change app
//  settings via the ConfigRegistry.
//

#ifndef ConfigOffload_h
#define ConfigOffload_h


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int config_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the minis-config native handler.
void config_offload_register(void);

#endif /* ConfigOffload_h */
