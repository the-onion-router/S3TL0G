objc
#import "SLGUI.h"
#import "SLGMediaSource.h"
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <objc/runtime.h>

#ifndef SLG_DEBUG
#define SLG_DEBUG 0
#endif
#define SLGLog(fmt, ...) do { if (SLG_DEBUG) NSLog(@"[SetlogMedia] " fmt, ##__VA_ARGS__); } while (0)

static char kSLGAttachedKey;
static NSString *const SLGPersistKey = @"source";

static NSURL *SLGTempDirectory(void) {
static NSURL *dir;
static dispatch_once_t once;
dispatch_once(&once, ^{
dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"SetlogMedia"]
isDirectory:YES];
[[NSFileManager defaultManager] createDirectoryAtURL:dir
withIntermediateDirectories:YES
attributes:nil
error:NULL];
});
return dir;
}

static NSURL *SLGPersistDirectory(void) {
static NSURL *dir;
static dispatch_once_t once;
dispatch_once(&once, ^{
NSString *base = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
NSUserDomainMask, YES) firstObject];
dir = [NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"SetlogMedia"]
isDirectory:YES];
[[NSFileManager defaultManager] createDirectoryAtURL:dir
withIntermediateDirectories:YES
attributes:nil
error:NULL];
});
return dir;
}

static BOOL SLGHasPreviewLayer(UIView *view) {
if ([view.layer isKindOfClass:[AVCaptureVideoPreviewLayer class]]) return YES;
for (CALayer *l in view.layer.sublayers) {
if ([l isKindOfClass:[AVCaptureVideoPreviewLayer class]]) return YES;
}
for (UIView *sub in view.subviews) {
if (SLGHasPreviewLayer(sub)) return YES;
}
return NO;
}

@interface SLGUI ()
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIImageView *thumb;
@property (nonatomic, strong) UILabel *label;
@property (nonatomic, strong) UIButton *addButton;
@property (nonatomic, strong) UIButton *clearButton;
@property (nonatomic, weak) UIViewController *host;
@property (nonatomic, assign) CGFloat offsetY;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, copy, nullable) NSString *warning;
@end

@implementation SLGUI

+ (instancetype)shared {
static SLGUI *inst;
static dispatch_once_t once;
dispatch_once(&once, ^{ inst = [SLGUI new]; });
return inst;
}

#pragma mark - 判定

- (BOOL)shouldAttachTo:(UIViewController *)vc {
if (!vc || !vc.isViewLoaded || vc.isBeingDismissed || vc.isMovingFromParentViewController) {
return NO;
}
if (objc_getAssociatedObject(vc, &kSLGAttachedKey)) return NO;
if (CGRectGetWidth(vc.view.bounds) < 120 || CGRectGetHeight(vc.view.bounds) < 120) return NO;

NSString *name = NSStringFromClass([vc class]);

static NSArray<NSString *> *skip;
static dispatch_once_t once;
dispatch_once(&once, ^{
skip = @[@"PHPicker", @"UIAlertController", @"UIImagePickerController",
@"UIInputWindowController", @"_UIAlertControllerShimPresenter"];
});
for (NSString *s in skip) {
if ([name containsString:s]) return NO;
}

if (SLGHasPreviewLayer(vc.view)) return YES;

static NSArray<NSString *> *hints;
dispatch_once(&once, ^{
hints = @[@"Camera", @"Capture", @"Shoot", @"Record", @"Recorder", @"Preview"];
});
for (NSString *h in hints) {
if ([name containsString:h]) return YES;
}

return NO;
}

#pragma mark - 接続

- (void)attachToViewController:(UIViewController *)vc {
if (![self shouldAttachTo:vc]) return;

objc_setAssociatedObject(vc, &kSLGAttachedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
self.host = vc;

[self slg_buildPanel];
[vc.view addSubview:self.panel];
[self layoutForViewController:vc];
[self slg_refresh];

static dispatch_once_t once;
dispatch_once(&once, ^{ [self slg_restorePersisted]; });

SLGLog(@"attached to %@", NSStringFromClass([vc class]));
}

- (void)layoutForViewController:(UIViewController *)vc {
if (!self.panel || self.host != vc || self.panel.superview != vc.view) return;

CGSize size = CGSizeMake(88.0, 112.0);
CGRect bounds = vc.view.bounds;
UIEdgeInsets safe = vc.view.safeAreaInsets;

CGFloat x = bounds.size.width - size.width - 12.0 - safe.right;
CGFloat y = CGRectGetMidY(bounds) - (size.height / 2.0) + self.offsetY;
CGFloat minY = safe.top + 12.0;
CGFloat maxY = bounds.size.height - size.height - safe.bottom - 12.0;
y = MAX(minY, MIN(y, MAX(minY, maxY)));

self.panel.frame = CGRectMake(x, y, size.width, size.height);
}

- (void)detachFromViewController:(UIViewController *)vc {
if (self.host != vc) return;
[self.panel removeFromSuperview];
objc_setAssociatedObject(vc, &kSLGAttachedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
self.host = nil;
}

#pragma mark - UI

- (void)slg_buildPanel {
if (self.panel) return;

UIView *panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 88, 112)];
panel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
panel.layer.cornerRadius = 12.0;
panel.layer.borderWidth = 1.0;
panel.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.25].CGColor;
panel.clipsToBounds = YES;

