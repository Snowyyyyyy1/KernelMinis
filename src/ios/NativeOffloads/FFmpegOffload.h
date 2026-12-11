//
//  FFmpegOffload.h
//  MinisApp
//
//  Bridges FFmpeg.framework's ffmpeg_main() to iSH native offload,
//  so `ffmpeg` commands in the iSH shell execute natively via the
//  linked FFmpeg library with real-time stdio forwarding.
//

/**
 * [INPUT]: depends on the C bool type
 * [OUTPUT]: provides the ffmpeg registration, legacy handler, and cooperative abort entry points
 * [POS]: the public migration surface of the ffmpeg offload; FFmpegOffload.m supplies the implementation
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

#ifndef FFmpegOffload_h
#define FFmpegOffload_h

#include <stdbool.h>

/// Returns true when the migration bridge has cancelled this invocation.
typedef bool (^FFmpegOffloadCancellationCheck)(void);

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int ffmpeg_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Explicit-cancellation migration entry point. Unlike the process-global
/// legacy abort hook, this check is evaluated by exactly the invocation that
/// is waiting for the ffmpeg mutex or running ffmpeg_main.
int ffmpeg_handler_explicit(int argc, char **argv,
                            int stdin_fd, int stdout_fd, int stderr_fd,
                            FFmpegOffloadCancellationCheck cancellation_check);

/// Cooperative abort hook for the migration bridge. The signal number is
/// compatibility metadata only; current SwiptermKit does not preserve the
/// original guest signal number.
bool ffmpeg_abort_requested(int sig);

/// Register the ffmpeg native handler with iSH's native offload system.
/// Call once after the kernel has booted (e.g. in ISHKernel.bootWithRootPath:).
/// Guest execve("/usr/bin/ffmpeg", ...) will be routed to FFmpeg.framework.
void ffmpeg_offload_register(void);

#endif /* FFmpegOffload_h */
