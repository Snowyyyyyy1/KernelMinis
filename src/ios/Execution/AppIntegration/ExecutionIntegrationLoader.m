/**
 * [INPUT]: depends on Minis-Swift.h generated for the app target
 * [OUTPUT]: schedules MinisExecutionIntegration.installSharedDriver on the main queue at process startup
 * [POS]: minimal app-entry hook inside the owned Execution module; avoids editing MinisApp.swift or other callers outside worker ownership
 * [PROTOCOL]: Update this header on change, then check CLAUDE.md
 */
#import <Foundation/Foundation.h>
#import "Minis-Swift.h"

@interface MinisExecutionIntegrationLoader : NSObject
@end

@implementation MinisExecutionIntegrationLoader

+ (void)load {
    dispatch_async(dispatch_get_main_queue(), ^{
        [MinisExecutionIntegration installSharedDriver];
    });
}

@end
