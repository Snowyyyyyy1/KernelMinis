//
//  MediaOffload.h
//  MinisApp
//
//  Native offload handler for `apple-media` — MediaPlayer framework.
//

#ifndef MediaOffload_h
#define MediaOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int media_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-media native handler.
void media_offload_register(void);

#endif /* MediaOffload_h */
