//
//  LocationOffload.h
//  MinisApp
//
//  Native offload handler for `apple-location` — CoreLocation.
//

#ifndef LocationOffload_h
#define LocationOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int location_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-location native handler.
void location_offload_register(void);

#endif /* LocationOffload_h */
