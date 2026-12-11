/**
 * [INPUT]: depends on ScheduledOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides minis-scheduled registration and legacy handler C declarations
 * [POS]: public interface for the scheduled-job offload within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  ScheduledOffload.h
//  MinisApp
//
//  Native offload handler for `minis-scheduled` (T-p2-minis-scheduled).
//

#import <Foundation/Foundation.h>


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int scheduled_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

void scheduled_offload_register(void);
