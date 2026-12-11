/**
 * [INPUT]: depends on HealthKitOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides apple-healthkit registration and legacy handler C declarations
 * [POS]: public interface for the HealthKit offload within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  HealthKitOffload.h
//  MinisApp
//
//  Native offload handler for `apple-healthkit` — HealthKit queries.
//

#ifndef HealthKitOffload_h
#define HealthKitOffload_h


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int healthkit_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-healthkit native handler.
void healthkit_offload_register(void);

#endif /* HealthKitOffload_h */
