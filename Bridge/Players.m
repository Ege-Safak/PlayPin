// The adapter runs for one open menu or one command. MediaRemote callbacks
// share a serial queue, separate from the reader that waits for them.
#import <AppKit/AppKit.h>
#import <signal.h>
#import <unistd.h>
#import "MediaRemote.h"

@protocol PlayerClient
- (NSString *)parentApplicationBundleIdentifier;
@end

static MediaRemote mr;
static dispatch_queue_t callbacks;

static void fail(const char *reason) {
    fprintf(stderr, "%s\n", reason);
    exit(1);
}

__attribute__((constructor)) static void initializeAdapter(void) {
    if (!loadMediaRemote(&mr)) fail("MediaRemote unavailable");
    callbacks = dispatch_queue_create("PlayPin.callbacks", DISPATCH_QUEUE_SERIAL);
}

static dispatch_time_t deadline(void) {
    return dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC);
}

static NSString *bundleID(id client) {
    return (__bridge NSString *)mr.nowPlayingClientGetBundleIdentifier(client);
}

static NSString *parentID(id client) {
    if (![client respondsToSelector:@selector(parentApplicationBundleIdentifier)]) return nil;
    id parent = [(id<PlayerClient>)client parentApplicationBundleIdentifier];
    return [parent isKindOfClass:NSString.class] ? parent : nil;
}

static NSString *targetID(id client) {
    if (!client) return nil;
    int pid = mr.nowPlayingClientGetProcessIdentifier(client);
    if (pid <= 0) return nil;
    return [NSString stringWithFormat:@"%d:%@:%@", pid, bundleID(client) ?: @"", parentID(client) ?: @""];
}

static BOOL selectable(id client) {
    return mr.setOverrideEnabled && mr.setOverriddenApplication && bundleID(client).length > 0;
}

static BOOL hasMedia(NSDictionary *item) {
    return [item[@"playing"] boolValue] || [item[@"title"] length] || [item[@"duration"] doubleValue] > 0;
}

// An empty target identifies the legacy system player.
static NSArray *singleSnapshot(void) {
    dispatch_group_t pending = dispatch_group_create();
    NSMutableDictionary *item = [@{@"target": @"", @"primary": @YES} mutableCopy];
    __block NSString *parent;
    dispatch_group_enter(pending);
    mr.getNowPlayingApplicationPID(callbacks, ^(int pid) {
        if (pid > 0) {
            item[@"pid"] = @(pid);
            item[@"appID"] = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleIdentifier;
        }
        dispatch_group_leave(pending);
    });
    if (mr.getNowPlayingClient) {
        dispatch_group_enter(pending);
        mr.getNowPlayingClient(callbacks, ^(id client) {
            parent = parentID(client);
            dispatch_group_leave(pending);
        });
    }
    dispatch_group_enter(pending);
    mr.getNowPlayingInfo(callbacks, ^(NSDictionary *info) {
        readMetadata(item, info);
        dispatch_group_leave(pending);
    });
    dispatch_group_enter(pending);
    mr.getNowPlayingApplicationIsPlaying(callbacks, ^(bool playing) {
        item[@"playing"] = playing ? @YES : @NO;
        dispatch_group_leave(pending);
    });
    if (mr.copySupportedCommands) {
        dispatch_group_enter(pending);
        mr.copySupportedCommands(callbacks, ^(NSArray *commands) {
            item[@"commands"] = enabledCommands(&mr, commands);
            dispatch_group_leave(pending);
        });
    }
    if (dispatch_group_wait(pending, deadline())) return nil;
    if (parent) item[@"appID"] = parent;
    return item[@"pid"] && hasMedia(item) ? @[item] : @[];
}

