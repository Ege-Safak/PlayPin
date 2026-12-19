// A silent session to verify player-specific transport and seek routing.
#import <MediaPlayer/MediaPlayer.h>
#import <Foundation/Foundation.h>

int main(void) {
    @autoreleasepool {
        MPRemoteCommandCenter *center = MPRemoteCommandCenter.sharedCommandCenter;
        for (MPRemoteCommand *command in @[center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
                                          center.nextTrackCommand, center.previousTrackCommand,
                                          center.changePlaybackPositionCommand]) {
            command.enabled = YES;
            [command addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *event) {
                if ([event isKindOfClass:MPChangePlaybackPositionCommandEvent.class])
                    printf("seek %.2f\n", [(MPChangePlaybackPositionCommandEvent *)event positionTime]);
                else if (command == center.nextTrackCommand) puts("next");
                else if (command == center.previousTrackCommand) puts("previous");
                else puts("play/pause");
                fflush(stdout);
                return MPRemoteCommandHandlerStatusSuccess;
            }];
        }
        MPNowPlayingInfoCenter *info = MPNowPlayingInfoCenter.defaultCenter;
        BOOL first = [NSProcessInfo.processInfo.processName hasSuffix:@"1"];
        info.playbackState = first ? MPNowPlayingPlaybackStatePlaying : MPNowPlayingPlaybackStatePaused;
        NSMutableDictionary *metadata = [@{
            MPMediaItemPropertyTitle: @"PlayPin test",
            MPMediaItemPropertyPlaybackDuration: @100,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: @12,
            MPNowPlayingInfoPropertyPlaybackRate: @(first ? 1 : 0)
        } mutableCopy];
        if (@available(macOS 15.0, *)) metadata[MPNowPlayingInfoPropertyExcludeFromSuggestions] = @YES;
        info.nowPlayingInfo = metadata;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:12]];
        info.nowPlayingInfo = nil;
    }
}
