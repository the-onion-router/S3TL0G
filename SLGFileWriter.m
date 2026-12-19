objc
#import "SLGFileWriter.h"

#ifndef SLG_DEBUG
#define SLG_DEBUG 0
#endif
#define SLGLog(fmt, ...) do { if (SLG_DEBUG) NSLog(@"[SetlogMedia] " fmt, ##__VA_ARGS__); } while (0)

#ifndef SLG_KEEP_SOURCE_AUDIO
#define SLG_KEEP_SOURCE_AUDIO 1
#endif
#ifndef SLG_WRITE_TIMEOUT
#define SLG_WRITE_TIMEOUT 30.0
#endif

static NSString *const SLGErrorDomain = @"gg.superbot.setlogmedia";

static NSError *SLGWErr(NSString *msg) {
return [NSError errorWithDomain:SLGErrorDomain
code:2
userInfo:@{NSLocalizedDescriptionKey: msg}];
}

@implementation SLGFileWriter

+ (NSInteger)slg_bitrateForSize:(CGSize)size fps:(int)fps {
double px = MAX(size.width * size.height, 1.0);
double bitrate = px * (double)fps * 0.12;
return (NSInteger)MAX(2.0e6, MIN(bitrate, 24.0e6));
}

+ (AVFileType)slg_fileTypeForURL:(NSURL *)url {
NSString *ext = url.pathExtension.lowercaseString;
if ([ext isEqualToString:@"mp4"] || [ext isEqualToString:@"m4v"]) {
return AVFileTypeMPEG4;
}
return AVFileTypeQuickTimeMovie;
}

+ (AVVideoCodecType)slg_codecForAsset:(AVAsset *)asset fallback:(AVVideoCodecType)fallback {
AVAssetTrack *track = [[asset tracksWithMediaType:AVMediaTypeVideo] firstObject];
CMFormatDescriptionRef fmt = (__bridge CMFormatDescriptionRef)[track.formatDescriptions firstObject];
if (!fmt) return fallback;

FourCharCode code = CMFormatDescriptionGetMediaSubType(fmt);
if (code == kCMVideoCodecType_HEVC) return AVVideoCodecTypeHEVC;
if (code == kCMVideoCodecType_H264) return AVVideoCodecTypeH264;
return fallback;
}

+ (NSDictionary *)slg_videoSettingsForSize:(CGSize)size fps:(int)fps codec:(AVVideoCodecType)codec {
NSMutableDictionary *compression = [@{
AVVideoAverageBitRateKey: @([self slg_bitrateForSize:size fps:fps]),
AVVideoMaxKeyFrameIntervalKey: @(MAX(fps, 1) * 2),
AVVideoExpectedSourceFrameRateKey: @(fps),
} mutableCopy];

if ([codec isEqualToString:AVVideoCodecTypeH264]) {
compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel;
}

return @{
AVVideoCodecKey: codec,
AVVideoWidthKey: @(size.width),
AVVideoHeightKey: @(size.height),
AVVideoCompressionPropertiesKey: compression,
};
}

+ (BOOL)slg_waitReady:(AVAssetWriterInput *)input writer:(AVAssetWriter *)writer {
NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:SLG_WRITE_TIMEOUT];
while (!input.isReadyForMoreMediaData) {
if (writer.status == AVAssetWriterStatusFailed) return NO;
if ([deadline timeIntervalSinceNow] <= 0) return NO;
[NSThread sleepForTimeInterval:0.002];
}
return YES;
}

+ (BOOL)writeMovieAtURL:(NSURL *)dstURL
fromSource:(SLGMediaSource *)source
duration:(CMTime)duration
size:(CGSize)size
fps:(int)fps
audioURL:(NSURL *)audioURL
error:(NSError **)error {
AVAsset *audio = audioURL ? [AVURLAsset URLAssetWithURL:audioURL options:nil] : nil;
return [self writeMovieAtURL:dstURL
videoFrom:source
duration:duration
size:size
fps:fps
fileType:[self slg_fileTypeForURL:dstURL]
videoCodec:AVVideoCodecTypeH264
audioAsset:audio
error:error];
}

