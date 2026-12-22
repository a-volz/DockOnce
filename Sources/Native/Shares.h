#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface DOShares : NSObject
// Empty share selects IPC$ enumeration. Otherwise list one relative directory.
- (int32_t)readServer:(NSString *)server share:(NSString *)share path:(NSString *)path
             username:(nullable NSString *)user domain:(nullable NSString *)domain
             password:(nullable NSString *)password
    NS_SWIFT_NAME(read(server:share:path:username:domain:password:));
- (void)cancel;
@property(nonatomic, readonly, copy) NSArray<NSString *> *names;
@end
NS_ASSUME_NONNULL_END
