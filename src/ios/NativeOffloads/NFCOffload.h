/**
 * [INPUT]: depends on NFCOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides apple-nfc registration and legacy handler C declarations
 * [POS]: public interface for the NFC offload within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  NFCOffload.h
//  MinisApp
//
//  Native offload handler for `apple-nfc` — CoreNFC tag reading and writing.
//

#ifndef NFCOffload_h
#define NFCOffload_h


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int nfc_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Register the apple-nfc native handler.
void nfc_offload_register(void);

#endif /* NFCOffload_h */
