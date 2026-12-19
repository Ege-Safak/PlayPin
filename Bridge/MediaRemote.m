// Adapted from MediaRemoteAdapter. See LICENSE for the BSD 3-Clause terms.
#import "MediaRemote.h"
#import <dlfcn.h>

BOOL loadMediaRemote(MediaRemote *remote) {
    // Keep the library loaded for the lifetime of this adapter process.
    void *library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY | RTLD_LOCAL);
    if (!library) return NO;
    *remote = (MediaRemote){
        .sendCommand = dlsym(library, "MRMediaRemoteSendCommand"),
        .setElapsedTime = dlsym(library, "MRMediaRemoteSetElapsedTime"),
        .setOverrideEnabled = dlsym(library, "MRMediaRemoteSetNowPlayingApplicationOverrideEnabled"),
        .setOverriddenApplication = dlsym(library, "MRMediaRemoteSetOverriddenNowPlayingApplication"),
        .registerForNowPlayingNotifications = dlsym(library, "MRMediaRemoteRegisterForNowPlayingNotifications"),
        .setWantsSupportedCommandsChangedNotifications = dlsym(library, "MRMediaRemoteSetWantsSupportedCommandsChangedNotifications"),
        .getNowPlayingApplicationPID = dlsym(library, "MRMediaRemoteGetNowPlayingApplicationPID"),
        .getNowPlayingClient = dlsym(library, "MRMediaRemoteGetNowPlayingClient"),
        .getNowPlayingInfo = dlsym(library, "MRMediaRemoteGetNowPlayingInfo"),
        .getNowPlayingApplicationIsPlaying = dlsym(library, "MRMediaRemoteGetNowPlayingApplicationIsPlaying"),
        .copySupportedCommands = dlsym(library, "MRMediaRemoteCopySupportedCommands"),
        .commandInfoGetCommand = dlsym(library, "MRMediaRemoteCommandInfoGetCommand"),
        .commandInfoGetEnabled = dlsym(library, "MRMediaRemoteCommandInfoGetEnabled"),
        .getNowPlayingClients = dlsym(library, "MRMediaRemoteGetNowPlayingClients"),
        .nowPlayingClientGetBundleIdentifier = dlsym(library, "MRNowPlayingClientGetBundleIdentifier"),
        .nowPlayingClientGetProcessIdentifier = dlsym(library, "MRNowPlayingClientGetProcessIdentifier"),
        .getLocalOrigin = dlsym(library, "MRMediaRemoteGetLocalOrigin"),
        .nowPlayingPlayerPathCreate = dlsym(library, "MRNowPlayingPlayerPathCreate"),
        .getNowPlayingInfoForPlayer = dlsym(library, "MRMediaRemoteGetNowPlayingInfoForPlayer"),
        .getSupportedCommandsForPlayer = dlsym(library, "MRMediaRemoteGetSupportedCommandsForPlayer"),
        .getPlaybackStateForPlayer = dlsym(library, "MRMediaRemoteGetPlaybackStateForPlayer"),
    };
    return YES;
}
