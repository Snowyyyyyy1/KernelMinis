/**
 * [INPUT]: depends on the public critical offload handler entry points and Foundation file descriptors
 * [OUTPUT]: provides explicit-context argv/path migration adapters for ffmpeg, minis-model-use, and minis-browser-use
 * [POS]: critical-command migration shim within NativeOffloads; central offload registration supplies the resolver, cwd, session, and cancellation state
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

#import "CriticalOffloadMigration.h"
#import "FFmpegOffload.h"
#import "ModelUseOffload.h"
#import "BrowserUseOffload.h"
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

static void noff_critical_write_stderr(int fd, NSString *message) {
    if (fd < 0 || !message) return;
    NSData *data = [[message stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *bytes = data.bytes;
    NSUInteger offset = 0;
    while (offset < data.length) {
        ssize_t written = write(fd, bytes + offset, data.length - offset);
        if (written > 0) {
            offset += (NSUInteger)written;
        } else if (written < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
}

static NSString *noff_critical_normalize_absolute(NSString *path) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *component in [path componentsSeparatedByString:@"/"]) {
        if (component.length == 0 || [component isEqualToString:@"."]) continue;
        if ([component isEqualToString:@".."]) {
            if (parts.count > 0) [parts removeLastObject];
            continue;
        }
        [parts addObject:component];
    }
    return parts.count == 0 ? @"/" : [@"/" stringByAppendingString:[parts componentsJoinedByString:@"/"]];
}

static NSString *noff_critical_absolutize(NSString *path, NSString *workingDirectory) {
    if (path.length == 0) return nil;
    if ([path hasPrefix:@"/"]) return noff_critical_normalize_absolute(path);
    if (workingDirectory.length == 0) return nil;
    NSString *base = [workingDirectory hasSuffix:@"/"] && workingDirectory.length > 1
        ? [workingDirectory substringToIndex:workingDirectory.length - 1]
        : workingDirectory;
    return noff_critical_normalize_absolute([base stringByAppendingFormat:@"/%@", path]);
}

static NSString *noff_critical_resolve(NSString *path,
                                       NSString *workingDirectory,
                                       BOOL forOutput,
                                       NOFFCriticalHostPathResolver resolver,
                                       NSString **failure) {
    NSString *absolute = noff_critical_absolutize(path, workingDirectory);
    if (!absolute) {
        if (failure) *failure = [NSString stringWithFormat:@"relative path '%@' requires an absolute guest working directory", path];
        return nil;
    }
    if (!resolver) {
        if (failure) *failure = [NSString stringWithFormat:@"no explicit host-path resolver was supplied for '%@'", absolute];
        return nil;
    }
    NSString *hostPath = resolver(absolute, forOutput);
    if (!hostPath) {
        if (failure) *failure = [NSString stringWithFormat:@"guest path '%@' is not backed by an accessible host directory", absolute];
        return nil;
    }
    return hostPath;
}

static BOOL noff_critical_is_scheme_like(NSString *value) {
    NSRange colon = [value rangeOfString:@":"];
    if (colon.location == NSNotFound || colon.location == 0) return NO;
    NSRange slash = [value rangeOfString:@"/"];
    if (slash.location != NSNotFound && slash.location < colon.location) return NO;
    unichar first = [value characterAtIndex:0];
    if (![[NSCharacterSet letterCharacterSet] characterIsMember:first]) return NO;
    NSMutableCharacterSet *allowed = [NSMutableCharacterSet alphanumericCharacterSet];
    [allowed addCharactersInString:@"+-."];
    for (NSUInteger i = 1; i < colon.location; i++) {
        if (![allowed characterIsMember:[value characterAtIndex:i]]) return NO;
    }
    return YES;
}

static NSString *noff_critical_resolve_media_path(NSString *value,
                                                  NSString *workingDirectory,
                                                  BOOL forOutput,
                                                  NOFFCriticalHostPathResolver resolver,
                                                  NSString **failure) {
    if (value.length == 0 || [value isEqualToString:@"-"]) return value;
    if ([value.lowercaseString hasPrefix:@"file:"]) {
        NSString *inner = [value substringFromIndex:5];
        if (inner.length == 0) return value;
        NSString *resolved = noff_critical_resolve(inner, workingDirectory, forOutput, resolver, failure);
        return resolved ? [@"file:" stringByAppendingString:resolved] : nil;
    }
    if (noff_critical_is_scheme_like(value)) return value;
    return noff_critical_resolve(value, workingDirectory, forOutput, resolver, failure);
}

static NSString *noff_critical_option_base(NSString *option) {
    NSRange colon = [option rangeOfString:@":"];
    return colon.location == NSNotFound ? option : [option substringToIndex:colon.location];
}

static BOOL noff_critical_is_flag_option(NSString *option) {
    static NSSet *flags = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        flags = [NSSet setWithArray:@[
            @"-y", @"-n", @"-version", @"-license", @"-L", @"-buildconf",
            @"-print_graphs",
            @"-formats", @"-muxers", @"-demuxers", @"-devices", @"-codecs",
            @"-encoders", @"-decoders", @"-bsfs", @"-protocols", @"-filters",
            @"-pix_fmts", @"-layouts", @"-sample_fmts", @"-dispositions",
            @"-colors", @"-hwaccels", @"-hide_banner", @"-stats", @"-nostats",
            @"-benchmark", @"-benchmark_all", @"-stdin", @"-nostdin",
            @"-dump", @"-hex", @"-copyts", @"-start_at_zero", @"-xerror",
            @"-ignore_unknown", @"-copy_unknown", @"-recast_media", @"-debug_ts",
            @"-vstats", @"-report", @"-bitexact", @"-re", @"-find_stream_info",
            @"-accurate_seek", @"-seek_timestamp", @"-shortest", @"-vn", @"-an",
            @"-sn", @"-dn", @"-copyinkf", @"-copypriorss", @"-drop_changed",
            @"-stats_enc_pre", @"-stats_enc_post", @"-stats_mux_pre",
            @"-display_hflip", @"-display_vflip", @"-intra", @"-intra_vlc",
            @"-noaccurate_seek", @"-noauto_conversion_filters", @"-auto_conversion_filters",
            @"-autorotate", @"-noautorotate", @"-nostats"
        ]];
    });
    return [flags containsObject:noff_critical_option_base(option)];
}

static NSArray<NSString *> *noff_critical_rewrite_ffmpeg(NSArray<NSString *> *arguments,
                                                         NSString *workingDirectory,
                                                         NOFFCriticalHostPathResolver resolver,
                                                         NSString **failure) {
    static NSSet *inputFileOptions;
    static NSSet *outputFileOptions;
    static NSSet *virtualInputFormats;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inputFileOptions = [NSSet setWithArray:@[@"-i", @"-filter_complex_script", @"-attach", @"-fpre"]];
        outputFileOptions = [NSSet setWithArray:@[
            @"-vstats_file", @"-sdp_file", @"-passlogfile", @"-progress",
            @"-print_graphs_file", @"-dump_attachment"
        ]];
        virtualInputFormats = [NSSet setWithArray:@[
            @"lavfi", @"avfoundation", @"x11grab", @"dshow", @"gdigrab",
            @"alsa", @"pulse", @"video4linux2", @"v4l2", @"sndio", @"oss"
        ]];
    });

    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:arguments.count + 1];
    NSString *pendingFormat = nil;
    NSUInteger i = 0;
    while (i < arguments.count) {
        NSString *arg = arguments[i];
        NSString *base = noff_critical_option_base(arg);
        if ([arg hasPrefix:@"-"] && arg.length > 1) {
            if ([inputFileOptions containsObject:base] && i + 1 < arguments.count) {
                NSString *value = arguments[i + 1];
                NSString *rewritten = value;
                BOOL virtualInput = [base isEqualToString:@"-i"] && pendingFormat &&
                    [virtualInputFormats containsObject:pendingFormat.lowercaseString];
                if (!virtualInput) {
                    rewritten = noff_critical_resolve_media_path(value, workingDirectory, NO, resolver, failure);
                    if (!rewritten) return nil;
                }
                [out addObject:arg];
                [out addObject:rewritten];
                if ([base isEqualToString:@"-i"]) pendingFormat = nil;
                i += 2;
                continue;
            }
            if ([outputFileOptions containsObject:base] && i + 1 < arguments.count) {
                NSString *rewritten = noff_critical_resolve_media_path(arguments[i + 1], workingDirectory, YES, resolver, failure);
                if (!rewritten) return nil;
                [out addObject:arg];
                [out addObject:rewritten];
                i += 2;
                continue;
            }
            if ([base isEqualToString:@"-f"] && i + 1 < arguments.count) {
                pendingFormat = arguments[i + 1];
                [out addObject:arg];
                [out addObject:arguments[i + 1]];
                i += 2;
                continue;
            }
            [out addObject:arg];
            if (!noff_critical_is_flag_option(arg) && i + 1 < arguments.count &&
                !([arguments[i + 1] hasPrefix:@"-"] && [arguments[i + 1] length] > 1)) {
                [out addObject:arguments[i + 1]];
                i += 2;
            } else {
                i += 1;
            }
            continue;
        }

        NSString *rewritten = noff_critical_resolve_media_path(arg, workingDirectory, YES, resolver, failure);
        if (!rewritten) return nil;
        [out addObject:rewritten];
        i += 1;
    }
    return out;
}

static NSArray<NSString *> *noff_critical_rewrite_options(NSArray<NSString *> *arguments,
                                                          NSDictionary<NSString *, NSNumber *> *pathOptions,
                                                          NSString *workingDirectory,
                                                          NOFFCriticalHostPathResolver resolver,
                                                          NSString **failure) {
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:arguments.count + 1];
    NSUInteger i = 0;
    while (i < arguments.count) {
        NSString *arg = arguments[i];
        NSNumber *access = pathOptions[arg];
        if (access && i + 1 < arguments.count) {
            NSString *rewritten = noff_critical_resolve(arguments[i + 1], workingDirectory, access.boolValue, resolver, failure);
            if (!rewritten) return nil;
            [out addObject:arg];
            [out addObject:rewritten];
            i += 2;
            continue;
        }
        [out addObject:arg];
        i += 1;
    }
    return out;
}

static int noff_critical_with_cargv(NSArray<NSString *> *arguments,
                                    int (^body)(int argc, char **argv)) {
    char **argv = calloc(arguments.count + 1, sizeof(char *));
    if (!argv) return 1;
    for (NSUInteger i = 0; i < arguments.count; i++) {
        argv[i] = strdup(arguments[i].UTF8String ?: "");
        if (!argv[i]) {
            for (NSUInteger j = 0; j < i; j++) free(argv[j]);
            free(argv);
            return 1;
        }
    }
    int rc = body((int)arguments.count, argv);
    // ffmpeg rewrites/drops elements in place and terminates the compacted
    // vector. Freeing through the terminator is the ownership contract shared
    // with the legacy kernel transport.
    for (NSUInteger i = 0; i < arguments.count && argv[i]; i++) free(argv[i]);
    free(argv);
    return rc;
}

static int noff_critical_path_error(int stderrFD, NSString *commandName, NSString *failure) {
    noff_critical_write_stderr(stderrFD, [NSString stringWithFormat:@"%@: %@", commandName, failure ?: @"path translation failed"]);
    return 2;
}

@implementation NOFFCriticalOffloadMigrationAdapter

+ (int)handleFFmpegCommandNamed:(NSString *)commandName
                      arguments:(NSArray<NSString *> *)arguments
                        stdinFD:(int)stdinFD
                       stdoutFD:(int)stdoutFD
                       stderrFD:(int)stderrFD
               workingDirectory:(NSString *)workingDirectory
                       resolver:(NOFFCriticalHostPathResolver)resolver
                 cancellationCheck:(BOOL (^)(void))cancellationCheck {
    NSString *failure = nil;
    NSMutableArray *full = [NSMutableArray arrayWithObject:commandName];
    NSArray *rewritten = noff_critical_rewrite_ffmpeg(arguments, workingDirectory, resolver, &failure);
    if (!rewritten) return noff_critical_path_error(stderrFD, commandName, failure);
    [full addObjectsFromArray:rewritten];
    return noff_critical_with_cargv(full, ^int(int argc, char **argv) {
        return ffmpeg_handler_explicit(
            argc, argv, stdinFD, stdoutFD, stderrFD,
            ^bool{ return cancellationCheck ? cancellationCheck() : false; }
        );
    });
}

+ (int)handleFFmpegCommandNamed:(NSString *)commandName
                      arguments:(NSArray<NSString *> *)arguments
                        stdinFD:(int)stdinFD
                       stdoutFD:(int)stdoutFD
                       stderrFD:(int)stderrFD
               workingDirectory:(NSString *)workingDirectory
                       resolver:(NOFFCriticalHostPathResolver)resolver {
    return [self handleFFmpegCommandNamed:commandName
                                arguments:arguments
                                  stdinFD:stdinFD
                                 stdoutFD:stdoutFD
                                 stderrFD:stderrFD
                         workingDirectory:workingDirectory
                                 resolver:resolver
                         cancellationCheck:nil];
}

+ (int)handleModelUseCommandNamed:(NSString *)commandName
                        arguments:(NSArray<NSString *> *)arguments
                          stdinFD:(int)stdinFD
                         stdoutFD:(int)stdoutFD
                         stderrFD:(int)stderrFD
                 workingDirectory:(NSString *)workingDirectory
                         resolver:(NOFFCriticalHostPathResolver)resolver
                   callerSessionID:(NSString *)callerSessionID
                 cancellationCheck:(BOOL (^)(void))cancellationCheck {
    NSString *failure = nil;
    NSDictionary *pathOptions = @{
        @"--input": @NO,
        @"--prompt-file": @NO,
        @"--system-file": @NO,
        @"--output": @YES,
    };
    NSArray *rewritten = noff_critical_rewrite_options(arguments, pathOptions, workingDirectory, resolver, &failure);
    if (!rewritten) return noff_critical_path_error(stderrFD, commandName, failure);
    NSMutableArray *full = [NSMutableArray arrayWithObject:commandName];
    [full addObjectsFromArray:rewritten];

    NSString *outputGuestPath = nil;
    for (NSUInteger i = 0; i + 1 < arguments.count; i++) {
        if ([arguments[i] isEqualToString:@"--output"]) {
            outputGuestPath = noff_critical_absolutize(arguments[i + 1], workingDirectory);
            break;
        }
    }
    return noff_critical_with_cargv(full, ^int(int argc, char **argv) {
        return model_use_handler_explicit_session(
            argc, argv, stdinFD, stdoutFD, stderrFD,
            callerSessionID.UTF8String,
            outputGuestPath.UTF8String,
            ^bool{ return cancellationCheck ? cancellationCheck() : false; }
        );
    });
}

+ (int)handleBrowserUseCommandNamed:(NSString *)commandName
                          arguments:(NSArray<NSString *> *)arguments
                            stdinFD:(int)stdinFD
                           stdoutFD:(int)stdoutFD
                           stderrFD:(int)stderrFD
                   workingDirectory:(NSString *)workingDirectory
                           resolver:(NOFFCriticalHostPathResolver)resolver
                     callerSessionID:(NSString *)callerSessionID
                   cancellationCheck:(BOOL (^)(void))cancellationCheck {
    NSString *failure = nil;
    NSArray *rewritten = noff_critical_rewrite_options(arguments, @{@"--cookies-file": @NO},
                                                       workingDirectory, resolver, &failure);
    if (!rewritten) return noff_critical_path_error(stderrFD, commandName, failure);
    NSMutableArray *full = [NSMutableArray arrayWithObject:commandName];
    [full addObjectsFromArray:rewritten];
    return noff_critical_with_cargv(full, ^int(int argc, char **argv) {
        return browser_use_handler_explicit_session(
            argc, argv, stdinFD, stdoutFD, stderrFD,
            callerSessionID.UTF8String,
            ^bool{ return cancellationCheck ? cancellationCheck() : false; }
        );
    });
}

@end
