#import "MenuBarBridge.h"
#import <dlfcn.h>

@protocol CMConfiguration
- (instancetype)initWithAllowedSystemItems:(NSArray<NSNumber *> *)items
                  allowedBundleIdentifiers:(NSArray<NSString *> *)bundles;
@end

@protocol CMAssertion
- (void)activateWithConfiguration:(id)configuration completionHandler:(void (^)(NSError *))completion;
- (void)invalidate;
@end

BOOL CMAssessmentAvailable(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore", RTLD_LAZY | RTLD_LOCAL);
    });
    Class configuration = NSClassFromString(@"MBAssessmentModeConfiguration");
    Class assertion = NSClassFromString(@"MBAssessmentModeAssertion");
    return [configuration instancesRespondToSelector:@selector(initWithAllowedSystemItems:allowedBundleIdentifiers:)]
        && [assertion instancesRespondToSelector:@selector(activateWithConfiguration:completionHandler:)]
        && [assertion instancesRespondToSelector:@selector(invalidate)];
}

id CMApplyVisibility(NSArray<NSString *> *bundles, NSArray<NSNumber *> *items, void (^completion)(NSError *)) {
    if (!CMAssessmentAvailable()) return nil;
    id<CMConfiguration> configuration = [NSClassFromString(@"MBAssessmentModeConfiguration") alloc];
    configuration = [configuration initWithAllowedSystemItems:items allowedBundleIdentifiers:bundles];
    if (!configuration) return nil;
    id<CMAssertion> assertion = [NSClassFromString(@"MBAssessmentModeAssertion") new];
    [assertion activateWithConfiguration:configuration completionHandler:completion];
    return assertion;
}

void CMClearVisibility(id assertion) {
    [(id<CMAssertion>)assertion invalidate];
}
