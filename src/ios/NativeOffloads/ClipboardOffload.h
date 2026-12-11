//
//  ClipboardOffload.h
//  MinisApp
//
//  Native offload handler for `apple-clipboard` — read/write UIPasteboard.
//

#ifndef ClipboardOffload_h
#define ClipboardOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int clipboard_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-clipboard native handler.
void clipboard_offload_register(void);

#endif /* ClipboardOffload_h */
