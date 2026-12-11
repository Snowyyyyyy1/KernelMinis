/**
 * [INPUT]: depends on the public clipboard/vision/player offload handler entry points and Foundation file descriptors
 * [OUTPUT]: provides explicit-context argv/path migration adapters for apple-clipboard, apple-vision, and apple-player
 * [POS]: low/medium-command migration shim within NativeOffloads; central offload registration supplies the resolver and cwd
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */

#import "LowMediumOffloadMigration.h"
#import "ClipboardOffload.h"
#import "VisionOffload.h"
#import "PlayerOffload.h"
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>

static void noff_lm_write_stderr(int fd, NSString *message) {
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

static NSString *noff_lm_normalize_absolute(NSString *path) {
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

static NSString *noff_lm_absolutize(NSString *path, NSString *workingDirectory) {
    if (path.length == 0) return nil;
    if ([path hasPrefix:@"/"]) return noff_lm_normalize_absolute(path);
    if (workingDirectory.length == 0) return nil;
    NSString *base = [workingDirectory hasSuffix:@"/"] && workingDirectory.length > 1
        ? [workingDirectory substringToIndex:workingDirectory.length - 1]
        : workingDirectory;
    return noff_lm_normalize_absolute([base stringByAppendingFormat:@"/%@", path]);
}

static NSString *noff_lm_resolve(NSString *path,
                                 NSString *workingDirectory,
                                 BOOL forOutput,
                                 NOFFLowMediumHostPathResolver resolver,
                                 NSString **failure) {
    NSString *absolute = noff_lm_absolutize(path, workingDirectory);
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

static BOOL noff_lm_has_help(NSArray<NSString *> *arguments) {
    return [arguments containsObject:@"--help"] || [arguments containsObject:@"-h"];
}

// Mirrors noff_get_subcommand: long options are treated as taking a following
// non-flag value, even when a particular command does not use that option.
static NSString *noff_lm_subcommand(NSArray<NSString *> *arguments) {
    for (NSUInteger i = 0; i < arguments.count; i++) {
        NSString *arg = arguments[i];
        if (![arg hasPrefix:@"-"]) return arg;
        if ([arg hasPrefix:@"--"] && i + 1 < arguments.count &&
            ![arguments[i + 1] hasPrefix:@"-"]) {
            i++;
        }
    }
    return nil;
}

// Mirrors noff_positional_args while retaining indices so only path positions
// are rewritten. The subcommand itself is the first non-option argument.
static NSArray<NSNumber *> *noff_lm_positional_indices(NSArray<NSString *> *arguments) {
    NSMutableArray<NSNumber *> *indices = [NSMutableArray array];
    BOOL foundSubcommand = NO;
    for (NSUInteger i = 0; i < arguments.count; i++) {
        NSString *arg = arguments[i];
        if ([arg hasPrefix:@"-"]) {
            if ([arg hasPrefix:@"--"] && i + 1 < arguments.count &&
                ![arguments[i + 1] hasPrefix:@"-"]) {
                i++;
            }
            continue;
        }
        if (!foundSubcommand) {
            foundSubcommand = YES;
            continue;
        }
        [indices addObject:@(i)];
    }
    return indices;
}

static NSArray<NSString *> *noff_lm_rewrite_clipboard(NSArray<NSString *> *arguments,
                                                      NSString *workingDirectory,
                                                      NOFFLowMediumHostPathResolver resolver,
                                                      NSString **failure) {
    NSMutableArray<NSString *> *out = [arguments mutableCopy];
    if (noff_lm_has_help(arguments)) return out;

    NSString *subcommand = noff_lm_subcommand(arguments) ?: @"get";
    BOOL forOutput;
    if ([subcommand isEqualToString:@"set"]) {
        forOutput = NO;
    } else if ([subcommand isEqualToString:@"get"]) {
        forOutput = YES;
    } else {
        return out;
    }

    for (NSUInteger i = 0; i + 1 < out.count; i++) {
        if (![out[i] isEqualToString:@"--image"]) continue;
        NSString *rewritten = noff_lm_resolve(out[i + 1], workingDirectory, forOutput, resolver, failure);
        if (!rewritten) return nil;
        out[i + 1] = rewritten;
    }
    return out;
}

static NSArray<NSString *> *noff_lm_rewrite_vision(NSArray<NSString *> *arguments,
                                                   NSString *workingDirectory,
                                                   NOFFLowMediumHostPathResolver resolver,
                                                   NSString **failure) {
    NSMutableArray<NSString *> *out = [arguments mutableCopy];
    if (noff_lm_has_help(arguments)) return out;

    NSString *subcommand = noff_lm_subcommand(arguments);
    if (!subcommand) return out;
    static NSSet<NSString *> *multiImageCommands;
    static NSSet<NSString *> *singleImageCommands;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        multiImageCommands = [NSSet setWithArray:@[@"similarity", @"overlap"]];
        singleImageCommands = [NSSet setWithArray:@[@"ocr", @"barcode", @"classify", @"detect", @"faces", @"analyze"]];
    });

    NSArray<NSNumber *> *positions = noff_lm_positional_indices(arguments);
    NSMutableSet<NSNumber *> *pathIndices = [NSMutableSet set];
    if ([multiImageCommands containsObject:subcommand]) {
        [pathIndices addObjectsFromArray:positions];
    } else if ([singleImageCommands containsObject:subcommand] && positions.count > 0) {
        [pathIndices addObject:positions.firstObject];
    } else {
        return out;
    }

    for (NSNumber *index in pathIndices) {
        NSUInteger i = index.unsignedIntegerValue;
        NSString *rewritten = noff_lm_resolve(out[i], workingDirectory, NO, resolver, failure);
        if (!rewritten) return nil;
        out[i] = rewritten;
    }
    return out;
}

static NSArray<NSString *> *noff_lm_rewrite_player(NSArray<NSString *> *arguments,
                                                   NSString *workingDirectory,
                                                   NOFFLowMediumHostPathResolver resolver,
                                                   NSString **failure) {
    NSMutableArray<NSString *> *out = [arguments mutableCopy];
    if (noff_lm_has_help(arguments)) return out;
    if (![noff_lm_subcommand(arguments) isEqualToString:@"play"]) return out;

    NSArray<NSNumber *> *positions = noff_lm_positional_indices(arguments);
    if (positions.count == 0) return out;
    NSUInteger index = positions.firstObject.unsignedIntegerValue;
    NSString *rewritten = noff_lm_resolve(out[index], workingDirectory, NO, resolver, failure);
    if (!rewritten) return nil;
    out[index] = rewritten;
    return out;
}

static int noff_lm_with_cargv(NSArray<NSString *> *arguments,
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
    for (NSUInteger i = 0; i < arguments.count; i++) free(argv[i]);
    free(argv);
    return rc;
}

static int noff_lm_path_error(int stderrFD, NSString *commandName, NSString *failure) {
    noff_lm_write_stderr(stderrFD, [NSString stringWithFormat:@"%@: %@", commandName, failure ?: @"path translation failed"]);
    return 2;
}

@implementation NOFFLowMediumOffloadMigrationAdapter

+ (int)handleClipboardCommandNamed:(NSString *)commandName
                         arguments:(NSArray<NSString *> *)arguments
                           stdinFD:(int)stdinFD
                          stdoutFD:(int)stdoutFD
                          stderrFD:(int)stderrFD
                  workingDirectory:(NSString *)workingDirectory
                          resolver:(NOFFLowMediumHostPathResolver)resolver {
    NSString *failure = nil;
    NSArray *rewritten = noff_lm_rewrite_clipboard(arguments, workingDirectory, resolver, &failure);
    if (!rewritten) return noff_lm_path_error(stderrFD, commandName, failure);
    NSMutableArray *full = [NSMutableArray arrayWithObject:commandName];
    [full addObjectsFromArray:rewritten];
    return noff_lm_with_cargv(full, ^int(int argc, char **argv) {
        return clipboard_handler(argc, argv, stdinFD, stdoutFD, stderrFD);
    });
}

+ (int)handleVisionCommandNamed:(NSString *)commandName
                      arguments:(NSArray<NSString *> *)arguments
                        stdinFD:(int)stdinFD
                       stdoutFD:(int)stdoutFD
                       stderrFD:(int)stderrFD
               workingDirectory:(NSString *)workingDirectory
                       resolver:(NOFFLowMediumHostPathResolver)resolver {
    NSString *failure = nil;
    NSArray *rewritten = noff_lm_rewrite_vision(arguments, workingDirectory, resolver, &failure);
    if (!rewritten) return noff_lm_path_error(stderrFD, commandName, failure);
    NSMutableArray *full = [NSMutableArray arrayWithObject:commandName];
    [full addObjectsFromArray:rewritten];
    return noff_lm_with_cargv(full, ^int(int argc, char **argv) {
        return vision_handler(argc, argv, stdinFD, stdoutFD, stderrFD);
    });
}

+ (int)handlePlayerCommandNamed:(NSString *)commandName
                      arguments:(NSArray<NSString *> *)arguments
                        stdinFD:(int)stdinFD
                       stdoutFD:(int)stdoutFD
                       stderrFD:(int)stderrFD
               workingDirectory:(NSString *)workingDirectory
                       resolver:(NOFFLowMediumHostPathResolver)resolver {
    NSString *failure = nil;
    NSArray *rewritten = noff_lm_rewrite_player(arguments, workingDirectory, resolver, &failure);
    if (!rewritten) return noff_lm_path_error(stderrFD, commandName, failure);
    NSMutableArray *full = [NSMutableArray arrayWithObject:commandName];
    [full addObjectsFromArray:rewritten];
    return noff_lm_with_cargv(full, ^int(int argc, char **argv) {
        return player_handler(argc, argv, stdinFD, stdoutFD, stderrFD);
    });
}

@end