+ (BOOL)writeMovieAtURL:(NSURL *)dstURL
videoFrom:(SLGMediaSource *)video
duration:(CMTime)duration
size:(CGSize)size
fps:(int)fps
fileType:(AVFileType)fileType
videoCodec:(AVVideoCodecType)codec
audioAsset:(AVAsset *)audioAsset
error:(NSError **)error {
NSFileManager *fm = [NSFileManager defaultManager];
[fm removeItemAtURL:dstURL error:NULL];

if (!video || !video.isReady) {
if (error) *error = SLGWErr(@"素材が準備できていません");
return NO;
}
if (size.width < 2 || size.height < 2) {
if (error) *error = SLGWErr(@"出力サイズが不正です");
return NO;
}
if (fps <= 0) fps = 30;

double seconds = CMTimeGetSeconds(duration);
if (seconds <= 0) {
if (error) *error = SLGWErr(@"尺が不正です");
return NO;
}

NSError *e = nil;
AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:dstURL
fileType:fileType
error:&e];
if (!writer) {
if (error) *error = e ?: SLGWErr(@"ライターを作れません");
return NO;
}
writer.shouldOptimizeForNetworkUse = YES;

NSDictionary *pattrs = @{
(id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
(id)kCVPixelBufferWidthKey: @(size.width),
(id)kCVPixelBufferHeightKey: @(size.height),
};

AVAssetWriterInput *vinput = nil;
AVAssetWriterInputPixelBufferAdaptor *adaptor = nil;

NSArray<AVVideoCodecType> *candidates = @[codec ?: AVVideoCodecTypeH264, AVVideoCodecTypeH264];
for (AVVideoCodecType candidate in candidates) {
NSDictionary *settings = [self slg_videoSettingsForSize:size fps:fps codec:candidate];
AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
outputSettings:settings];
input.expectsMediaDataInRealTime = NO;

if (![writer canAddInput:input]) {
SLGLog(@"codec %@ rejected", candidate);
continue;
}

[writer addInput:input];
vinput = input;
adaptor = [AVAssetWriterInputPixelBufferAdaptor
assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input
sourcePixelBufferAttributes:pattrs];
break;
}

if (!vinput || !adaptor) {
if (error) *error = SLGWErr(@"映像入力を追加できません");
return NO;
}

AVAssetReader *areader = nil;
AVAssetReaderTrackOutput *aout = nil;
AVAssetWriterInput *ainput = nil;

#if SLG_KEEP_SOURCE_AUDIO
if (audioAsset) {
AVAssetTrack *atrack = [[audioAsset tracksWithMediaType:AVMediaTypeAudio] firstObject];
if (atrack) {
AVAssetReader *r = [AVAssetReader assetReaderWithAsset:audioAsset error:NULL];
AVAssetReaderTrackOutput *o = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:atrack
outputSettings:nil];
if (r && [r canAddOutput:o]) {
[r addOutput:o];
CMFormatDescriptionRef fmt =
(__bridge CMFormatDescriptionRef)[atrack.formatDescriptions firstObject];
AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio
outputSettings:nil
sourceFormatHint:fmt];
in.expectsMediaDataInRealTime = NO;
if ([writer canAddInput:in]) {
[writer addInput:in];
areader = r;
aout = o;
ainput = in;
}
}
}
}
#endif

if (![writer startWriting]) {
if (error) *error = writer.error ?: SLGWErr(@"書き込みを開始できません");
return NO;
}
[writer startSessionAtSourceTime:kCMTimeZero];
if (areader) [areader startReading];

int64_t total = (int64_t)llround(seconds * (double)fps);
if (total <= 0) total = 1;

[video rewind];
BOOL ok = YES;
NSError *appendError = nil;

