// Cove's Now Playing reader.
//
// Since macOS 15.4 only Apple-signed processes may read MediaRemote, the
// private framework behind Control Center's Now Playing, so Cove can no
// longer ask it what's playing. This library runs inside /usr/bin/perl
// (Apple-signed; see cove-now-playing.pl), reads Now Playing there and hands
// it to Cove. Same idea as ungive/mediaremote-adapter, written for what Cove
// needs. Without it Cove guesses from AppleScript, which can list a
// browser's media tabs but not tell which one is playing.
//
// Output, on stdout: frames of a 4-byte big-endian length followed by a
// binary property list (a dictionary). Its "type" is
//   "ready"  the reader started;
//   "info"   something is playing or paused: title, artist, album, duration,
//            elapsed (as of timestamp, CFAbsoluteTime), rate, playing, pid,
//            bundle / parentBundle (the Now Playing client and the app it
//            belongs to), artwork + artworkMIME, or artworkUnchanged when
//            the artwork is the one sent last;
//   "none"   nothing is.
// A frame is sent only when something changed.
//
// Input, on stdin, one command per line:
//   send N     MRMediaRemoteSendCommand(N): 0 play, 1 pause, 2 toggle,
//              4 next, 5 previous
//   seek S     MRMediaRemoteSetElapsedTime(S seconds)
//   refresh    send the current state again
// End of input (Cove quit, or stopped the reader) ends the process.

#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <objc/message.h>
#include <objc/runtime.h>
#endif

typedef void (^InfoCompletion)(CFDictionaryRef info);
typedef void (^PlayingCompletion)(bool playing);
typedef void (^PIDCompletion)(int pid);
typedef void (^ClientCompletion)(void *client);

static void (*GetNowPlayingInfo)(dispatch_queue_t, InfoCompletion);
static void (*GetIsPlaying)(dispatch_queue_t, PlayingCompletion);
static void (*GetPID)(dispatch_queue_t, PIDCompletion);
static void (*GetClient)(dispatch_queue_t, ClientCompletion);
static CFStringRef (*ClientBundleIdentifier)(void *client);
static void (*RegisterForNotifications)(dispatch_queue_t);
static bool (*SendCommand)(int command, CFDictionaryRef options);
static void (*SetElapsedTime)(double seconds);

// Everything below is touched only on `queue`.
static dispatch_queue_t queue;
static CFDictionaryRef lastState;     // last state sent, artwork included
static CFDataRef lastArtwork;
static uint64_t generation;          // current refresh; stale answers are dropped
static bool refreshing;
static bool refreshAgain;
static dispatch_time_t refreshStarted;
static char line[256];
static size_t lineLength;

static void refresh(void);

// MARK: Output

static void writeAll(const uint8_t *bytes, size_t count) {
    while (count > 0) {
        ssize_t written = write(STDOUT_FILENO, bytes, count);
        if (written < 0) {
            if (errno == EINTR) continue;
            exit(0);   // Cove is gone
        }
        bytes += written;
        count -= (size_t)written;
    }
}

static void sendFrame(CFDictionaryRef dictionary) {
    CFDataRef data = CFPropertyListCreateData(kCFAllocatorDefault, dictionary, kCFPropertyListBinaryFormat_v1_0, 0, NULL);
    if (data == NULL) return;
    CFIndex length = CFDataGetLength(data);
    if (length > 0 && length < 16 * 1024 * 1024) {
        uint32_t size = (uint32_t)length;
        uint8_t header[4] = { (uint8_t)(size >> 24), (uint8_t)(size >> 16), (uint8_t)(size >> 8), (uint8_t)size };
        writeAll(header, 4);
        writeAll(CFDataGetBytePtr(data), (size_t)length);
    }
    CFRelease(data);
}

static CFMutableDictionaryRef newDictionary(CFStringRef type) {
    CFMutableDictionaryRef dictionary = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks,
                                                                  &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(dictionary, CFSTR("type"), type);
    return dictionary;
}

static void sendSimple(CFStringRef type) {
    CFMutableDictionaryRef dictionary = newDictionary(type);
    sendFrame(dictionary);
    CFRelease(dictionary);
}

