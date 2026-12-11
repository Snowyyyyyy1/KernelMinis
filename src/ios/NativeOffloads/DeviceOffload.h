//
//  DeviceOffload.h
//  MinisApp
//
//  Native offload handler for `apple-device` — UIDevice + ProcessInfo.
//

#ifndef DeviceOffload_h
#define DeviceOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int device_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-device native handler.
void device_offload_register(void);

#endif /* DeviceOffload_h */
