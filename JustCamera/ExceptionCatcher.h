#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` inside `@try/@catch`. Returns an NSError if an NSException
/// escaped (Realm raises those for mmap / std::bad_alloc). Swift `do/catch`
/// does not see them.
@interface ExceptionCatcher : NSObject
+ (NSError * _Nullable)catching:(void (NS_NOESCAPE ^)(void))block;
@end

NS_ASSUME_NONNULL_END