// MARK: Reading Now Playing

static void copyString(CFMutableDictionaryRef to, CFStringRef key, CFDictionaryRef from, CFStringRef sourceKey) {
    CFTypeRef value = from ? CFDictionaryGetValue(from, sourceKey) : NULL;
    if (value != NULL && CFGetTypeID(value) == CFStringGetTypeID()) CFDictionarySetValue(to, key, value);
}

static void copyNumber(CFMutableDictionaryRef to, CFStringRef key, CFDictionaryRef from, CFStringRef sourceKey) {
    CFTypeRef value = from ? CFDictionaryGetValue(from, sourceKey) : NULL;
    if (value != NULL && CFGetTypeID(value) == CFNumberGetTypeID()) CFDictionarySetValue(to, key, value);
}

static void setDouble(CFMutableDictionaryRef to, CFStringRef key, double value) {
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberDoubleType, &value);
    CFDictionarySetValue(to, key, number);
    CFRelease(number);
}

static void setInt(CFMutableDictionaryRef to, CFStringRef key, int value) {
    CFNumberRef number = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &value);
    CFDictionarySetValue(to, key, number);
    CFRelease(number);
}

/// The app a Now Playing client belongs to: a browser for its helper or
/// WebKit process. Asked through the client object's method, when it has it.
static CFStringRef parentBundleIdentifier(void *client) {
#if defined(__APPLE__)
    if (client == NULL) return NULL;
    SEL selector = sel_registerName("parentApplicationBundleIdentifier");
    if (!class_respondsToSelector(object_getClass((id)client), selector)) return NULL;
    CFTypeRef value = ((CFTypeRef (*)(void *, SEL))objc_msgSend)(client, selector);
    return (value != NULL && CFGetTypeID(value) == CFStringGetTypeID()) ? (CFStringRef)value : NULL;
#else
    (void)client;
    return NULL;
#endif
}

/// Builds the state from MediaRemote's answers and sends it if it changed.
static void finish(uint64_t token, CFDictionaryRef info, bool playing, int pid, CFStringRef bundle, CFStringRef parent) {
    if (token != generation) {          // a newer refresh replaced this one
        if (info != NULL) CFRelease(info);
        return;
    }
    refreshing = false;

    CFTypeRef title = info ? CFDictionaryGetValue(info, CFSTR("kMRMediaRemoteNowPlayingInfoTitle")) : NULL;
    bool hasTitle = title != NULL && CFGetTypeID(title) == CFStringGetTypeID() && CFStringGetLength((CFStringRef)title) > 0;
    CFMutableDictionaryRef state = newDictionary(hasTitle ? CFSTR("info") : CFSTR("none"));
    if (hasTitle) {
        copyString(state, CFSTR("title"), info, CFSTR("kMRMediaRemoteNowPlayingInfoTitle"));
        copyString(state, CFSTR("artist"), info, CFSTR("kMRMediaRemoteNowPlayingInfoArtist"));
        copyString(state, CFSTR("album"), info, CFSTR("kMRMediaRemoteNowPlayingInfoAlbum"));
        copyNumber(state, CFSTR("duration"), info, CFSTR("kMRMediaRemoteNowPlayingInfoDuration"));
        copyNumber(state, CFSTR("elapsed"), info, CFSTR("kMRMediaRemoteNowPlayingInfoElapsedTime"));
        copyNumber(state, CFSTR("rate"), info, CFSTR("kMRMediaRemoteNowPlayingInfoPlaybackRate"));
        CFTypeRef stamp = CFDictionaryGetValue(info, CFSTR("kMRMediaRemoteNowPlayingInfoTimestamp"));
        if (stamp != NULL && CFGetTypeID(stamp) == CFDateGetTypeID()) {
            setDouble(state, CFSTR("timestamp"), CFDateGetAbsoluteTime((CFDateRef)stamp));
        }
        CFDictionarySetValue(state, CFSTR("playing"), playing ? kCFBooleanTrue : kCFBooleanFalse);
        if (pid > 0) setInt(state, CFSTR("pid"), pid);
        if (bundle != NULL && CFGetTypeID(bundle) == CFStringGetTypeID()) CFDictionarySetValue(state, CFSTR("bundle"), bundle);
        if (parent != NULL) CFDictionarySetValue(state, CFSTR("parentBundle"), parent);
        CFTypeRef artwork = CFDictionaryGetValue(info, CFSTR("kMRMediaRemoteNowPlayingInfoArtworkData"));
        if (artwork != NULL && CFGetTypeID(artwork) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)artwork) > 0) {
            CFDictionarySetValue(state, CFSTR("artwork"), artwork);
            copyString(state, CFSTR("artworkMIME"), info, CFSTR("kMRMediaRemoteNowPlayingInfoArtworkMIMEType"));
        }
    }

    if (lastState == NULL || !CFEqual(state, lastState)) {
        // The artwork goes over the pipe only when it's new.
        CFDataRef artwork = (CFDataRef)CFDictionaryGetValue(state, CFSTR("artwork"));
        if (artwork != NULL && lastArtwork != NULL && CFEqual(artwork, lastArtwork)) {
            CFMutableDictionaryRef light = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, state);
            CFDictionaryRemoveValue(light, CFSTR("artwork"));
            CFDictionarySetValue(light, CFSTR("artworkUnchanged"), kCFBooleanTrue);
            sendFrame(light);
            CFRelease(light);
        } else {
            sendFrame(state);
        }
        if (lastArtwork != NULL) CFRelease(lastArtwork);
        lastArtwork = artwork != NULL ? (CFDataRef)CFRetain(artwork) : NULL;
        if (lastState != NULL) CFRelease(lastState);
        lastState = (CFDictionaryRef)CFRetain(state);
    }
    CFRelease(state);
    if (info != NULL) CFRelease(info);

    if (refreshAgain) {
        refreshAgain = false;
        refresh();
    }
}

