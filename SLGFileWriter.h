objc
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import "SLGMediaSource.h"

NS_ASSUME_NONNULL_BEGIN

@interface SLGFileWriter : NSObject

+ (BOOL)writeMovieAtURL:(NSURL *)dstURL
videoFrom:(SLGMediaSource *)video
duration:(CMTime)duration
size:(CGSize)size
fps:(int)fps
fileType:(AVFileType)fileType
videoCodec:(AVVideoCodecType)codec
audioAsset:(nullable AVAsset *)audioAsset
error:(NSError **)error;

+ (BOOL)writeMovieAtURL:(NSURL *)dstURL
fromSource:(SLGMediaSource *)source
duration:(CMTime)duration
size:(CGSize)size
fps:(int)fps
audioURL:(nullable NSURL *)audioURL
error:(NSError **)error;

+ (BOOL)replaceVideoTrackInFileAtURL:(NSURL *)url
withSource:(SLGMediaSource *)source
error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
