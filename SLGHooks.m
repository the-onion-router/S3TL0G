#import "SLGHooks.h"
#import "SLGMediaSource.h"
#import "SLGFileWriter.h"
#import "SLGUI.h"
#import <AVFoundation/AVFoundation.h>
#import <Accelerate/Accelerate.h>
#import <CoreImage/CoreImage.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#ifndef SLG_DEBUG
#define SLG_DEBUG 0
#endif
#define SLGLog(fmt, ...) do { if (SLG_DEBUG) NSLog(@"[SetlogMedia] " fmt, ##__VA_ARGS__); } while (0)

static char kSLGTapKey;
static char kSLGProxyKey;

#pragma mark - フォーマット変換

static OSType SLGTargetFormat(AVCaptureVideoDataOutput *output) {
NSNumber *n = output.videoSettings[(id)kCVPixelBufferPixelFormatTypeKey];
OSType fmt = n ? (OSType)n.unsignedIntValue : kCVPixelFormatType_32BGRA;

if (fmt == kCVPixelFormatType_32BGRA ||
fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
return fmt;
}
return kCVPixelFormatType_32BGRA;
}

static CVPixelBufferRef SLGConvertTo(CVPixelBufferRef src, OSType fmt) {
if (!src) return NULL;

if (CVPixelBufferGetPixelFormatType(src) == fmt) {
CVPixelBufferRetain(src);
return src;
}

BOOL fullRange = (fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange);
if (fmt != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange && !fullRange) {
CVPixelBufferRetain(src);
return src;
}

size_t w = CVPixelBufferGetWidth(src);
size_t h = CVPixelBufferGetHeight(src);
if (w < 2 || h < 2 || (w % 2) || (h % 2)) {
CVPixelBufferRetain(src);
return src;
}

CVPixelBufferRef dst = NULL;
NSDictionary *attrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
if (CVPixelBufferCreate(kCFAllocatorDefault, w, h, fmt,
(__bridge CFDictionaryRef)attrs, &dst) != kCVReturnSuccess) {
return NULL;
}

CVPixelBufferLockBaseAddress(src, kCVPixelBufferLock_ReadOnly);
CVPixelBufferLockBaseAddress(dst, 0);

vImage_Buffer sb = {
CVPixelBufferGetBaseAddress(src), h, w, CVPixelBufferGetBytesPerRow(src)
};
vImage_Buffer dy = {
CVPixelBufferGetBaseAddressOfPlane(dst, 0), h, w,
CVPixelBufferGetBytesPerRowOfPlane(dst, 0)
};
vImage_Buffer dc = {
CVPixelBufferGetBaseAddressOfPlane(dst, 1), h / 2, w / 2,
CVPixelBufferGetBytesPerRowOfPlane(dst, 1)
};

vImage_YpCbCrPixelRange range = fullRange
? (vImage_YpCbCrPixelRange){0, 128, 255, 255, 255, 255, 1, 0}
: (vImage_YpCbCrPixelRange){16, 128, 235, 240, 255, 255, 1, 255};

vImage_ARGBToYpCbCr info;
vImageConvert_ARGBToYpCbCr_GenerateConversion(kvImage_ARGBToYpCbCrMatrix_ITU_R_709_2,
&range, &info,
kvImageARGB8888, kvImage420Yp8_CbCr8,
kvImageNoFlags);

const uint8_t permuteMap[4] = {0, 1, 2, 3};
vImage_Error err = vImageConvert_ARGB8888To420Yp8_CbCr8(
&sb, &dy, &dc, &info, permuteMap, kvImageNoFlags);

CVPixelBufferUnlockBaseAddress(dst, 0);
CVPixelBufferUnlockBaseAddress(src, kCVPixelBufferLock_ReadOnly);

if (err != kvImageNoError) {
CVPixelBufferRelease(dst);
CVPixelBufferRetain(src);
return src;
}
return dst;
}

#pragma mark - リアルタイム差し替え

@interface SLGVideoTap : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
@property (nonatomic, strong, nullable) id original;
@property (nonatomic, weak, nullable) AVCaptureVideoDataOutput *output;
@property (nonatomic, assign) CMTime lastPTS;
@end

@implementation SLGVideoTap

- (instancetype)init {
if ((self = [super init])) _lastPTS = kCMTimeInvalid;
return self;
}

- (CMSampleBufferRef)slg_sampleBufferWith:(CVPixelBufferRef)pb
pts:(CMTime)pts
duration:(CMTime)dur {
CMVideoFormatDescriptionRef fmt = NULL;
if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pb, &fmt) != noErr) {
return NULL;
}

CMSampleTimingInfo timing = {
.duration = dur,
.presentationTimeStamp = pts,
.decodeTimeStamp = kCMTimeInvalid,
};

