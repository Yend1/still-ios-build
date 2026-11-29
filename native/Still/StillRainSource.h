#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

@interface StillRainSource : NSObject
- (instancetype)initWithSeed:(uint64_t)seed;
@property (nonatomic, readonly) AVAudioSourceNodeRenderBlock renderBlock;
@end

NS_ASSUME_NONNULL_END
