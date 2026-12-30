// A silent session to verify player-specific transport and seek routing.
#import <MediaPlayer/MediaPlayer.h>
#import <Foundation/Foundation.h>
#import <signal.h>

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
        // A test can change this player's queue without making it the system player.
        signal(SIGUSR1, SIG_IGN);
        dispatch_source_t change = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGUSR1, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(change, ^{
            metadata[MPMediaItemPropertyTitle] = @"PlayPin next";
            info.nowPlayingInfo = metadata;
        });
        dispatch_resume(change);
        info.nowPlayingInfo = metadata;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:12]];
        dispatch_source_cancel(change);
        info.nowPlayingInfo = nil;
    }
}