/// Asks MediaRemote for the track, the play state, the app's PID and its
/// client, one after the other on `queue`.
static void refresh(void) {
    if (refreshing) {
        // An answer that never comes (MediaRemote refusing) mustn't block
        // every later refresh.
        if (dispatch_time(refreshStarted, 3 * NSEC_PER_SEC) > dispatch_time(DISPATCH_TIME_NOW, 0)) {
            refreshAgain = true;
            return;
        }
    }
    refreshing = true;
    refreshAgain = false;
    refreshStarted = dispatch_time(DISPATCH_TIME_NOW, 0);
    uint64_t token = ++generation;
    GetNowPlayingInfo(queue, ^(CFDictionaryRef info) {
        CFDictionaryRef kept = info != NULL ? CFDictionaryCreateCopy(kCFAllocatorDefault, info) : NULL;
        GetIsPlaying(queue, ^(bool playing) {
            GetPID(queue, ^(int pid) {
                if (GetClient != NULL && ClientBundleIdentifier != NULL) {
                    GetClient(queue, ^(void *client) {
                        CFStringRef bundle = client != NULL ? ClientBundleIdentifier(client) : NULL;
                        finish(token, kept, playing, pid, bundle, parentBundleIdentifier(client));
                    });
                } else {
                    finish(token, kept, playing, pid, NULL, NULL);
                }
            });
        });
    });
}

static void refreshSoon(double seconds) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), queue, ^{ refresh(); });
}

static void changed(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object,
                    CFDictionaryRef userInfo) {
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    dispatch_async(queue, ^{ refresh(); });
}

// MARK: Commands

static void handleCommand(const char *command) {
    if (strncmp(command, "send ", 5) == 0) {
        char *end = NULL;
        long value = strtol(command + 5, &end, 10);
        if (end != command + 5 && value >= 0 && value <= 200 && SendCommand != NULL) {
            SendCommand((int)value, NULL);
            refreshSoon(0.25);
        }
    } else if (strncmp(command, "seek ", 5) == 0) {
        char *end = NULL;
        double seconds = strtod(command + 5, &end);
        if (end != command + 5 && seconds >= 0 && seconds < 1e7 && SetElapsedTime != NULL) {
            SetElapsedTime(seconds);
            refreshSoon(0.25);
        }
    } else if (strcmp(command, "refresh") == 0) {
        if (lastState != NULL) {
            CFRelease(lastState);
            lastState = NULL;
        }
        if (lastArtwork != NULL) {
            CFRelease(lastArtwork);
            lastArtwork = NULL;
        }
        refresh();
    }
}

