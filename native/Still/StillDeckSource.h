#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, StillDeckSound) {
    StillDeckSoundRecord, StillDeckSoundPlay, StillDeckSoundPause, StillDeckSoundStop,
    StillDeckSoundDetent, StillDeckSoundRocker, StillDeckSoundRelease,
    StillDeckSoundBrake, StillDeckSoundRestart
};

@interface StillDeckSource : NSObject
@property (nonatomic) float gain;
@property (nonatomic) float speed;
- (void)strike:(StillDeckSound)sound;
- (void)reset;
@property (nonatomic, readonly) AVAudioSourceNodeRenderBlock renderBlock;
@end
NS_ASSUME_NONNULL_END
