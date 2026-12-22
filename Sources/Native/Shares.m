#import "Shares.h"
#include <smb2/smb2.h>
#include <smb2/libsmb2.h>
#include <smb2/libsmb2-raw.h>
#include <smb2/smb2-errors.h>

static int32_t failure(struct smb2_context *ctx, int fallback) {
    switch ((uint32_t)smb2_get_nterror(ctx)) {
        case SMB2_STATUS_LOGON_FAILURE:
        case SMB2_STATUS_WRONG_PASSWORD:
        case SMB2_STATUS_NO_SUCH_USER:
        case SMB2_STATUS_PASSWORD_EXPIRED:
        case SMB2_STATUS_ACCOUNT_DISABLED:
        case SMB2_STATUS_ACCOUNT_LOCKED_OUT:
        case SMB2_STATUS_ACCOUNT_RESTRICTION: return EAUTH;
        case SMB2_STATUS_ACCESS_DENIED: return EACCES;
        case SMB2_STATUS_OBJECT_NAME_NOT_FOUND:
        case SMB2_STATUS_OBJECT_PATH_NOT_FOUND:
        case SMB2_STATUS_BAD_NETWORK_NAME: return ENOENT;
        default: return fallback;
    }
}

@interface DOShares ()
@property(atomic) BOOL cancelled;
@end

@implementation DOShares
- (void)cancel { self.cancelled = YES; }

// The background worker alone owns and tears down the connection.
- (int32_t)readServer:(NSString *)server share:(NSString *)share path:(NSString *)path
             username:(NSString *)user domain:(NSString *)domain password:(NSString *)password {
    if (self.cancelled) return ECANCELED;
    struct smb2_context *ctx = smb2_init_context();
    if (!ctx) return ENOMEM;
    smb2_set_timeout(ctx, 10);
    smb2_set_security_mode(ctx, SMB2_NEGOTIATE_SIGNING_ENABLED);
    if (user) smb2_set_sign(ctx, 1);
    smb2_set_user(ctx, user ? user.UTF8String : "Guest");
    if (domain) smb2_set_domain(ctx, domain.UTF8String);
    smb2_set_password(ctx, password ? password.UTF8String : "");
    NSMutableArray *names = [NSMutableArray array];
    int status = smb2_connect_share(ctx, server.UTF8String, share.length ? share.UTF8String : "IPC$", NULL);
    if (status < 0) {
        status = failure(ctx, -status);
    } else if (!self.cancelled && !share.length) {
        struct smb2_share_enum_reply *reply = smb2_share_enum_sync(ctx, SMB2_SHARE_INFO_1);
        if (!reply) status = failure(ctx, EIO);
        else {
            for (uint32_t i = 0; i < reply->entries_read && !self.cancelled; ++i) {
                struct smb2_share_info_1 entry = reply->share_info.info_1[i];
                if ((entry.type & ~SMB2_SHARE_TYPE_TEMPORARY) != SMB2_SHARE_TYPE_DISKTREE || !entry.netname) continue;
                NSString *name = [NSString stringWithUTF8String:entry.netname];
                if (name) [names addObject:name];
            }
            smb2_free_data(ctx, reply);
        }
    } else if (!self.cancelled) {
        struct smb2dir *dir = smb2_opendir(ctx, path.UTF8String);
        if (!dir) status = failure(ctx, EIO);
        else {
            struct smb2dirent *entry;
            while (!self.cancelled && (entry = smb2_readdir(ctx, dir))) {
                if (entry->st.smb2_type != SMB2_TYPE_DIRECTORY || !entry->name) continue;
                NSString *name = [NSString stringWithUTF8String:entry->name];
                if (name) [names addObject:name];
            }
            smb2_closedir(ctx, dir);
        }
    }
    smb2_destroy_context(ctx);
    _names = names.copy;
    return self.cancelled ? ECANCELED : status;
}
@end