UIImageView *thumb = [[UIImageView alloc] initWithFrame:panel.bounds];
thumb.contentMode = UIViewContentModeScaleAspectFill;
thumb.clipsToBounds = YES;
thumb.hidden = YES;
[panel addSubview:thumb];

UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 84, 88, 20)];
label.text = @"素材";
label.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
label.textColor = [UIColor whiteColor];
label.textAlignment = NSTextAlignmentCenter;
label.adjustsFontSizeToFitWidth = YES;
label.minimumScaleFactor = 0.7;
label.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.45];
[panel addSubview:label];

UIButton *add = [UIButton buttonWithType:UIButtonTypeSystem];
add.frame = panel.bounds;
add.tintColor = [UIColor whiteColor];
add.titleLabel.font = [UIFont systemFontOfSize:30.0 weight:UIFontWeightLight];
[add setTitle:@"＋" forState:UIControlStateNormal];
[add addTarget:self action:@selector(slg_pick) forControlEvents:UIControlEventTouchUpInside];
[panel addSubview:add];

UIButton *clear = [UIButton buttonWithType:UIButtonTypeSystem];
clear.frame = CGRectMake(88 - 26, 2, 24, 24);
clear.tintColor = [UIColor whiteColor];
clear.titleLabel.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightBold];
[clear setTitle:@"×" forState:UIControlStateNormal];
clear.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
clear.layer.cornerRadius = 12.0;
clear.hidden = YES;
[clear addTarget:self action:@selector(slg_clear) forControlEvents:UIControlEventTouchUpInside];
[panel addSubview:clear];

UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self
action:@selector(slg_pan:)];
[panel addGestureRecognizer:pan];

self.panel = panel;
self.thumb = thumb;
self.label = label;
self.addButton = add;
self.clearButton = clear;
}

- (void)noteWarning:(NSString *)text {
dispatch_async(dispatch_get_main_queue(), ^{
self.warning = text;
[self slg_refresh];
});
}

- (void)slg_refresh {
BOOL ready = [SLGMediaSource shared].isReady;
BOOL busy = self.busy;

self.addButton.hidden = ready || busy;
self.thumb.hidden = !ready;
self.clearButton.hidden = !ready || busy;

UIColor *tint = self.warning ? [UIColor systemYellowColor] : [UIColor whiteColor];
self.label.textColor = tint;

if (busy) {
self.label.text = @"読込中";
} else if (ready) {
self.label.text = ([SLGMediaSource shared].kind == SLGSourceKindMovie) ? @"動画" : @"静止画";
} else {
self.label.text = self.warning ? [NSString stringWithFormat:@"!%@", self.warning] : @"素材";
}
}

- (void)slg_pan:(UIPanGestureRecognizer *)gr {
if (!self.host) return;

if (gr.state == UIGestureRecognizerStateChanged) {
CGPoint t = [gr translationInView:self.host.view];
self.offsetY += t.y;
[gr setTranslation:CGPointZero inView:self.host.view];
[self layoutForViewController:self.host];
}
}

- (void)slg_pick {
if (self.busy || !self.host) return;

PHPickerConfiguration *config = [PHPickerConfiguration new];
config.filter = [PHPickerFilter anyFilterMatchingSubfilters:
@[[PHPickerFilter imagesFilter], [PHPickerFilter videosFilter]]];
config.selectionLimit = 1;
config.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;

PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
picker.delegate = self;
[self.host presentViewController:picker animated:YES completion:nil];
}

- (void)slg_clear {
[[SLGMediaSource shared] unload];
[[NSUserDefaults standardUserDefaults] removeObjectForKey:SLGPersistKey];

for (NSURL *old in [[NSFileManager defaultManager] contentsOfDirectoryAtURL:SLGPersistDirectory()
includingPropertiesForKeys:nil
options:0
error:NULL]) {
[[NSFileManager defaultManager] removeItemAtURL:old error:NULL];
}

self.thumb.image = nil;
[self slg_refresh];
SLGLog(@"cleared");
}

