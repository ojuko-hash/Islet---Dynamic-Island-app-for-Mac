// IsletMediaHelper — streams system "Now Playing" info, including cover art, as JSON lines.
//
// Since macOS 15.4 MediaRemote only answers Apple-signed processes, so Islet loads this
// library into /usr/bin/perl (Apple-signed, allows loading libraries):
//
//   /usr/bin/perl -e 'use DynaLoader; DynaLoader::dl_load_file($ARGV[0], 0) or exit 3; sleep;' IsletMediaHelper.dylib
//
// Unlike the lighter MRNowPlayingRequest API, MRMediaRemoteGetNowPlayingInfo includes the
// artwork bytes the player supplied — e.g. the cover art YouTube Music hands to Brave/Chrome
// through the Media Session API. Output goes to stdout; when Islet quits the pipe closes and
// the helper exits.

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <signal.h>
#import <unistd.h>

typedef void (*MRGetInfoFn)(dispatch_queue_t, void (^)(NSDictionary *));
typedef Boolean (*MRSendCommandFn)(int, NSDictionary *);
typedef void (*MRSetElapsedFn)(double);
typedef void (*MRRegisterFn)(dispatch_queue_t);
static MRGetInfoFn MRGetInfo;
static MRSendCommandFn MRSendCommand;
static MRSetElapsedFn MRSetElapsed;
static Class Request;
static dispatch_semaphore_t Wake;
/// MediaRemote tells us when something changes, so there is no need to keep asking.
static BOOL HasEvents;

#define KEY(k) @"kMRMediaRemoteNowPlayingInfo" k

static NSDictionary *FetchInfo(void) {
    __block NSDictionary *result = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    MRGetInfo(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(NSDictionary *info) {
        result = info;
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)));
    return result;
}

static id Send(id target, NSString *selector) {
    SEL s = NSSelectorFromString(selector);
    if (!target || ![target respondsToSelector:s]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(target, s);
}

static NSString *PlayerBundleID(void) {
    id client = Send(Send(Request, @"localNowPlayingPlayerPath"), @"client");
    NSString *parent = Send(client, @"parentApplicationBundleIdentifier");
    if ([parent isKindOfClass:NSString.class] && parent.length) return parent;
    NSString *bundle = Send(client, @"bundleIdentifier");
    return [bundle isKindOfClass:NSString.class] ? bundle : @"";
}

static BOOL IsPlaying(NSDictionary *info) {
    SEL s = NSSelectorFromString(@"localIsPlaying");
    if (Request && [Request respondsToSelector:s]) return ((BOOL (*)(id, SEL))objc_msgSend)(Request, s);
    return [info[KEY("PlaybackRate")] doubleValue] > 0;
}

static NSString *String(id value) { return [value isKindOfClass:NSString.class] ? value : @""; }
static NSNumber *Number(id value) { return [value isKindOfClass:NSNumber.class] ? value : @0; }

static void Emit(NSDictionary *object) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingSortedKeys error:nil];
    if (!json) return;
    NSMutableData *line = [json mutableCopy];
    [line appendBytes:"\n" length:1];
    const char *bytes = line.bytes;
    size_t left = line.length;
    while (left > 0) {
        ssize_t n = write(STDOUT_FILENO, bytes, left);
        if (n <= 0) _exit(0);   // Islet went away.
        bytes += n;
        left -= (size_t)n;
    }
}

