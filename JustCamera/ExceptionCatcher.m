#import "ExceptionCatcher.h"

@implementation ExceptionCatcher

+ (NSError *)catching:(void (NS_NOESCAPE ^)(void))block {
    @try {
        block();
        return nil;
    } @catch (NSException *exception) {
        return [NSError errorWithDomain:@"RealmException"
                                   code:1
                               userInfo:@{
            NSLocalizedDescriptionKey: exception.reason ?: exception.name,
            @"name": exception.name ?: @""
        }];
    }
}

@end
