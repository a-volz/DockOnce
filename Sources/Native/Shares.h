#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface DOShares : NSObject
// Enumerate disk shares via IPC$.
- (int32_t)readServer:(NSString *)server
             username:(nullable NSString *)user domain:(nullable NSString *)domain
             password:(nullable NSString *)password
    NS_SWIFT_NAME(read(server:username:domain:password:));
- (void)cancel;
@property(nonatomic, readonly) uint32_t serverStatus;
@property(nonatomic, readonly, copy) NSArray<NSString *> *names;
@end
NS_ASSUME_NONNULL_END
