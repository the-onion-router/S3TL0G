#import "SLGMediaSource.h"
#import <Accelerate/Accelerate.h>
#import <ImageIO/ImageIO.h>
#import <VideoToolbox/VideoToolbox.h>

#ifndef SLG_DEBUG
#define SLG_DEBUG 0
#endif
#define SLGLog(fmt, ...) do { if (SLG_DEBUG) NSLog(@"[SetlogMedia] " fmt, ##__VA_ARGS__); } while (0)

#ifndef SLG_MAX_LONG_SIDE
#define SLG_MAX_LONG_SIDE 1920.0
#endif
#ifndef SLG_LOOP_SOURCE
#define SLG_LOOP_SOURCE 1
#endif
#ifndef SLG_MAX_SOURCE_SECONDS
#define SLG_MAX_SOURCE_SECONDS 900.0
#endif

static NSString *const SLGErrorDomain = @"gg.superbot.setlogmedia";

static NSError *SLGError(NSString *msg) {
return [NSError errorWithDomain:SLGErrorDomain
code:1
userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static CGSize SLGFitSize(CGSize s, CGFloat maxLong) {
CGFloat lo = MAX(s.width, s.height);
if (lo <= 0) return CGSizeZero;
CGFloat k = (lo <= maxLong) ? 1.0 : (maxLong / lo);
CGFloat w = floor((s.width * k) / 2.0) * 2.0;
CGFloat h = floor((s.height * k) / 2.0) * 2.0;
return CGSizeMake(MAX(w, 2.0), MAX(h, 2.0));
}

@interface SLGMediaSource ()
@property (nonatomic, readwrite) SLGSourceKind kind;
@property (nonatomic, readwrite, getter=isReady) BOOL ready;
@property (nonatomic, readwrite) CGSize pixelSize;
@property (nonatomic, readwrite) CMTime duration;
@property (nonatomic, readwrite, copy, nullable) NSURL *URL;
@property (nonatomic, readwrite) BOOL hasAudio;
@end

@implementation SLGMediaSource {
NSRecursiveLock *_lock;
AVAsset *_asset;
AVAssetReader *_reader;
AVAssetReaderTrackOutput *_videoOut;
CVPixelBufferPoolRef _pool;
CVPixelBufferRef _current;
CVPixelBufferRef _still;
CMTime _cursor;
CMTime _lastPTS;
uint16_t _rotation;
}

+ (instancetype)shared {
static SLGMediaSource *inst;
static dispatch_once_t once;
dispatch_once(&once, ^{ inst = [SLGMediaSource new]; });
return inst;
}

- (instancetype)init {
if ((self = [super init])) {
_lock = [NSRecursiveLock new];
_kind = SLGSourceKindNone;
_cursor = kCMTimeZero;
_lastPTS = kCMTimeInvalid;
_duration = kCMTimeZero;
}
return self;
}

- (void)dealloc {
[self slg_teardownReader];
if (_pool) CVPixelBufferPoolRelease(_pool);
if (_current) CVPixelBufferRelease(_current);
if (_still) CVPixelBufferRelease(_still);
}

#pragma mark - 読み込み

- (BOOL)loadItemAtURL:(NSURL *)url error:(NSError **)error {
[_lock lock];
[self slg_resetLocked];

if (!url.isFileURL) {
[_lock unlock];
if (error) *error = SLGError(@"ファイルURLではありません");
return NO;
}
if (![[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
[_lock unlock];
if (error) *error = SLGError(@"ファイルが存在しません");
return NO;
}

static NSSet *imageExts;
static dispatch_once_t once;
dispatch_once(&once, ^{
imageExts = [NSSet setWithArray:@[@"jpg", @"jpeg", @"png", @"heic", @"heif",
@"gif", @"webp", @"bmp", @"tif", @"tiff"]];
});

BOOL isImage = [imageExts containsObject:url.pathExtension.lowercaseString];
BOOL ok = isImage ? [self slg_loadStill:url error:error]
: [self slg_loadMovie:url error:error];

[_lock unlock];
return ok;
}

- (void)unload {
[_lock lock];
[self slg_resetLocked];
[_lock unlock];
}

- (void)slg_resetLocked {
[self slg_teardownReader];
if (_pool) { CVPixelBufferPoolRelease(_pool); _pool = NULL; }
if (_current) { CVPixelBufferRelease(_current); _current = NULL; }
if (_still) { CVPixelBufferRelease(_still); _still = NULL; }
_asset = nil;
_kind = SLGSourceKindNone;
_ready = NO;
_pixelSize = CGSizeZero;
_duration = kCMTimeZero;
_URL = nil;
_hasAudio = NO;
_cursor = kCMTimeZero;
_lastPTS = kCMTimeInvalid;
_rotation = 0;
}

- (BOOL)slg_loadStill:(NSURL *)url error:(NSError **)error {
CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
if (!src) {
if (error) *error = SLGError(@"画像を開けません");
return NO;
}

NSDictionary *opts = @{
(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
(id)kCGImageSourceCreateThumbnailWithTransform: @YES,
(id)kCGImageSourceThumbnailMaxPixelSize: @(SLG_MAX_LONG_SIDE),
};
CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
CFRelease(src);

if (!img) {
if (error) *error = SLGError(@"画像をデコードできません");
return NO;
}

CGSize size = SLGFitSize(CGSizeMake(CGImageGetWidth(img), CGImageGetHeight(img)),
SLG_MAX_LONG_SIDE);

CVPixelBufferRef pb = NULL;
NSDictionary *attrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
CVReturn cv = CVPixelBufferCreate(kCFAllocatorDefault,
(size_t)size.width, (size_t)size.height,
kCVPixelFormatType_32BGRA,
(__bridge CFDictionaryRef)attrs, &pb);
if (cv != kCVReturnSuccess || !pb) {
CGImageRelease(img);
if (error) *error = SLGError(@"ピクセルバッファを作れません");
return NO;
}

CVPixelBufferLockBaseAddress(pb, 0);
CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
CGContextRef ctx = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pb),
(size_t)size.width, (size_t)size.height,
8, CVPixelBufferGetBytesPerRow(pb), cs,
kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
BOOL drew = NO;
if (ctx) {
CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
CGContextDrawImage(ctx, CGRectMake(0, 0, size.width, size.height), img);
CGContextRelease(ctx);
drew = YES;
}
CGColorSpaceRelease(cs);
CVPixelBufferUnlockBaseAddress(pb, 0);
CGImageRelease(img);

if (!drew) {
CVPixelBufferRelease(pb);
if (error) *error = SLGError(@"描画コンテキストを作れません");
return NO;
}

_still = pb;
_kind = SLGSourceKindStill;
_pixelSize = size;
_duration = kCMTimeZero;
_URL = [url copy];
_ready = YES;

SLGLog(@"still loaded %@ %.0fx%.0f", url.lastPathComponent, size.width, size.height);
return YES;
}

- (BOOL)slg_loadMovie:(NSURL *)url error:(NSError **)error {
AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url
options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
AVAssetTrack *track = [[asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
if (!track) {
if (error) *error = SLGError(@"映像トラックがありません");
return NO;
}

CGSize natural = track.naturalSize;
CGAffineTransform tf = track.preferredTransform;
BOOL rotated = (fabs(tf.a) < 0.01 && fabs(tf.b) > 0.99);
CGSize oriented = rotated ? CGSizeMake(natural.height, natural.width) : natural;

if (oriented.width < 2 || oriented.height < 2) {
if (error) *error = SLGError(@"映像サイズが不正です");
return NO;
}

CGSize size = SLGFitSize(oriented, SLG_MAX_LONG_SIDE);
if (size.width < 2 || size.height < 2) {
if (error) *error = SLGError(@"出力サイズを決められません");
return NO;
}

CMTime dur = asset.duration;
if (CMTIME_IS_INVALID(dur) || CMTimeGetSeconds(dur) <= 0.05) {
if (error) *error = SLGError(@"尺が不正です");
return NO;
}
if (CMTimeGetSeconds(dur) > SLG_MAX_SOURCE_SECONDS) {
dur = CMTimeMakeWithSeconds(SLG_MAX_SOURCE_SECONDS, 600);
}

NSDictionary *poolAttrs = @{ (id)kCVPixelBufferPoolMinimumBufferCountKey: @4 };
NSDictionary *pbAttrs = @{
(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
(id)kCVPixelBufferWidthKey: @(size.width),
(id)kCVPixelBufferHeightKey: @(size.height),
(id)kCVPixelBufferIOSurfacePropertiesKey: @{},
};
CVPixelBufferPoolRef pool = NULL;
if (CVPixelBufferPoolCreate(kCFAllocatorDefault,
(__bridge CFDictionaryRef)poolAttrs,
(__bridge CFDictionaryRef)pbAttrs, &pool) != kCVReturnSuccess) {
if (error) *error = SLGError(@"バッファプールを作れません");
return NO;
}

_asset = asset;
_pool = pool;
_kind = SLGSourceKindMovie;
_pixelSize = size;
_duration = dur;
_URL = [url copy];
_hasAudio = ([[asset tracksWithMediaType:AVMediaTypeAudio] count] > 0);
_rotation = rotated ? (tf.b > 0 ? 90 : 270) : 0;

NSError *rerr = nil;
BOOL ok = [self slg_startReader:&rerr];
_ready = ok;

if (!ok) {
if (error) *error = rerr;
return NO;
}

SLGLog(@"movie loaded %@ %.0fx%.0f rot=%u", url.lastPathComponent,
size.width, size.height, _rotation);
return YES;
}

#pragma mark - リーダー

- (BOOL)slg_startReader:(NSError **)error {
[self slg_teardownReader];
if (!_asset) return NO;

AVAssetTrack *track = [[_asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
if (!track) {
if (error) *error = SLGError(@"映像トラックがありません");
return NO;
}

NSError *e = nil;
AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:_asset error:&e];
if (!reader) {
if (error) *error = e ?: SLGError(@"リーダーを作れません");
return NO;
}

NSDictionary *settings = @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA) };
AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track
outputSettings:settings];
out.alwaysCopiesSampleData = NO;

if (![reader canAddOutput:out]) {
if (error) *error = SLGError(@"出力を追加できません");
return NO;
}
[reader addOutput:out];

if (![reader startReading]) {
if (error) *error = reader.error ?: SLGError(@"読み出しを開始できません");
return NO;
}

_reader = reader;
_videoOut = out;
_cursor = kCMTimeZero;
_lastPTS = kCMTimeInvalid;
return YES;
}

- (void)slg_teardownReader {
if (_reader) {
if (_reader.status == AVAssetReaderStatusReading) [_reader cancelReading];
_reader = nil;
}
_videoOut = nil;
if (_current) { CVPixelBufferRelease(_current); _current = NULL; }
_lastPTS = kCMTimeInvalid;
}

- (void)slg_recoverIfNeeded {
if (!_asset) return;
if (_reader && _reader.status != AVAssetReaderStatusFailed) return;

[self slg_startReader:NULL];
_cursor = kCMTimeZero;
SLGLog(@"reader recovered");
}

#pragma mark - フレーム

- (BOOL)slg_blit:(vImage_Buffer *)sb to:(vImage_Buffer *)db {
if (_rotation == 0) {
if (sb->width == db->width && sb->height == db->height) {
return vImageCopyBuffer(sb, db, 4, kvImageNoFlags) == kvImageNoError;
}
return vImageScale_ARGB8888(sb, db, NULL, kvImageHighQualityResampling) == kvImageNoError;
}

size_t tw = sb->height;
size_t th = sb->width;
void *tmp = calloc(tw * th, 4);
if (!tmp) return NO;

vImage_Buffer tb = { tmp, th, tw, tw * 4 };
uint8_t deg = (_rotation == 90) ? kRotate90DegreesClockwise : kRotate270DegreesClockwise;
Pixel_8 backgroundColor[4] = {0, 0, 0, 0};

if (vImageRotate90_ARGB8888(sb, &tb, deg, backgroundColor, kvImageNoFlags) != kvImageNoError) {
free(tmp);
return NO;
}

BOOL ok;
if (tb.width == db->width && tb.height == db->height) {
ok = vImageCopyBuffer(&tb, db, 4, kvImageNoFlags) == kvImageNoError;
} else {
ok = vImageScale_ARGB8888(&tb, db, NULL, kvImageHighQualityResampling) == kvImageNoError;
}
free(tmp);
return ok;
}

- (CVPixelBufferRef)slg_copyOut:(CVPixelBufferRef)src {
if (!src || _pool == NULL) return NULL;

CVPixelBufferRef dst = NULL;
if (CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, _pool, &dst) != kCVReturnSuccess || !dst) {
NSDictionary *attrs = @{ (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
if (CVPixelBufferCreate(kCFAllocatorDefault,
(size_t)_pixelSize.width, (size_t)_pixelSize.height,
kCVPixelFormatType_32BGRA,
(__bridge CFDictionaryRef)attrs, &dst) != kCVReturnSuccess) {
return NULL;
}
}

CVPixelBufferLockBaseAddress(src, kCVPixelBufferLock_ReadOnly);
CVPixelBufferLockBaseAddress(dst, 0);

vImage_Buffer sb = {
CVPixelBufferGetBaseAddress(src),
CVPixelBufferGetHeight(src),
CVPixelBufferGetWidth(src),
CVPixelBufferGetBytesPerRow(src),
};
vImage_Buffer db = {
CVPixelBufferGetBaseAddress(dst),
CVPixelBufferGetHeight(dst),
CVPixelBufferGetWidth(dst),
CVPixelBufferGetBytesPerRow(dst),
};

BOOL ok = [self slg_blit:&sb to:&db];

CVPixelBufferUnlockBaseAddress(dst, 0);
CVPixelBufferUnlockBaseAddress(src, kCVPixelBufferLock_ReadOnly);

if (!ok) {
CVPixelBufferRelease(dst);
return NULL;
}
return dst;
}

- (CVPixelBufferRef)slg_readUpTo:(CMTime)target {
[self slg_recoverIfNeeded];
if (!_reader) return NULL;

if (CMTIME_IS_VALID(_lastPTS) && CMTimeCompare(target, _lastPTS) <= 0) {
return [self slg_copyOut:_current];
}

while (_reader.status == AVAssetReaderStatusReading) {
CMSampleBufferRef sb = [_videoOut copyNextSampleBuffer];
if (!sb) break;

CMTime pts = CMSampleBufferGetPresentationTimeStamp(sb);
CVPixelBufferRef pb = CMSampleBufferGetImageBuffer(sb);
if (pb) CVPixelBufferRetain(pb);

if (_current) CVPixelBufferRelease(_current);
_current = pb;
_lastPTS = pts;

CMSampleBufferInvalidate(sb);
CFRelease(sb);

if (CMTimeCompare(pts, target) >= 0) break;
}

return [self slg_copyOut:_current];
}

- (CVPixelBufferRef)copyFrameAtTime:(CMTime)time {
[_lock lock];
CVPixelBufferRef out = NULL;

if (_kind == SLGSourceKindStill) {
out = [self copyStillFrame];
} else if (_kind == SLGSourceKindMovie && _ready) {
if (CMTIME_IS_VALID(_lastPTS) && CMTimeCompare(time, _lastPTS) < 0) {
[self slg_startReader:NULL];
}
if (CMTimeCompare(time, _duration) >= 0) {
time = CMTimeSubtract(_duration, CMTimeMake(1, 600));
}
_cursor = time;
out = [self slg_readUpTo:time];
}

[_lock unlock];
return out;
}

- (CVPixelBufferRef)copyFrameForAdvance:(CMTime)delta {
[_lock lock];
CVPixelBufferRef out = NULL;

if (_kind == SLGSourceKindStill) {
out = [self copyStillFrame];
} else if (_kind == SLGSourceKindMovie && _ready) {
if (CMTimeCompare(delta, kCMTimeZero) > 0) {
_cursor = CMTimeAdd(_cursor, delta);
}

if (CMTimeCompare(_cursor, _duration) >= 0) {
if (SLG_LOOP_SOURCE) {
[self slg_startReader:NULL];
_cursor = kCMTimeZero;
} else {
_cursor = CMTimeSubtract(_duration, CMTimeMake(1, 600));
}
}

out = [self slg_readUpTo:_cursor];
}

[_lock unlock];
return out;
}

- (CVPixelBufferRef)copyStillFrame {
[_lock lock];
CVPixelBufferRef out = _still;
if (out) CVPixelBufferRetain(out);
[_lock unlock];
return out;
}

- (void)rewind {
[_lock lock];
if (_kind == SLGSourceKindMovie) [self slg_startReader:NULL];
[_lock unlock];
}

@end