CMSampleBufferRef sb = NULL;
OSStatus st = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pb, fmt, &timing, &sb);
CFRelease(fmt);
return (st == noErr) ? sb : NULL;
}

- (CMSampleBufferRef)slg_replacementFor:(CMSampleBufferRef)sb {
SLGMediaSource *src = [SLGMediaSource shared];
if (!src.isReady) return NULL;

CMTime pts = CMSampleBufferGetPresentationTimeStamp(sb);
CMTime dur = CMSampleBufferGetDuration(sb);

CMTime delta = CMTimeMake(1, 30);
if (CMTIME_IS_VALID(self.lastPTS)) {
CMTime d = CMTimeSubtract(pts, self.lastPTS);
double s = CMTimeGetSeconds(d);
if (s > 0 && s < 0.5) delta = d;
}
self.lastPTS = pts;

CVPixelBufferRef bgra = [src copyFrameForAdvance:delta];
if (!bgra) return NULL;

CVPixelBufferRef converted = SLGConvertTo(bgra, SLGTargetFormat(self.output));
CVPixelBufferRelease(bgra);
if (!converted) return NULL;

CMSampleBufferRef result = [self slg_sampleBufferWith:converted pts:pts duration:dur];
CVPixelBufferRelease(converted);
return result;
}

- (void)captureOutput:(AVCaptureOutput *)output
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
fromConnection:(AVCaptureConnection *)connection {
CMSampleBufferRef replacement = [self slg_replacementFor:sampleBuffer];
id orig = self.original;

if ([orig respondsToSelector:_cmd]) {
[orig captureOutput:output
didOutputSampleBuffer:(replacement ?: sampleBuffer)
fromConnection:connection];
}

if (replacement) CFRelease(replacement);
}

- (void)captureOutput:(AVCaptureOutput *)output
didDropSampleBuffer:(CMSampleBufferRef)sampleBuffer
fromConnection:(AVCaptureConnection *)connection {
id orig = self.original;
if ([orig respondsToSelector:_cmd]) {
[orig captureOutput:output didDropSampleBuffer:sampleBuffer fromConnection:connection];
}
}

@end

#pragma mark - 録画後の差し替え

@interface SLGRecordingProxy : NSObject <AVCaptureFileOutputRecordingDelegate>
@property (nonatomic, strong, nullable) id original;
@property (nonatomic, weak, nullable) AVCaptureMovieFileOutput *output;
@end

@implementation SLGRecordingProxy

- (void)captureOutput:(AVCaptureFileOutput *)output
didStartRecordingToOutputFileAtURL:(NSURL *)fileURL
fromConnections:(NSArray<AVCaptureConnection *> *)connections {
id orig = self.original;
if ([orig respondsToSelector:_cmd]) {
[orig captureOutput:output
didStartRecordingToOutputFileAtURL:fileURL
fromConnections:connections];
}
}

