#import <AVFAudio/AVFAudio.h>
NS_ASSUME_NONNULL_BEGIN
@interface StillNibSource : NSObject
- (void)updateLevel:(float)level brightness:(float)brightness;
@property (nonatomic, readonly) AVAudioSourceNodeRenderBlock renderBlock;
@end
NS_ASSUME_NONNULL_END