static void Loop(void) {
    NSString *lastKey = nil, *lastArtKey = nil, *lastSong = nil;
    for (;;) {
        @autoreleasepool {
            NSDictionary *info = FetchInfo();
            NSString *title = String(info[KEY("Title")]);
            NSMutableDictionary *o = [NSMutableDictionary dictionary];
            NSData *art = nil;
            NSString *artKey = nil;

            if (title.length == 0) {
                o[@"none"] = @YES;
            } else {
                NSDate *ts = info[KEY("Timestamp")];
                o[@"title"] = title;
                o[@"artist"] = String(info[KEY("Artist")]);
                o[@"album"] = String(info[KEY("Album")]);
                o[@"duration"] = Number(info[KEY("Duration")]);
                o[@"elapsed"] = Number(info[KEY("ElapsedTime")]);
                o[@"rate"] = Number(info[KEY("PlaybackRate")]);
                o[@"ts"] = @([ts isKindOfClass:NSDate.class] ? ts.timeIntervalSince1970 : 0);
                o[@"playing"] = @(IsPlaying(info));
                o[@"bundle"] = PlayerBundleID();

                id data = info[KEY("ArtworkData")];
                if ([data isKindOfClass:NSData.class] && [data length] > 0) {
                    art = data;
                    NSString *identifier = String(info[KEY("ArtworkIdentifier")]);
                    artKey = identifier.length ? identifier
                        : [NSString stringWithFormat:@"%@|%@|%lu", title, o[@"album"], (unsigned long)art.length];
                }
            }

            // Songs from one album share a cover (and its identifier), so a new song always gets its
            // cover sent again; otherwise Islet would think it has none.
            NSString *song = title.length ? [NSString stringWithFormat:@"%@|%@|%@", o[@"bundle"], title, o[@"album"]] : @"";
            if (![song isEqualToString:lastSong]) {
                lastSong = song;
                lastArtKey = nil;
            }

            NSData *keyData = [NSJSONSerialization dataWithJSONObject:o options:NSJSONWritingSortedKeys error:nil];
            NSString *key = [[NSString alloc] initWithData:keyData encoding:NSUTF8StringEncoding];

            if (art && ![artKey isEqualToString:lastArtKey]) {
                lastArtKey = artKey;
                o[@"art"] = [art base64EncodedStringWithOptions:0];
                Emit(o);
                lastKey = key;
            } else if (![key isEqualToString:lastKey]) {
                Emit(o);
                lastKey = key;
            }
        }
        // Sleep until MediaRemote reports a change. The long timeout is only a safety net.
        dispatch_semaphore_wait(Wake, dispatch_time(DISPATCH_TIME_NOW, (HasEvents ? 120 : 1) * (int64_t)NSEC_PER_SEC));
        // One track change sends a burst of events: let it finish, then read once.
        usleep(120 * 1000);
        while (dispatch_semaphore_wait(Wake, DISPATCH_TIME_NOW) == 0) {}
    }
}

// Transport commands arrive on stdin, one per line:  "cmd <MRCommand>"  or  "seek <seconds>".
// MediaRemote ignores commands from processes that a third-party app is responsible for,
// unless they come from inside an Apple-signed binary — which this helper runs in.
// stdin closing means Islet quit, so the helper exits too.
static void ReadCommands(void) {
    char line[256];
    while (fgets(line, sizeof line, stdin)) {
        int command;
        double seconds;
        if (sscanf(line, "cmd %d", &command) == 1 && MRSendCommand) {
            MRSendCommand(command, nil);
        } else if (sscanf(line, "seek %lf", &seconds) == 1 && MRSetElapsed) {
            MRSetElapsed(seconds);
        } else if (strncmp(line, "refresh", 7) == 0) {
            // Falls through to the wake-up below.
        } else {
            continue;
        }
        // Report the new state soon instead of waiting for the next poll.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC),
                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ dispatch_semaphore_signal(Wake); });
    }
    _exit(0);
}

__attribute__((constructor)) static void IsletMediaHelperStart(void) {
    signal(SIGPIPE, SIG_DFL);
    // Work must not run inside the constructor: dyld's loader lock would block MediaRemote.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        MRGetInfo = mr ? (MRGetInfoFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo") : NULL;
        MRSendCommand = mr ? (MRSendCommandFn)dlsym(mr, "MRMediaRemoteSendCommand") : NULL;
        MRSetElapsed = mr ? (MRSetElapsedFn)dlsym(mr, "MRMediaRemoteSetElapsedTime") : NULL;
        Request = NSClassFromString(@"MRNowPlayingRequest");
        Wake = dispatch_semaphore_create(0);
        if (!MRGetInfo) {
            Emit(@{@"unsupported": @YES});
            _exit(3);
        }
        MRRegisterFn Register = (MRRegisterFn)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
        if (Register) {
            for (NSString *name in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                                     @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                                     @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                                     @"kMRNowPlayingPlaybackQueueChangedNotification"]) {
                [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                                                            usingBlock:^(NSNotification *n) { dispatch_semaphore_signal(Wake); }];
            }
            Register(dispatch_queue_create("islet.mediaremote", DISPATCH_QUEUE_SERIAL));
            HasEvents = YES;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ ReadCommands(); });
        Loop();
    });
}
