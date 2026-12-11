//
//  PlayerOffload.h
//  MinisApp
//
//  Native offload handler for `apple-player` — AVPlayer media playback.
//

#ifndef PlayerOffload_h
#define PlayerOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int player_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-player native handler.
void player_offload_register(void);

#endif /* PlayerOffload_h */
