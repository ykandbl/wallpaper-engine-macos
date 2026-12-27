#import <Cocoa/Cocoa.h>
#import <Sparkle/Sparkle.h>

@interface Probe : NSObject <NSApplicationDelegate, SPUUserDriver>
@property (nonatomic, strong) SPUUpdater *updater;
@end
static void record(NSString *message) {
    NSString *output = [[[NSBundle.mainBundle bundlePath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"events.log"];
    FILE *stream = fopen(output.fileSystemRepresentation, "a");
    if (stream) { fprintf(stream, "%s\n", message.UTF8String); fclose(stream); }
}
@implementation Probe
- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    record([@"launched " stringByAppendingString:build]);
    if ([build isEqualToString:@"2"]) { record(@"PASS relaunch"); [NSApp terminate:nil]; return; }
    self.updater = [[SPUUpdater alloc] initWithHostBundle:NSBundle.mainBundle applicationBundle:NSBundle.mainBundle userDriver:self delegate:nil];
    NSError *error = nil;
    if (![self.updater startUpdater:&error]) { record(error.description); exit(10); }
    [self.updater checkForUpdates];
}
- (void)showUpdatePermissionRequest:(SPUUpdatePermissionRequest *)request reply:(void (^)(SUUpdatePermissionResponse *))reply { record(@"unexpected permission"); exit(11); }
- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancellation { record(@"checking"); }
- (void)showUpdateFoundWithAppcastItem:(SUAppcastItem *)item state:(SPUUserUpdateState *)state reply:(void (^)(SPUUserUpdateChoice))reply {
    record([@"found " stringByAppendingString:item.versionString]);
    if (![item.versionString isEqualToString:@"2"] || ![item.fileURL.host isEqualToString:@"127.0.0.1"]) exit(12);
    reply(SPUUserUpdateChoiceInstall);
}
- (void)showUpdateReleaseNotesWithDownloadData:(SPUDownloadData *)data {}
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error { record(error.description); }
- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))ack { record(error.description); ack(); exit(13); }
- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))ack {
    record([NSString stringWithFormat:@"rejected %ld %@",(long)error.code,error]); ack(); exit(14);
}
- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancellation { record(@"download"); }
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)expectedContentLength {}
- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {}
- (void)showDownloadDidStartExtractingUpdate { record(@"extract"); }
- (void)showExtractionReceivedProgress:(double)progress {}
- (void)showReadyToInstallAndRelaunch:(void (^)(SPUUserUpdateChoice))reply { record(@"install"); reply(SPUUserUpdateChoiceInstall); }
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)terminated retryTerminatingApplication:(void (^)(void))retry { record(@"installing"); }
- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))ack { record(@"installed"); ack(); }
- (void)dismissUpdateInstallation {}
- (void)showUpdateInFocus {}
@end
int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        Probe *probe = [Probe new];
        NSApp.delegate = probe;
        [NSApp run];
    }
    return 0;
}
