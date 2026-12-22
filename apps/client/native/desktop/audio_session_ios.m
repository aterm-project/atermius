// The iOS audio session while remote desktop sound plays. "Playback" is heard
// with the silent switch on, as in other remote desktop apps; "mix with others"
// leaves the music or call already playing alone. The session is released when
// the last desktop that played sound is closed.
#import <AVFoundation/AVFoundation.h>

void aterm_ios_audio_begin(void);
void aterm_ios_audio_end(void);

static int users;
static id interruption;

static void activate(void) {
  AVAudioSession* session = [AVAudioSession sharedInstance];
  NSError* error = nil;
  if (![session setCategory:AVAudioSessionCategoryPlayback
                withOptions:AVAudioSessionCategoryOptionMixWithOthers
                      error:&error] ||
      ![session setActive:YES error:&error])
    NSLog(@"atermius: audio session not activated: %@", error);
}

void aterm_ios_audio_begin(void) {
  @synchronized([AVAudioSession class]) {
    if (users++ > 0) return;
    activate();
    interruption = [[[NSNotificationCenter defaultCenter]
        addObserverForName:AVAudioSessionInterruptionNotification
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification* note) {
                  NSNumber* type = note.userInfo[AVAudioSessionInterruptionTypeKey];
                  if (type.unsignedIntegerValue == AVAudioSessionInterruptionTypeEnded) activate();
                }] retain];
  }
}

void aterm_ios_audio_end(void) {
  @synchronized([AVAudioSession class]) {
    if (users == 0 || --users > 0) return;
    [[NSNotificationCenter defaultCenter] removeObserver:interruption];
    [interruption release];
    interruption = nil;
    [[AVAudioSession sharedInstance]
          setActive:NO
        withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
              error:nil];
  }
}
