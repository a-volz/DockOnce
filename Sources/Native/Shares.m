#import "Shares.h"
#include <smb2/smb2.h>
#include <smb2/libsmb2.h>
#include <smb2/libsmb2-raw.h>
#include <smb2/smb2-errors.h>
#include <smb2/libsmb2-dcerpc.h>
#include <smb2/libsmb2-dcerpc-srvsvc.h>
#include <poll.h>

typedef struct {
    BOOL done;
    int status;
    void *data;
} Result;

static void finished(struct smb2_context *ctx, int status, void *data, void *opaque) {
    Result *result = opaque;
    *result = (Result){YES, status, data};
}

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

// Keep callback storage alive through context teardown, even on cancellation.
// Service one ready socket at a time: connecting may invalidate all other fds.
- (int)waitFor:(Result *)result context:(struct smb2_context *)ctx started:(int)rc {
    if (rc < 0) return failure(ctx, -rc);
    while (!result->done) {
        if (self.cancelled) return ECANCELED;
        int delay;
        size_t count;
        const t_socket *sockets = smb2_get_fds(ctx, &count, &delay);
        if (!count || !sockets) return failure(ctx, ENOTCONN);
        if (count > 128) return EOVERFLOW;
        struct pollfd fds[128];
        for (size_t i = 0; i < count; ++i)
            fds[i] = (struct pollfd){sockets[i], smb2_which_events(ctx), 0};
        int ready = poll(fds, (nfds_t)count, delay < 0 ? 250 : delay);
        if (ready < 0) {
            if (errno == EINTR) continue;
            return errno;
        }
        if (self.cancelled) return ECANCELED;
        if (!ready && delay >= 0) rc = smb2_service_fd(ctx, -1, 0);
        else if (!ready) rc = smb2_service(ctx, 0);
        else {
            for (size_t i = 0; i < count; ++i) {
                if (!fds[i].revents) continue;
                rc = smb2_service_fd(ctx, fds[i].fd, fds[i].revents);
                break;
            }
        }
        if (rc < 0 && !result->done) {
            for (size_t i = 0; i < count; ++i) {
                if (fds[i].revents & (POLLERR | POLLHUP)) return failure(ctx, ECONNRESET);
            }
            return failure(ctx, EIO);
        }
    }
    if (result->status == 0) return 0;
    if (result->status == 5) return EACCES; // Windows ERROR_ACCESS_DENIED
    return failure(ctx, result->status < 0 && result->status > -4096 ? -result->status : EIO);
}

- (int32_t)readServer:(NSString *)server share:(NSString *)share path:(NSString *)path
             username:(NSString *)user domain:(NSString *)domain password:(NSString *)password {
    if (self.cancelled) return ECANCELED;
    struct smb2_context *ctx = smb2_init_context();
    if (!ctx) return ENOMEM;
    smb2_set_timeout(ctx, 30);
    smb2_set_security_mode(ctx, SMB2_NEGOTIATE_SIGNING_ENABLED);
    if (user) smb2_set_sign(ctx, 1);
    // Let the server negotiate Apple Local KDC / IAKERB or ordinary SMB.
    // A failed login must never trigger a second attempt with another method.
    smb2_set_authentication(ctx, SMB2_SEC_UNDEFINED);
    smb2_set_encryption_mode(ctx, SMB2_ENCRYPTION_MODE_PREFERRED);
    smb2_set_domain(ctx, domain ? domain.UTF8String : "");
    smb2_set_workstation(ctx, "");
    smb2_set_user(ctx, user ? user.UTF8String : "guest");
    smb2_set_password(ctx, password ? password.UTF8String : "");

    Result connection = {0}, listing = {0};
    NSMutableArray *names = [NSMutableArray array];
    int rc = smb2_connect_share_async(ctx, server.UTF8String, share.length ? share.UTF8String : "IPC$",
                                     NULL, finished, &connection);
    int status = [self waitFor:&connection context:ctx started:rc];
    if (!status && !self.cancelled && !share.length) {
        rc = smb2_share_enum_async(ctx, SHARE_INFO_1, finished, &listing);
        status = [self waitFor:&listing context:ctx started:rc];
        struct srvsvc_NetrShareEnum_rep *reply = listing.data;
        if (!status && (!reply || reply->ses.Level != SHARE_INFO_1)) status = EIO;
        if (!status) {
            struct srvsvc_SHARE_INFO_1_CONTAINER list = reply->ses.ShareInfo.Level1;
            if (list.EntriesRead && (!list.Buffer || !list.Buffer->share_info_1 ||
                                     list.EntriesRead > list.Buffer->max_count)) status = EIO;
            for (uint32_t i = 0; !status && i < list.EntriesRead && !self.cancelled; ++i) {
                struct srvsvc_SHARE_INFO_1 entry = list.Buffer->share_info_1[i];
                if ((entry.type & ~SHARE_TYPE_TEMPORARY) != SHARE_TYPE_DISKTREE || !entry.netname.utf8) continue;
                NSString *name = [NSString stringWithUTF8String:entry.netname.utf8];
                if (name) [names addObject:name];
            }
        }
        if (reply) smb2_free_data(ctx, reply);
    } else if (!status && !self.cancelled) {
        rc = smb2_opendir_async(ctx, path.UTF8String, finished, &listing);
        status = [self waitFor:&listing context:ctx started:rc];
        struct smb2dir *dir = listing.data;
        if (!status && !dir) status = EIO;
        if (dir) {
            struct smb2dirent *entry;
            while (!status && !self.cancelled && (entry = smb2_readdir(ctx, dir))) {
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
