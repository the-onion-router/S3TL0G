objc
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <PhotosUI/PhotosUI.h>

NS_ASSUME_NONNULL_BEGIN

@interface SLGUI : NSObject <PHPickerViewControllerDelegate>

@property (class, nonatomic, readonly) SLGUI *shared;

- (BOOL)shouldAttachTo:(UIViewController *)vc;
- (void)attachToViewController:(UIViewController *)vc;
- (void)layoutForViewController:(UIViewController *)vc;
- (void)detachFromViewController:(UIViewController *)vc;

- (void)noteWarning:(nullable NSString *)text;

@end

NS_ASSUME_NONNULL_END
