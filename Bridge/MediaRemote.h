// Adapted from MediaRemoteAdapter. See LICENSE for the BSD 3-Clause terms.
#import <Foundation/Foundation.h>

// Only bind functions used by PlayPin. Individual symbols can be absent.
typedef struct {
    bool (*sendCommand)(int command, id options);
    void (*setElapsedTime)(double seconds);
    void (*setOverrideEnabled)(Boolean);
    void (*setOverriddenApplication)(NSString *);
    void (*registerForNowPlayingNotifications)(dispatch_queue_t);
    void (*setWantsSupportedCommandsChangedNotifications)(Boolean);

    void (*getNowPlayingApplicationPID)(dispatch_queue_t, void (^)(int));
    void (*getNowPlayingClient)(dispatch_queue_t, void (^)(id));
    void (*getNowPlayingInfo)(dispatch_queue_t, void (^)(NSDictionary *));
    void (*getNowPlayingApplicationIsPlaying)(dispatch_queue_t, void (^)(bool));
    void (*copySupportedCommands)(dispatch_queue_t, void (^)(NSArray *));
    int (*commandInfoGetCommand)(id);
    Boolean (*commandInfoGetEnabled)(id);

    void (*getNowPlayingClients)(dispatch_queue_t, void (^)(NSArray *));
    CFStringRef (*nowPlayingClientGetBundleIdentifier)(id);
    int (*nowPlayingClientGetProcessIdentifier)(id);
    id (*getLocalOrigin)(void);
    CFTypeRef (*nowPlayingPlayerPathCreate)(id origin, id client, id player);
    void (*getNowPlayingInfoForPlayer)(id path, bool includeArtwork, dispatch_queue_t, void (^)(NSDictionary *, id));
    void (*getSupportedCommandsForPlayer)(id path, dispatch_queue_t, void (^)(NSArray *));
    void (*getPlaybackStateForPlayer)(id path, dispatch_queue_t, void (^)(unsigned int));
} MediaRemote;

BOOL loadMediaRemote(MediaRemote *remote);

void readMetadata(NSMutableDictionary *item, NSDictionary *info);
NSArray *enabledCommands(const MediaRemote *remote, NSArray *commands);
void publish(NSArray *items);
