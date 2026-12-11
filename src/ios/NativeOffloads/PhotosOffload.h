/**
 * [INPUT]: depends on PhotosOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides apple-photos registration and legacy handler C declarations
 * [POS]: public interface for the Photos offload within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  PhotosOffload.h
//  MinisApp
//
//  Native offload handler for `apple-photos` — PhotoKit framework.
//

#ifndef PhotosOffload_h
#define PhotosOffload_h


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int photos_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-photos native handler.
void photos_offload_register(void);

#endif /* PhotosOffload_h */
