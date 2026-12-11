//
//  NotificationOffload.h
//  MinisApp
//
//  Native offload handler for `apple-notification` — UNUserNotificationCenter.
//

#ifndef NotificationOffload_h
#define NotificationOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int notification_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-notification native handler.
void notification_offload_register(void);

#endif /* NotificationOffload_h */