static NSArray *snapshot(BOOL opening) {
    dispatch_group_t pending = dispatch_group_create();
    __block NSArray *clients;
    __block NSString *primary;
    dispatch_group_enter(pending);
    mr.getNowPlayingClients(callbacks, ^(NSArray *list) {
        clients = [list copy];
        dispatch_group_leave(pending);
    });
    dispatch_group_enter(pending);
    mr.getNowPlayingClient(callbacks, ^(id active) {
        primary = targetID(active);
        dispatch_group_leave(pending);
    });
    if (dispatch_group_wait(pending, deadline())) return nil;

    NSMutableArray *items = [NSMutableArray array];
    NSMutableIndexSet *ready = [NSMutableIndexSet indexSet];
    dispatch_semaphore_t first = opening && clients.count > 1 ? dispatch_semaphore_create(0) : nil;
    NSMutableSet *seen = [NSMutableSet set];
    for (id client in clients) {
        NSString *key = targetID(client);
        if (!key || [seen containsObject:key]) continue;
        id path = CFBridgingRelease(mr.nowPlayingPlayerPathCreate(mr.getLocalOrigin(), client, nil));
        if (!path) continue;
        [seen addObject:key];
        NSMutableDictionary *item = [@{@"target": key, @"primary": @([key isEqual:primary]),
            @"selectable": @(selectable(client)),
            @"pid": @(mr.nowPlayingClientGetProcessIdentifier(client))} mutableCopy];
        item[@"appID"] = parentID(client) ?: bundleID(client);
        NSUInteger index = items.count;
        [items addObject:item];

        // Callbacks are serial. Mark complete slots in client order, even
        // when the three replies for each player arrive out of order.
        __block int remaining = 3;
        dispatch_group_enter(pending);
        void (^received)(void) = ^{
            if (--remaining) return;
            if (hasMedia(item)) {
                [ready addIndex:index];
                if (first && ready.count == 1) dispatch_semaphore_signal(first);
            }
            dispatch_group_leave(pending);
        };
        mr.getNowPlayingInfoForPlayer(path, true, callbacks, ^(NSDictionary *info, __unused id artwork) {
            readMetadata(item, info);
            received();
        });
        mr.getPlaybackStateForPlayer(path, callbacks, ^(unsigned int state) {
            item[@"playing"] = state == 1 ? @YES : @NO;
            received();
        });
        mr.getSupportedCommandsForPlayer(path, callbacks, ^(NSArray *commands) {
            item[@"commands"] = enabledCommands(&mr, commands);
            received();
        });
    }
    // On open, give simultaneous replies one frame to arrive together.
    // A slow player can join later, without a second request for any player.
    dispatch_time_t limit = deadline();
    if (first) {
        // The last callback also wakes a reader with no playable sources.
        dispatch_group_notify(pending, callbacks, ^{ dispatch_semaphore_signal(first); });
        if (dispatch_semaphore_wait(first, limit)) return nil;
        if (dispatch_group_wait(pending, dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_MSEC))) {
            __block NSArray *early;
            dispatch_sync(callbacks, ^{ early = [items objectsAtIndexes:ready]; });
            publish(early);
            if (dispatch_group_wait(pending, limit)) return early;
        }
    } else if (dispatch_group_wait(pending, limit)) {
        return nil;
    }
    return [items objectsAtIndexes:ready];
}

void adapter_players(void) {
    signal(SIGTERM, SIG_DFL);
    BOOL multiple = mr.getNowPlayingClients && mr.getNowPlayingClient && mr.nowPlayingClientGetProcessIdentifier &&
        mr.nowPlayingClientGetBundleIdentifier && mr.getLocalOrigin && mr.nowPlayingPlayerPathCreate &&
        mr.getNowPlayingInfoForPlayer && mr.getSupportedCommandsForPlayer && mr.getPlaybackStateForPlayer;
    if (!multiple && !(mr.getNowPlayingApplicationPID && mr.getNowPlayingApplicationIsPlaying && mr.getNowPlayingInfo))
        fail("No supported player API");

    // The helper must also exit if PlayPin dies without closing the stream.
    pid_t owner = getppid();
    if (owner <= 1) return;
    static dispatch_source_t ownerExit;
    ownerExit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, owner, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(ownerExit, ^{ exit(0); });
    dispatch_resume(ownerExit);

    // One initial read. Changes arriving during a read coalesce into one more.
    dispatch_queue_t reader = dispatch_queue_create("PlayPin.sources", DISPATCH_QUEUE_SERIAL);
    dispatch_source_t changes = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_ADD, 0, 0, reader);
    __block BOOL received = NO;
    dispatch_source_set_event_handler(changes, ^{
        @autoreleasepool {
            NSArray *items = multiple ? snapshot(!received) : singleSnapshot();
            // Only the first timeout is fatal. publish(nil) keeps the last snapshot.
            if (!items && !received) fail("MediaRemote timed out");
            received = YES;
            publish(items);
        }
    });
    dispatch_resume(changes);
    // System notifications alone miss changes to a background player's queue.
    NSArray *names = @[@"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                       @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                       @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                       @"kMRMediaRemoteSupportedCommandsDidChangeNotification"];
    if (multiple) {
        names = [names arrayByAddingObjectsFromArray:@[
            @"kMRMediaRemoteNowPlayingPlayerDidRegister",
            @"kMRMediaRemoteNowPlayingPlayerDidUnregister",
            @"kMRMediaRemoteActivePlayerPathsDidChange",
            @"_kMRMediaRemotePlayerPlaybackStateDidChangeNotification",
            @"kMRMediaRemotePlayerIsPlayingDidChangeNotification",
            @"kMRMediaRemotePlayerNowPlayingInfoDidChangeNotification",
            @"kMRMediaRemotePlayerSupportedCommandsDidChangeNotification",
            @"kMRPlayerPlaybackQueueChangedNotification",
            @"kMRPlayerPlaybackQueueContentItemArtworkChangedNotification"
        ]];
    }
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSString *name in names) {
        [center addObserverForName:name object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            dispatch_source_merge_data(changes, 1);
        }];
    }
    if (mr.registerForNowPlayingNotifications) mr.registerForNowPlayingNotifications(callbacks);
    if (mr.setWantsSupportedCommandsChangedNotifications) mr.setWantsSupportedCommandsChangedNotifications(true);
    dispatch_source_merge_data(changes, 1);
    dispatch_main();
}