#pragma mark - 永続化

- (void)slg_restorePersisted {
NSString *name = [[NSUserDefaults standardUserDefaults] stringForKey:SLGPersistKey];
if (!name) return;

NSURL *url = [SLGPersistDirectory() URLByAppendingPathComponent:name];
if (![[NSFileManager defaultManager] fileExistsAtPath:url.path]) return;

dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
NSError *error = nil;
BOOL ok = [[SLGMediaSource shared] loadItemAtURL:url error:&error];
dispatch_async(dispatch_get_main_queue(), ^{
[self slg_refresh];
if (ok) [self slg_updateThumb];
SLGLog(@"restore %@ -> %d", name, ok);
});
});
}

- (void)slg_persist:(NSURL *)url {
NSFileManager *fm = [NSFileManager defaultManager];
NSURL *dir = SLGPersistDirectory();
NSURL *dst = [dir URLByAppendingPathComponent:url.lastPathComponent];

[fm removeItemAtURL:dst error:NULL];

NSError *error = nil;
if (![fm copyItemAtURL:url toURL:dst error:&error]) {
SLGLog(@"persist failed %@", error);
return;
}

[[NSUserDefaults standardUserDefaults] setObject:dst.lastPathComponent forKey:SLGPersistKey];

for (NSURL *old in [fm contentsOfDirectoryAtURL:dir
includingPropertiesForKeys:nil
options:0
error:NULL]) {
if ([old.lastPathComponent isEqualToString:dst.lastPathComponent]) continue;
[fm removeItemAtURL:old error:NULL];
}
}

#pragma mark - PHPicker

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
[picker dismissViewControllerAnimated:YES completion:nil];

PHPickerResult *result = results.firstObject;
if (!result) return;

NSItemProvider *provider = result.itemProvider;
NSString *typeID = nil;

if ([provider hasItemConformingToTypeIdentifier:@"public.movie"]) {
typeID = @"public.movie";
} else if ([provider hasItemConformingToTypeIdentifier:@"public.image"]) {
typeID = @"public.image";
}
if (!typeID) return;

self.busy = YES;
[self slg_refresh];

__weak typeof(self) weakSelf = self;
[provider loadFileRepresentationForTypeIdentifier:typeID completionHandler:^(NSURL *url, NSError *error) {
if (!url || error) {
dispatch_async(dispatch_get_main_queue(), ^{
weakSelf.busy = NO;
[weakSelf slg_refresh];
SLGLog(@"load failed %@", error);
});
return;
}

NSURL *dst = [SLGTempDirectory() URLByAppendingPathComponent:url.lastPathComponent];
NSFileManager *fm = [NSFileManager defaultManager];
[fm removeItemAtURL:dst error:NULL];

NSError *copyError = nil;
if (![fm copyItemAtURL:url toURL:dst error:&copyError]) {
dispatch_async(dispatch_get_main_queue(), ^{
weakSelf.busy = NO;
[weakSelf slg_refresh];
SLGLog(@"copy failed %@", copyError);
});
return;
}

dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
NSError *loadError = nil;
BOOL ok = [[SLGMediaSource shared] loadItemAtURL:dst error:&loadError];
if (ok) [weakSelf slg_persist:dst];

dispatch_async(dispatch_get_main_queue(), ^{
weakSelf.busy = NO;
[weakSelf slg_refresh];
if (ok) [weakSelf slg_updateThumb];
SLGLog(@"load %@ -> %d %@", dst.lastPathComponent, ok, loadError);
});
});
}];
}

- (void)slg_updateThumb {
SLGMediaSource *src = [SLGMediaSource shared];
if (!src.isReady) {
self.thumb.image = nil;
return;
}

CVPixelBufferRef pb = (src.kind == SLGSourceKindStill)
? [src copyStillFrame]
: [src copyFrameAtTime:CMTimeMake(1, 30)];
if (!pb) return;

CIImage *ci = [CIImage imageWithCVPixelBuffer:pb];
static CIContext *ctx;
static dispatch_once_t once;
dispatch_once(&once, ^{ ctx = [CIContext contextWithOptions:nil]; });

CGImageRef cg = ci ? [ctx createCGImage:ci fromRect:ci.extent] : NULL;
if (cg) {
self.thumb.image = [UIImage imageWithCGImage:cg];
CGImageRelease(cg);
}
CVPixelBufferRelease(pb);
}

@end
