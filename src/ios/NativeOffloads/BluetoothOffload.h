/**
 * [INPUT]: depends on BluetoothOffload.m implementation and NativeOffloadUtils
 * [OUTPUT]: provides apple-bluetooth registration, legacy handler, and migration abort hook declarations
 * [POS]: public interface for the Bluetooth offload within NativeOffloads
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
//
//  BluetoothOffload.h
//  MinisApp
//
//  Native offload handler for `apple-bluetooth` — CoreBluetooth BLE operations.
//

#ifndef BluetoothOffload_h
#define BluetoothOffload_h

#include <stdbool.h>


/// Legacy argc/argv/fd handler exported for OffloadBridge migration bindings.
/// Registration remains with the execution integration layer; command behavior
/// is unchanged from the iSH transport path.
int bluetooth_handler(int argc, char **argv, int stdin_fd, int stdout_fd, int stderr_fd);

/// Cancellation hook for the run-forever notify wait, exported for
/// OffloadBridge migration bindings. Returns true after requesting the stop.
bool bluetooth_abort_requested(int sig);

/// Register the apple-bluetooth native handler.
void bluetooth_offload_register(void);

#endif /* BluetoothOffload_h */
