//
//  RemindersOffload.h
//  MinisApp
//
//  Native offload handler for `apple-reminders` — EventKit reminders.
//

#ifndef RemindersOffload_h
#define RemindersOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int reminders_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-reminders native handler.
void reminders_offload_register(void);

#endif /* RemindersOffload_h */
