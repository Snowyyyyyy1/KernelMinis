//
//  HomeKitOffload.h
//  MinisApp
//
//  Native offload handler for `apple-homekit` — HomeKit.
//

#ifndef HomeKitOffload_h
#define HomeKitOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int homekit_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-homekit native handler.
void homekit_offload_register(void);

#endif /* HomeKitOffload_h */