for (int64_t i = 0; i < total; i++) {
if (![self slg_waitReady:vinput writer:writer]) {
appendError = SLGWErr(@"映像入力が応答しません");
ok = NO;
break;
}

CMTime pts = CMTimeMake(i, fps);
CVPixelBufferRef pb = [video copyFrameAtTime:pts];
if (!pb) continue;

BOOL appended = [adaptor appendPixelBuffer:pb withPresentationTime:pts];
CVPixelBufferRelease(pb);

if (!appended) {
appendError = writer.error ?: SLGWErr(@"映像フレームを書き込めません");
ok = NO;
break;
}
}

[vinput markAsFinished];

if (areader && ainput) {
while (aout.status == AVAssetReaderStatusReading) {
CMSampleBufferRef sb = [aout copyNextSampleBuffer];
if (!sb) break;

if (![self slg_waitReady:ainput writer:writer]) break;

BOOL appended = [ainput appendSampleBuffer:sb];
CFRelease(sb);
if (!appended) break;
}
[areader cancelReading];
[ainput markAsFinished];
}

__block BOOL finished = NO;
[writer finishWritingWithCompletionHandler:^{ finished = YES; }];

NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:SLG_WRITE_TIMEOUT * 4.0];
while (!finished && [deadline timeIntervalSinceNow] > 0) {
[NSThread sleepForTimeInterval:0.005];
}

if (writer.status != AVAssetWriterStatusCompleted) {
if (error) *error = writer.error ?: appendError ?: SLGWErr(@"書き出しに失敗しました");
[fm removeItemAtURL:dstURL error:NULL];
return NO;
}

if (!ok) {
[fm removeItemAtURL:dstURL error:NULL];
if (error) *error = appendError ?: SLGWErr(@"書き出しが不完全です");
return NO;
}

SLGLog(@"wrote %@ (%.1fs, %lld frames, audio=%d)",
dstURL.lastPathComponent, seconds, (long long)total, ainput != nil);
return YES;
}

+ (BOOL)replaceVideoTrackInFileAtURL:(NSURL *)url
withSource:(SLGMediaSource *)source
error:(NSError **)error {
if (!url.isFileURL) {
if (error) *error = SLGWErr(@"ファイルURLではありません");
return NO;
}

AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url
options:@{AVURLAssetPreferPreciseDurationAndTimingKey: @YES}];
CMTime duration = asset.duration;
double seconds = CMTimeGetSeconds(duration);

if (CMTIME_IS_INVALID(duration) || seconds <= 0.05) {
if (error) *error = SLGWErr(@"録画ファイルの尺が不正です");
return NO;
}
if (seconds > 900.0) duration = CMTimeMakeWithSeconds(900.0, 600);

NSFileManager *fm = [NSFileManager defaultManager];
NSURL *dir = url.URLByDeletingLastPathComponent;
NSString *stem = url.URLByDeletingPathExtension.lastPathComponent;
NSString *ext = url.pathExtension.length ? url.pathExtension : @"mov";

NSURL *tmp = [dir URLByAppendingPathComponent:
[NSString stringWithFormat:@".slg-tmp-%@.%@", stem, ext]];
[fm removeItemAtURL:tmp error:NULL];

AVVideoCodecType codec = [self slg_codecForAsset:asset fallback:AVVideoCodecTypeH264];

if (![self writeMovieAtURL:tmp
videoFrom:source
duration:duration
size:source.pixelSize
fps:30
fileType:[self slg_fileTypeForURL:url]
videoCodec:codec
audioAsset:asset
error:error]) {
return NO;
}

NSURL *bak = [dir URLByAppendingPathComponent:
[NSString stringWithFormat:@".slg-bak-%@.%@", stem, ext]];
[fm removeItemAtURL:bak error:NULL];

if (![fm moveItemAtURL:url toURL:bak error:error]) {
[fm removeItemAtURL:tmp error:NULL];
return NO;
}

if (![fm moveItemAtURL:tmp toURL:url error:error]) {
[fm moveItemAtURL:bak toURL:url error:NULL];
[fm removeItemAtURL:tmp error:NULL];
return NO;
}

[fm removeItemAtURL:bak error:NULL];
SLGLog(@"replaced video track %@", url.lastPathComponent);
return YES;
}

@end
