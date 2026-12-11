//
//  SpeakOffload.h
//  MinisApp
//
//  Native offload handler for `apple-speak` — AVSpeechSynthesizer.
//

#ifndef SpeakOffload_h
#define SpeakOffload_h

/// Legacy synchronous handler entry point, exposed non-statically for the
/// Swipterm offload migration bridge. argv follows the legacy contract and
/// includes argv[0].
int speak_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-speak native handler.
void speak_offload_register(void);

#endif /* SpeakOffload_h */
