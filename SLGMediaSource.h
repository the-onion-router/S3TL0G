objc
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SLGSourceKind) {
SLGSourceKindNone = 0,
SLGSourceKindMovie,
SLGSourceKindStill,
};

@interface SLGMediaSource : NSObject

@property (class, nonatomic, readonly) SLGMediaSource *shared;

@property (nonatomic, readonly) SLGSourceKind kind;
@property (nonatomic, readonly, getter=isReady) BOOL ready;
@property (nonatomic, readonly) CGSize pixelSize;
@property (nonatomic, readonly) CMTime duration;
@property (nonatomic, readonly, copy, nullable) NSURL *URL;
@property (nonatomic, readonly) BOOL hasAudio;

- (BOOL)loadItemAtURL:(NSURL *)url error:(NSError **)error;
- (void)unload;
- (void)rewind;

- (nullable CVPixelBufferRef)copyFrameForAdvance:(CMTime)delta CF_RETURNS_RETAINED;
- (nullable CVPixelBufferRef)copyFrameAtTime:(CMTime)time CF_RETURNS_RETAINED;
- (nullable CVPixelBufferRef)copyStillFrame CF_RETURNS_RETAINED;

@end

NS_ASSUME_NONNULL_END
