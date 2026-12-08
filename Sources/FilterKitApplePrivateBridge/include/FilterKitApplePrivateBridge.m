#import "FilterKitApplePrivateBridge.h"
#import <objc/runtime.h>
#import <math.h>

FKIconLookupStatus FKLookupApplicationIcon(NSString *bundleIdentifier, CGFloat scale, UIImage **imageOut) {
    if (imageOut) *imageOut = nil;
    @try {
        SEL selector = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
        Method method = class_getClassMethod(UIImage.class, selector);
        if (!method) return FKIconLookupStatusUnavailable;
        typedef id (*IconFunction)(id, SEL, NSString *, NSInteger, CGFloat);
        IconFunction function = (IconFunction)method_getImplementation(method);
        id value = function(UIImage.class, selector, bundleIdentifier, 0, scale);
        if (![value isKindOfClass:UIImage.class]) return FKIconLookupStatusEmptyImage;
        UIImage *image = (UIImage *)value;
        if (!isfinite(image.size.width) || !isfinite(image.size.height) || image.size.width <= 0 || image.size.height <= 0)
            return FKIconLookupStatusEmptyImage;
        if (imageOut) *imageOut = image;
        return FKIconLookupStatusSuccess;
    } @catch (NSException *exception) {
        (void)exception;
        return FKIconLookupStatusException;
    }
}