// macOS can redirect a player-path command to the active app. Only use the
// system route if the requested card is still active at dispatch time.
static BOOL activeTarget(NSString *key) {
    if (!mr.getNowPlayingClient || !mr.nowPlayingClientGetProcessIdentifier ||
        !mr.nowPlayingClientGetBundleIdentifier) return NO;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL matches = NO;
    mr.getNowPlayingClient(callbacks, ^(id active) {
        matches = [targetID(active) isEqual:key];
        dispatch_semaphore_signal(done);
    });
    return !dispatch_semaphore_wait(done, deadline()) && matches;
}

// Resolve the full live target again. A bundle ID alone can match another
// process after a restart, or several browser helpers at the same time.
static NSString *applicationForTarget(NSString *key) {
    if (!mr.getNowPlayingClients || !mr.nowPlayingClientGetProcessIdentifier ||
        !mr.nowPlayingClientGetBundleIdentifier) return nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *app;
    mr.getNowPlayingClients(callbacks, ^(NSArray *clients) {
        for (id client in clients) {
            if ([targetID(client) isEqual:key] && selectable(client)) {
                app = bundleID(client);
                break;
            }
        }
        dispatch_semaphore_signal(done);
    });
    return dispatch_semaphore_wait(done, deadline()) ? nil : app;
}

static BOOL sendCommand(NSDictionary *args) {
    int command = [args[@"PLAYPIN_COMMAND"] intValue];
    if (command == 24) {
        if (!mr.setElapsedTime || ![args[@"PLAYPIN_POSITION"] length]) return NO;
        mr.setElapsedTime([args[@"PLAYPIN_POSITION"] longLongValue] / 1000000.0);
    } else if (!mr.sendCommand || !mr.sendCommand(command, nil)) {
        return NO;
    }

    // Wait for a round trip so the process doesn't exit with a queued command.
    if (mr.getNowPlayingApplicationPID) {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        mr.getNowPlayingApplicationPID(callbacks, ^(__unused int pid) { dispatch_semaphore_signal(done); });
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    }
    return YES;
}

void adapter_command(void) {
    NSDictionary *args = NSProcessInfo.processInfo.environment;
    NSString *key = args[@"PLAYPIN_TARGET"];
    if (!key || !args[@"PLAYPIN_COMMAND"]) fail("Missing command arguments");
    if (!key.length || activeTarget(key)) {
        if (!sendCommand(args)) fail("Playback command failed");
        return;
    }

    NSString *app = applicationForTarget(key);
    if (!app) fail("The requested player is no longer available");
    // Selection is system-wide. Hold it only for this command and its
    // round trip, and never dispatch unless the exact client is selected.
    BOOL sent = NO;
    @try {
        mr.setOverrideEnabled(true);
        mr.setOverriddenApplication(app);
        sent = activeTarget(key) && sendCommand(args);
    } @finally {
        mr.setOverriddenApplication(nil);
        mr.setOverrideEnabled(false);
        activeTarget(key); // Flush the reset before the helper exits.
    }
    if (!sent) fail("Could not control the requested player");
}
