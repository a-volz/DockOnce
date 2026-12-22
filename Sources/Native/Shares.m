#import "Shares.h"
#import <NetFS/NetFSPlugin.h>
#import <errno.h>

// Use only the system SMB provider and the NetFS interface from the SDK.
static NetFSMountInterface_V1 **provider(void) {
    static NetFSMountInterface_V1 **api;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSURL fileURLWithPath:@"/System/Library/Filesystems/NetFSPlugins/smb.bundle" isDirectory:YES];
        CFPlugInRef plugin = CFPlugInCreate(NULL, (__bridge CFURLRef)url);
        if (!plugin) return;
        CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kNetFSTypeID, plugin);
        if (factories && CFArrayGetCount(factories) == 1) {
            CFUUIDRef factory = CFArrayGetValueAtIndex(factories, 0);
            IUnknownVTbl **base = CFPlugInInstanceCreate(NULL, factory, kNetFSTypeID);
            if (base) {
                (*base)->QueryInterface(base, CFUUIDGetUUIDBytes(kfs_NetFSMountInterfaceID_V1), (void **)&api);
                (*base)->Release(base);
            }
        }
        if (factories) CFRelease(factories);
        // Keep the provider loaded for the process lifetime.
        if (!api) CFRelease(plugin);
    });
    return api;
}

@implementation DOShares {
    void *_session;
    BOOL _cancelled;
}
- (void)cancel {
    @synchronized(self) {
        _cancelled = YES;
        if (_session) (*provider())->Cancel(_session);
    }
}
- (int32_t)readURL:(NSURL *)url guest:(BOOL)guest {
    NetFSMountInterface_V1 **api = provider();
    if (!api || !*api || !(*api)->EnumerateShares) return ENOTSUP;
    void *session = NULL;
    int32_t status = (*api)->CreateSessionRef(&session);
    if (status || !session) return status ?: EIO;
    @synchronized(self) {
        if (_cancelled) status = ECANCELED;
        else _session = session;
    }
    NSDictionary *options = @{(__bridge NSString *)kNAUIOptionKey: (__bridge NSString *)kNAUIOptionNoUI,
#if DEBUG
        (__bridge NSString *)kNetFSAllowLoopbackKey: @([url.host isEqual:@"127.0.0.1"] && guest && url.port.intValue == 65534),
#endif
        (__bridge NSString *)kNetFSUseGuestKey: @(guest),
        (__bridge NSString *)kNetFSForceNewSessionKey: @YES};
    CFDictionaryRef info = NULL, entries = NULL;
    if (!status) status = (*api)->OpenSession((__bridge CFURLRef)url, session, (__bridge CFDictionaryRef)options, &info);
    if (!status && !guest && info && CFDictionaryContainsKey(info, kNetFSMountedByGuestKey)) status = EAUTH;
    if (info) CFRelease(info);
    if (!status) status = (*api)->EnumerateShares(session, (__bridge CFDictionaryRef)@{}, &entries);
    @synchronized(self) {
        _session = NULL;
        if (_cancelled) status = ECANCELED;
    }
    (*api)->CloseSession(session);
    NSDictionary *shares = CFBridgingRelease(entries);
    NSMutableArray *names = [NSMutableArray array];
    if (!status) {
        for (NSString *name in shares) {
            NSDictionary *details = shares[name];
            if (![name isKindOfClass:NSString.class] || ![details isKindOfClass:NSDictionary.class]) continue;
            if ([details[(__bridge NSString *)kNetFSPrinterShareKey] boolValue] ||
                [details[(__bridge NSString *)kNetFSIsHiddenKey] boolValue]) continue;
            [names addObject:name];
        }
    }
    _names = [names copy];
    return status;
}
@end
