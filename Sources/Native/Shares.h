#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// Single use. The worker owns the session until CloseSession returns.
@interface DOShares : NSObject
- (int32_t)readURL:(NSURL *)url guest:(BOOL)guest;
- (void)cancel;
@property(nonatomic, readonly, copy) NSArray<NSString *> *names;
@end
NS_ASSUME_NONNULL_END
