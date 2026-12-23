// Exercise the same context initialization as share discovery, without network I/O.
#import "../Sources/Native/Shares.m"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        struct smb2_context *ctx = smb2_init_context();
        assert(ctx);
        configureAccount(ctx, @"alex", @"WORKGROUP", @"test");
        assert(strcmp(smb2_get_domain(ctx), "WORKGROUP") == 0);
        configureAccount(ctx, @"alex", nil, @"test");
        assert(smb2_get_domain(ctx) == NULL);
        assert(strcmp(smb2_get_user(ctx), "alex") == 0);
        assert(strlen(smb2_get_workstation(ctx)) > 0);
        configureAccount(ctx, nil, nil, nil);
        assert(strcmp(smb2_get_user(ctx), "guest") == 0);
        assert(strcmp(smb2_get_domain(ctx), "") == 0);
        smb2_destroy_context(ctx);
        puts("PASS SMB automatic domain, explicit domain, workstation and guest");
    }
}
