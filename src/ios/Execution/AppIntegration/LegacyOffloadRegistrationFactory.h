/**
 * [INPUT]: depends on Foundation and NativeOffloads public registration/handler entry points
 * [OUTPUT]: exports MinisLegacyOffloadRegistrationFactory to Objective-C
 * [POS]: target-linked central offload registration factory inside src/ios/Execution; replaces the handwritten ISHKernel registration list and captures handler ABI pointers for the Swipterm bridge
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
#import <Foundation/Foundation.h>

@interface MinisLegacyOffloadRegistrationFactory : NSObject

/// Capture non-static legacy handler entry points in MinisLegacyOffloadBindingRegistry.
/// Returns the number of catalog command registrations emitted.
+ (NSNumber *)registerAllAndReturnCount;

/// Preserve the legacy iSH runtime path by invoking the original offload
/// registration functions. Returns the number of registration functions invoked.
+ (NSNumber *)registerAllLegacyISHAndReturnCount;

@end