- (void)captureOutput:(AVCaptureFileOutput *)output
didFinishRecordingToOutputFileAtURL:(NSURL *)outputFileURL
fromConnections:(NSArray<AVCaptureConnection *> *)connections
error:(NSError *)error {
NSError *replaceError = nil;
SLGMediaSource *src = [SLGMediaSource shared];

if (!error && src.isReady) {
BOOL ok = [SLGFileWriter replaceVideoTrackInFileAtURL:outputFileURL
withSource:src
error:&replaceError];
SLGLog(@"replace %@ -> %d %@", outputFileURL.lastPathComponent, ok, replaceError);
if (!ok && replaceError) error = replaceError;
}

id orig = self.original;
if ([orig respondsToSelector:_cmd]) {
[orig captureOutput:output
didFinishRecordingToOutputFileAtURL:outputFileURL
fromConnections:connections
error:error];
}

objc_setAssociatedObject(self.output, &kSLGProxyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@end

#pragma mark - 静止画差し替え

static NSData *SLGJPEGFromPixelBuffer(CVPixelBufferRef pb, CGFloat quality) {
CIImage *ci = [CIImage imageWithCVPixelBuffer:pb];
if (!ci) return nil;

static CIContext *ctx;
static dispatch_once_t once;
dispatch_once(&once, ^{ ctx = [CIContext contextWithOptions:nil]; });

CGImageRef cg = [ctx createCGImage:ci fromRect:ci.extent];
if (!cg) return nil;

UIImage *img = [UIImage imageWithCGImage:cg];
CGImageRelease(cg);
return UIImageJPEGRepresentation(img, quality);
}

static CMSampleBufferRef SLGStillSampleBuffer(CVPixelBufferRef pb, CMFormatDescriptionRef fmt) {
NSData *jpeg = SLGJPEGFromPixelBuffer(pb, 0.95);
if (!jpeg || !fmt) return NULL;

CMBlockBufferRef bb = NULL;
if (CMBlockBufferCreateWithMemoryBlock(kCFAllocatorDefault, NULL, jpeg.length,
kCFAllocatorDefault, NULL, 0, jpeg.length, 0, &bb) != noErr) {
return NULL;
}
CMBlockBufferReplaceDataBytes(jpeg.bytes, bb, 0, jpeg.length);

CMSampleTimingInfo timing = {
.duration = CMTimeMake(1, 30),
.presentationTimeStamp = CMClockGetTime(CMClockGetHostTimeClock()),
.decodeTimeStamp = kCMTimeInvalid,
};
size_t sizes[1] = { jpeg.length };

CMSampleBufferRef sb = NULL;
OSStatus st = CMSampleBufferCreateReady(kCFAllocatorDefault, bb, fmt, 1, 1, &timing, 1, sizes, &sb);
CFRelease(bb);
return (st == noErr) ? sb : NULL;
}

#pragma mark - フック本体

static IMP SLGOrigAddOutput;
static IMP SLGOrigSetDelegate;
static IMP SLGOrigStartRecording;
static IMP SLGOrigCaptureStill;
static IMP SLGOrigViewDidAppear;
static IMP SLGOrigViewDidLayout;
static IMP SLGOrigViewWillDisappear;
static BOOL SLGAddOutputInstalled;
static BOOL SLGSetDelegateInstalled;
static BOOL SLGStartRecordingInstalled;
static BOOL SLGCaptureStillInstalled;
static BOOL SLGViewDidAppearInstalled;
static BOOL SLGViewDidLayoutInstalled;
static BOOL SLGViewWillDisappearInstalled;

static void SLGAddOutput(AVCaptureSession *self, SEL _cmd, AVCaptureOutput *output) {
if ([output isKindOfClass:[AVCaptureVideoDataOutput class]]) {
AVCaptureVideoDataOutput *vo = (AVCaptureVideoDataOutput *)output;
id current = vo.sampleBufferDelegate;

if (current && ![current isKindOfClass:[SLGVideoTap class]]) {
SLGVideoTap *tap = [SLGVideoTap new];
tap.original = current;
tap.output = vo;
objc_setAssociatedObject(vo, &kSLGTapKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
[vo setSampleBufferDelegate:tap queue:dispatch_get_main_queue()];
}

SLGLog(@"addOutput: AVCaptureVideoDataOutput (realtime)");
} else if ([output isKindOfClass:[AVCaptureMovieFileOutput class]]) {
SLGLog(@"addOutput: AVCaptureMovieFileOutput (post-record)");
} else if ([output isKindOfClass:[AVCaptureStillImageOutput class]]) {
SLGLog(@"addOutput: AVCaptureStillImageOutput (still)");
} else if ([output isKindOfClass:[AVCapturePhotoOutput class]]) {
SLGLog(@"addOutput: AVCapturePhotoOutput (unsupported)");
[[SLGUI shared] noteWarning:@"PhotoOutput"];
} else {
SLGLog(@"addOutput: %@", NSStringFromClass([output class]));
}

if (SLGOrigAddOutput) {
((void (*)(id, SEL, AVCaptureOutput *))SLGOrigAddOutput)(self, _cmd, output);
}
}

static void SLGSetDelegate(AVCaptureVideoDataOutput *self, SEL _cmd,
id delegate, dispatch_queue_t queue) {
if (!SLGOrigSetDelegate) return;

if (!delegate) {
((void (*)(id, SEL, id, dispatch_queue_t))SLGOrigSetDelegate)(self, _cmd, nil, queue);
return;
}

SLGVideoTap *tap = objc_getAssociatedObject(self, &kSLGTapKey);
if (!tap) {
tap = [SLGVideoTap new];
tap.output = self;
objc_setAssociatedObject(self, &kSLGTapKey, tap, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
tap.original = delegate;

((void (*)(id, SEL, id, dispatch_queue_t))SLGOrigSetDelegate)(self, _cmd, tap, queue);
}

static void SLGStartRecording(AVCaptureMovieFileOutput *self, SEL _cmd,
NSURL *url, id<AVCaptureFileOutputRecordingDelegate> delegate) {
if (!SLGOrigStartRecording) return;

if (![SLGMediaSource shared].isReady || !delegate || self.isRecording) {
((void (*)(id, SEL, NSURL *, id))SLGOrigStartRecording)(self, _cmd, url, delegate);
return;
}

SLGRecordingProxy *proxy = [SLGRecordingProxy new];
proxy.original = delegate;
proxy.output = self;
objc_setAssociatedObject(self, &kSLGProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

SLGLog(@"startRecording -> proxy");
((void (*)(id, SEL, NSURL *, id))SLGOrigStartRecording)(self, _cmd, url, proxy);
}

static void SLGCaptureStill(AVCaptureStillImageOutput *self, SEL _cmd,
AVCaptureConnection *connection,
void (^handler)(CMSampleBufferRef, NSError *)) {
if (!SLGOrigCaptureStill) return;

SLGMediaSource *src = [SLGMediaSource shared];

if (!src.isReady || src.kind != SLGSourceKindStill || !handler) {
((void (*)(id, SEL, AVCaptureConnection *, id))SLGOrigCaptureStill)(self, _cmd, connection, handler);
return;
}

CVPixelBufferRef pb = [src copyStillFrame];
if (!pb) {
((void (*)(id, SEL, AVCaptureConnection *, id))SLGOrigCaptureStill)(self, _cmd, connection, handler);
return;
}

CMFormatDescriptionRef fmt = connection.inputPorts.firstObject.formatDescription;
CMSampleBufferRef sb = SLGStillSampleBuffer(pb, fmt);
CVPixelBufferRelease(pb);

if (!sb) {
((void (*)(id, SEL, AVCaptureConnection *, id))SLGOrigCaptureStill)(self, _cmd, connection, handler);
return;
}

SLGLog(@"still replaced");
handler(sb, nil);
CFRelease(sb);
}

#pragma mark - GUI hooks

static void SLGViewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
if (SLGOrigViewDidAppear) {
((void (*)(id, SEL, BOOL))SLGOrigViewDidAppear)(self, _cmd, animated);
}
[[SLGUI shared] attachToViewController:self];
}

static void SLGViewDidLayout(UIViewController *self, SEL _cmd) {
if (SLGOrigViewDidLayout) ((void (*)(id, SEL))SLGOrigViewDidLayout)(self, _cmd);
[[SLGUI shared] layoutForViewController:self];
}

static void SLGViewWillDisappear(UIViewController *self, SEL _cmd, BOOL animated) {
[[SLGUI shared] detachFromViewController:self];
if (SLGOrigViewWillDisappear) {
((void (*)(id, SEL, BOOL))SLGOrigViewWillDisappear)(self, _cmd, animated);
}
}

#pragma mark - 設置

static BOOL SLGInstall(Class cls, SEL sel, IMP imp, IMP *store, BOOL *installed) {
if (*installed) return YES;
if (!cls) return NO;

Method m = class_getInstanceMethod(cls, sel);
if (!m) {
SLGLog(@"missing -[%@ %@]", NSStringFromClass(cls), NSStringFromSelector(sel));
return NO;
}
*store = method_setImplementation(m, imp);
*installed = YES;
return YES;
}

BOOL SLGInstallHooks(void) {
BOOL complete = YES;
complete &= SLGInstall([AVCaptureSession class], @selector(addOutput:),
                       (IMP)SLGAddOutput, &SLGOrigAddOutput, &SLGAddOutputInstalled);
complete &= SLGInstall([AVCaptureVideoDataOutput class],
                       @selector(setSampleBufferDelegate:queue:),
                       (IMP)SLGSetDelegate, &SLGOrigSetDelegate, &SLGSetDelegateInstalled);
complete &= SLGInstall([AVCaptureMovieFileOutput class],
                       @selector(startRecordingToOutputFileURL:recordingDelegate:),
                       (IMP)SLGStartRecording, &SLGOrigStartRecording, &SLGStartRecordingInstalled);
complete &= SLGInstall([AVCaptureStillImageOutput class],
                       @selector(captureStillImageAsynchronouslyFromConnection:completionHandler:),
                       (IMP)SLGCaptureStill, &SLGOrigCaptureStill, &SLGCaptureStillInstalled);
complete &= SLGInstall([UIViewController class], @selector(viewDidAppear:),
                       (IMP)SLGViewDidAppear, &SLGOrigViewDidAppear, &SLGViewDidAppearInstalled);
complete &= SLGInstall([UIViewController class], @selector(viewDidLayoutSubviews),
                       (IMP)SLGViewDidLayout, &SLGOrigViewDidLayout, &SLGViewDidLayoutInstalled);
complete &= SLGInstall([UIViewController class], @selector(viewWillDisappear:),
                       (IMP)SLGViewWillDisappear, &SLGOrigViewWillDisappear,
                       &SLGViewWillDisappearInstalled);
return complete;
}

static void SLGAttemptInstallHooks(void) {
static NSUInteger retries = 0;
if (SLGInstallHooks()) {
SLGLog(@"hooks installed");
return;
}

if (retries++ < 10) {
SLGLog(@"hooks unavailable; retrying (%lu/10)", (unsigned long)retries);
dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC / 2)),
               dispatch_get_main_queue(), ^{
SLGAttemptInstallHooks();
});
} else {
NSLog(@"[SetlogMedia] hooks could not be installed after 10 retries");
}
}

__attribute__((constructor))
static void SetlogMediaInit(void) {
dispatch_async(dispatch_get_main_queue(), ^{
@autoreleasepool {
SLGAttemptInstallHooks();
}
});
}
