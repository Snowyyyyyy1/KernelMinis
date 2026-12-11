//
//  OpenOffload.h
//  MinisApp
//
//  Native offload handler for `apple-open` — open URLs via UIApplication.
//

#ifndef OpenOffload_h
#define OpenOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int open_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-open native handler.
void open_offload_register(void);

#endif /* OpenOffload_h */
