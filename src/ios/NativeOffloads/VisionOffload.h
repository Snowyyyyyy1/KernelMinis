//
//  VisionOffload.h
//  MinisApp
//
//  Native offload handler for `apple-vision` — Vision framework.
//

#ifndef VisionOffload_h
#define VisionOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int vision_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-vision native handler.
void vision_offload_register(void);

#endif /* VisionOffload_h */
