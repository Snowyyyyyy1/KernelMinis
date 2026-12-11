//
//  MapsOffload.h
//  MinisApp
//
//  Native offload handler for `apple-maps` — MapKit framework.
//

#ifndef MapsOffload_h
#define MapsOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int maps_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-maps native handler.
void maps_offload_register(void);

#endif /* MapsOffload_h */
