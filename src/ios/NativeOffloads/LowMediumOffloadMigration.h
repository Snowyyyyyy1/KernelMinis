//
//  LowMediumOffloadMigration.h
//  MinisApp
//
//  Migration adapters for low/medium native offload commands.
//

#ifndef LowMediumOffloadMigration_h
#define LowMediumOffloadMigration_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Resolve a normalized absolute guest path to the host path backing it.
/// Return nil when the path is guest-image backed, missing from the explicit
/// mount table, or rejected for the requested access. `forOutput` lets the
/// resolver enforce read-only mounts before the command opens the file.
typedef NSString *_Nullable (^NOFFLowMediumHostPathResolver)(NSString *absoluteGuestPath, BOOL forOutput);

@interface NOFFLowMediumOffloadMigrationAdapter : NSObject

/// `arguments` excludes argv[0]; the adapter prepends `commandName` before
/// invoking the legacy handler. Paths are interpreted against the explicit
/// guest working directory, never against the host process cwd.
+ (int)handleClipboardCommandNamed:(NSString *)commandName
                         arguments:(NSArray<NSString *> *)arguments
                           stdinFD:(int)stdinFD
                          stdoutFD:(int)stdoutFD
                          stderrFD:(int)stderrFD
                  workingDirectory:(NSString *)workingDirectory
                          resolver:(NOFFLowMediumHostPathResolver)resolver;

+ (int)handleVisionCommandNamed:(NSString *)commandName
                      arguments:(NSArray<NSString *> *)arguments
                        stdinFD:(int)stdinFD
                       stdoutFD:(int)stdoutFD
                       stderrFD:(int)stderrFD
               workingDirectory:(NSString *)workingDirectory
                       resolver:(NOFFLowMediumHostPathResolver)resolver;

+ (int)handlePlayerCommandNamed:(NSString *)commandName
                      arguments:(NSArray<NSString *> *)arguments
                        stdinFD:(int)stdinFD
                       stdoutFD:(int)stdoutFD
                       stderrFD:(int)stderrFD
               workingDirectory:(NSString *)workingDirectory
                       resolver:(NOFFLowMediumHostPathResolver)resolver;

@end

NS_ASSUME_NONNULL_END

#endif /* LowMediumOffloadMigration_h */