static void readInput(void) {
    char buffer[512];
    ssize_t count = read(STDIN_FILENO, buffer, sizeof buffer);
    if (count == 0) exit(0);                       // Cove closed our input
    if (count < 0) {
        if (errno == EINTR || errno == EAGAIN) return;
        exit(0);
    }
    for (ssize_t i = 0; i < count; i++) {
        char c = buffer[i];
        if (c == '\n') {
            line[lineLength] = '\0';
            handleCommand(line);
            lineLength = 0;
        } else if (lineLength < sizeof line - 1) {
            line[lineLength++] = c;
        }
    }
}

// MARK: Entry point

static void *symbol(void *library, const char *name) {
    return dlsym(library, name);
}

static void observe(void *library, const char *name) {
    CFStringRef *pointer = (CFStringRef *)symbol(library, name);
    if (pointer == NULL || *pointer == NULL) return;
    CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), NULL, changed, *pointer, NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
}

/// Called by perl as an XSUB (interpreter and CV pointers, unused). Never
/// returns: runs until stdin closes.
__attribute__((visibility("default")))
void cove_now_playing_run(void *interpreter, void *cv) {
    (void)interpreter;
    (void)cv;
    void *library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
    if (library == NULL) {
        fprintf(stderr, "cove-now-playing: MediaRemote not found\n");
        exit(2);
    }
    GetNowPlayingInfo = (void (*)(dispatch_queue_t, InfoCompletion))symbol(library, "MRMediaRemoteGetNowPlayingInfo");
    GetIsPlaying = (void (*)(dispatch_queue_t, PlayingCompletion))symbol(library, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    GetPID = (void (*)(dispatch_queue_t, PIDCompletion))symbol(library, "MRMediaRemoteGetNowPlayingApplicationPID");
    GetClient = (void (*)(dispatch_queue_t, ClientCompletion))symbol(library, "MRMediaRemoteGetNowPlayingClient");
    ClientBundleIdentifier = (CFStringRef (*)(void *))symbol(library, "MRNowPlayingClientGetBundleIdentifier");
    RegisterForNotifications = (void (*)(dispatch_queue_t))symbol(library, "MRMediaRemoteRegisterForNowPlayingNotifications");
    SendCommand = (bool (*)(int, CFDictionaryRef))symbol(library, "MRMediaRemoteSendCommand");
    SetElapsedTime = (void (*)(double))symbol(library, "MRMediaRemoteSetElapsedTime");
    if (GetNowPlayingInfo == NULL || GetIsPlaying == NULL || GetPID == NULL) {
        fprintf(stderr, "cove-now-playing: MediaRemote functions missing\n");
        exit(3);
    }

    queue = dispatch_queue_create("com.cove.now-playing", DISPATCH_QUEUE_SERIAL);
    sendSimple(CFSTR("ready"));

    if (RegisterForNotifications != NULL) RegisterForNotifications(queue);
    observe(library, "kMRMediaRemoteNowPlayingInfoDidChangeNotification");
    observe(library, "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification");
    observe(library, "kMRMediaRemoteNowPlayingApplicationDidChangeNotification");

    dispatch_source_t input = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, STDIN_FILENO, 0, queue);
    dispatch_source_set_event_handler(input, ^{ readInput(); });
    dispatch_resume(input);

    // Notifications may not reach a process like this one; a light poll
    // catches whatever they miss (a frame goes out only on a change).
    dispatch_source_t poll = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(poll, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), NSEC_PER_SEC, NSEC_PER_SEC / 4);
    dispatch_source_set_event_handler(poll, ^{ refresh(); });
    dispatch_resume(poll);

    dispatch_async(queue, ^{ refresh(); });
    CFRunLoopRun();
    exit(0);
}
