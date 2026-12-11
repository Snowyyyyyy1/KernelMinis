/**
 * [INPUT]: depends on SpeechOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides apple-speech registration and legacy handler C declarations
 * [POS]: public interface for the Speech offload within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  SpeechOffload.h
//  MinisApp
//
//  Native offload handler for `apple-speech` — SFSpeechRecognizer.
//

#ifndef SpeechOffload_h
#define SpeechOffload_h


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int speech_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-speech native handler.
void speech_offload_register(void);

#endif /* SpeechOffload_h */
