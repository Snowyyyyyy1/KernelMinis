//
//  CriticalOffloadMigration.h
//  MinisApp
//
//  Migration adapters for the three critical native offload commands.
//

/**
 * [INPUT]: depends on Foundation object and block types plus the public critical offload handler entry points
 * [OUTPUT]: provides the host-path resolver type and explicit-context migration adapter interface for ffmpeg, minis-model-use, and minis-browser-use
 * [POS]: the integration seam between Execution/OffloadBridge context and the critical native offload implementations
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

#ifndef CriticalOffloadMigration_h
#define CriticalOffloadMigration_h

#import <Foundation/Foundation.h>

/// Resolve a normalized absolute guest path to the host path backing it.
/// Return nil when the path is guest-image backed, missing from the explicit
/// mount table, or rejected for the requested access. `forOutput` lets the
/// resolver enforce read-only mounts before the command opens the file.
typedef NSString *_Nullable (^NOFFCriticalHostPathResolver)(NSString * _Nonnull absoluteGuestPath, BOOL forOutput);

@interface NOFFCriticalOffloadMigrationAdapter : NSObject

/// `arguments` excludes argv[0]; the adapter prepends `commandName` before
/// invoking the legacy handler. Paths are interpreted against the explicit
/// guest working directory, never against the host process cwd.
+ (int)handleFFmpegCommandNamed:(NSString * _Nonnull)commandName
                      arguments:(NSArray<NSString *> * _Nonnull)arguments
                        stdinFD:(int)stdinFD
                       stdoutFD:(int)stdoutFD
                       stderrFD:(int)stderrFD
               workingDirectory:(NSString * _Nonnull)workingDirectory
                       resolver:(NOFFCriticalHostPathResolver _Nonnull)resolver;

/// Preferred ffmpeg entry point. The cancellation check is evaluated by this
/// exact invocation both while queued behind ffmpeg's global mutex and while
/// ffmpeg_main is active; it is not a process-global abort signal.
+ (int)handleFFmpegCommandNamed:(NSString * _Nonnull)commandName
                      arguments:(NSArray<NSString *> * _Nonnull)arguments
                        stdinFD:(int)stdinFD
                       stdoutFD:(int)stdoutFD
                       stderrFD:(int)stderrFD
               workingDirectory:(NSString * _Nonnull)workingDirectory
                       resolver:(NOFFCriticalHostPathResolver _Nonnull)resolver
                 cancellationCheck:(BOOL (^ _Nullable)(void))cancellationCheck;

+ (int)handleModelUseCommandNamed:(NSString * _Nonnull)commandName
                        arguments:(NSArray<NSString *> * _Nonnull)arguments
                          stdinFD:(int)stdinFD
                         stdoutFD:(int)stdoutFD
                         stderrFD:(int)stderrFD
                 workingDirectory:(NSString * _Nonnull)workingDirectory
                         resolver:(NOFFCriticalHostPathResolver _Nonnull)resolver
                   callerSessionID:(NSString * _Nullable)callerSessionID
                 cancellationCheck:(BOOL (^ _Nullable)(void))cancellationCheck;

+ (int)handleBrowserUseCommandNamed:(NSString * _Nonnull)commandName
                          arguments:(NSArray<NSString *> * _Nonnull)arguments
                            stdinFD:(int)stdinFD
                           stdoutFD:(int)stdoutFD
                           stderrFD:(int)stderrFD
                   workingDirectory:(NSString * _Nonnull)workingDirectory
                           resolver:(NOFFCriticalHostPathResolver _Nonnull)resolver
                     callerSessionID:(NSString * _Nullable)callerSessionID
                   cancellationCheck:(BOOL (^ _Nullable)(void))cancellationCheck;

@end

#endif /* CriticalOffloadMigration_h */
