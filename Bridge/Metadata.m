// Adapted from MediaRemoteAdapter, copyright (c) 2025–2026 Jonas van den Berg.
// See LICENSE for the BSD 3-Clause terms.
#import "MediaRemote.h"

static NSNumber *number(id value) {
    return [value isKindOfClass:NSNumber.class] && isfinite([value doubleValue]) ? value : nil;
}

// Both APIs provide full snapshots. Keep times in seconds and artwork binary
// until we know whether the recipient already has the same bytes.
void readMetadata(NSMutableDictionary *item, NSDictionary *info) {
    id title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
    id artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"];
    id artwork = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    id timestamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
    if ([title isKindOfClass:NSString.class]) item[@"title"] = title;
    if ([artist isKindOfClass:NSString.class]) item[@"artist"] = artist;
    if ([artwork isKindOfClass:NSData.class] && [artwork length]) item[@"artwork"] = artwork;
    else if (info[@"kMRMediaRemoteNowPlayingInfoArtworkIdentifier"]) item[@"artworkPending"] = @YES;
    if ([timestamp isKindOfClass:NSDate.class]) item[@"timestamp"] = number(@([timestamp timeIntervalSince1970]));
    item[@"duration"] = number(info[@"kMRMediaRemoteNowPlayingInfoDuration"]);
    item[@"elapsed"] = number(info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"]);
    item[@"rate"] = number(info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"]);
    item[@"prohibitsSkip"] = @([number(info[@"kMRMediaRemoteNowPlayingInfoProhibitsSkip"]) boolValue]);
    item[@"isLoading"] = @([number(info[@"kMRMediaRemoteNowPlayingInfoIsLoading"]) boolValue]);
}

// Missing capabilities are different from a player explicitly disabling all commands.
NSArray *enabledCommands(const MediaRemote *remote, NSArray *commands) {
    NSMutableArray *list = [NSMutableArray array];
    BOOL known = NO;
    for (id command in commands) {
        NSNumber *identifier = [command respondsToSelector:@selector(command)]
            ? number([command valueForKey:@"command"]) : nil;
        if (!identifier && remote->commandInfoGetCommand) identifier = @(remote->commandInfoGetCommand(command));
        if (!identifier) continue;
        known = YES;
        NSNumber *enabled = [command respondsToSelector:@selector(enabled)]
            ? number([command valueForKey:@"enabled"]) : nil;
        if (!enabled && remote->commandInfoGetEnabled) enabled = @(remote->commandInfoGetEnabled(command));
        if (!enabled || enabled.boolValue) [list addObject:identifier];
    }
    return known ? list : nil;
}

// Called only on the serial reader queue. A timed-out read is not an empty list.
void publish(NSArray *items) {
    static NSArray *previous;
    if (!items || [items isEqual:previous]) return;
    NSMutableDictionary *covers = [NSMutableDictionary dictionary];
    for (NSDictionary *old in previous) covers[old[@"target"]] = old[@"artwork"];

    NSMutableArray *updates = [NSMutableArray array];
    for (NSDictionary *item in items) {
        NSMutableDictionary *update = [item mutableCopy];
        NSData *cover = item[@"artwork"];
        if ([cover isEqual:covers[item[@"target"]]]) {
            [update removeObjectForKey:@"artwork"];
            update[@"keepArtwork"] = @YES;
        } else if (cover) {
            update[@"artwork"] = [cover base64EncodedStringWithOptions:0];
        }
        [updates addObject:update];
    }
    NSData *line = [NSJSONSerialization dataWithJSONObject:updates options:NSJSONWritingWithoutEscapingSlashes error:nil];
    if (!line) return;
    fwrite(line.bytes, 1, line.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
    previous = items;
}
