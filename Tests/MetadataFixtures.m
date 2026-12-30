// Feed the real bridge's wire format to PlaybackTests without reading user media.
#import "MediaRemote.h"

int main(void) {
    @autoreleasepool {
        NSMutableDictionary *item = [@{@"target": @"", @"primary": @YES, @"pid": @101, @"playing": @YES} mutableCopy];
        NSMutableDictionary *info = [@{
            @"kMRMediaRemoteNowPlayingInfoTitle": @"  Episode 🎵  ",
            @"kMRMediaRemoteNowPlayingInfoArtworkIdentifier": @"cover-id",
            @"kMRMediaRemoteNowPlayingInfoArtworkData": [@"cover" dataUsingEncoding:NSUTF8StringEncoding],
            @"kMRMediaRemoteNowPlayingInfoDuration": @90.5,
            @"kMRMediaRemoteNowPlayingInfoElapsedTime": @12.25,
            @"kMRMediaRemoteNowPlayingInfoTimestamp": [NSDate dateWithTimeIntervalSince1970:100],
            @"kMRMediaRemoteNowPlayingInfoPlaybackRate": @1.5,
            @"kMRMediaRemoteNowPlayingInfoIsLoading": @0,
            @"kMRMediaRemoteNowPlayingInfoArtist": NSNull.null
        } mutableCopy];
        readMetadata(item, info);
        publish(@[[item copy]]);
        item[@"playing"] = @NO;
        [item removeObjectForKey:@"artwork"];
        [info removeObjectForKey:@"kMRMediaRemoteNowPlayingInfoArtworkData"];
        readMetadata(item, info);
        publish(@[[item copy]]);
        publish(@[]);

        item[@"target"] = @"101:test:";
        [item removeObjectForKey:@"artworkPending"];
        item[@"artwork"] = [@"new" dataUsingEncoding:NSUTF8StringEncoding];
        publish(@[[item copy]]);
        publish(@[[item copy]]);
        publish(nil);
        item[@"playing"] = @YES;
        publish(@[[item copy]]);
        publish(@[]);
    }
}
