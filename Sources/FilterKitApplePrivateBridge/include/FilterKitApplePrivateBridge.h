#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, FKIconLookupStatus) {
    FKIconLookupStatusSuccess = 0,
    FKIconLookupStatusUnavailable = 1,
    FKIconLookupStatusEmptyImage = 2,
    FKIconLookupStatusException = 3
};

FOUNDATION_EXPORT FKIconLookupStatus FKLookupApplicationIcon(NSString *bundleIdentifier,
                                                               CGFloat scale,
                                                               UIImage * _Nullable * _Nullable imageOut);
