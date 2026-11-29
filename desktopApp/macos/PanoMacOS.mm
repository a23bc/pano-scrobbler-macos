// macOS implementation of the existing desktop JNI contract. No private APIs.
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <UserNotifications/UserNotifications.h>
#import <IOKit/IOKitLib.h>
#import <Network/Network.h>
#include <jni.h>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <vector>
#include <dlfcn.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

#define PANO(name) Java_com_arn_scrobble_PanoNativeComponents_##name
#define WEB(name) Java_com_arn_scrobble_DesktopWebView_##name

static JavaVM *vm;
static jclass coreClass, webClass;
static NSString *nativeDir, *logPath;
static std::atomic<bool> stopping{false}, refresh{true};
static std::mutex logMutex, ipcMutex, webMutex;
static std::condition_variable webCondition;
static bool webQuit = false;
static int serverFd = -1, lockFd = -1;
static NSString *socketPath;

static NSString *str(JNIEnv *env, jstring value) {
    if (!value) return @"";
    const jchar *chars = env->GetStringChars(value, nullptr);
    NSString *result = [[NSString alloc] initWithCharacters:chars length:env->GetStringLength(value)];
    env->ReleaseStringChars(value, chars);
    return result;
}

static jstring jstr(JNIEnv *env, NSString *value) {
    value = value ?: @"";
    std::vector<unichar> chars(value.length);
    [value getCharacters:chars.data() range:NSMakeRange(0, value.length)];
    return env->NewString(reinterpret_cast<const jchar *>(chars.data()), (jsize)chars.size());
}

static NSArray<NSString *> *strings(JNIEnv *env, jobjectArray values) {
    NSMutableArray *result = [NSMutableArray array];
    for (jsize i = 0; i < env->GetArrayLength(values); ++i) {
        jstring item = (jstring)env->GetObjectArrayElement(values, i);
        [result addObject:str(env, item)];
        env->DeleteLocalRef(item);
    }
    return result;
}

static jobjectArray jstrings(JNIEnv *env, NSArray<NSString *> *values) {
    jobjectArray result = env->NewObjectArray((jsize)values.count, env->FindClass("java/lang/String"), nullptr);
    for (NSUInteger i = 0; i < values.count; ++i) {
        jstring item = jstr(env, values[i]);
        env->SetObjectArrayElement(result, (jsize)i, item);
        env->DeleteLocalRef(item);
    }
    return result;
}

static void logMessage(NSString *message) {
    std::lock_guard<std::mutex> guard(logMutex);
    if (!logPath) { NSLog(@"Pano: %@", message); return; }
    FILE *file = fopen(logPath.fileSystemRepresentation, "a");
    if (file) {
        fprintf(file, "%s %s\n", NSDate.date.description.UTF8String, message.UTF8String);
        fclose(file);
    }
}

static void withJava(const std::function<void(JNIEnv *)> &fn) {
    JNIEnv *env = nullptr;
    bool attached = vm->GetEnv((void **)&env, JNI_VERSION_1_8) == JNI_EDETACHED;
    if (attached && vm->AttachCurrentThreadAsDaemon((void **)&env, nullptr) != JNI_OK) return;
    if (!env) return;
    if (env->PushLocalFrame(64) == JNI_OK) {
        fn(env);
        if (env->ExceptionCheck()) {
            env->ExceptionDescribe();
            env->ExceptionClear();
        }
        env->PopLocalFrame(nullptr);
    }
    if (attached) vm->DetachCurrentThread();
}

static void trayAction(NSString *item) {
    withJava([&](JNIEnv *env) {
        env->CallStaticVoidMethod(coreClass, env->GetStaticMethodID(coreClass,
            "onTrayMenuItemClicked", "(Ljava/lang/String;)V"), jstr(env, item));
    });
}

static void themeChanged() {
    bool dark = [[[NSUserDefaults standardUserDefaults] stringForKey:@"AppleInterfaceStyle"] isEqualToString:@"Dark"];
    withJava([&](JNIEnv *env) {
        env->CallStaticVoidMethod(coreClass, env->GetStaticMethodID(coreClass,
            "onDarkModeChange", "(Z)V"), (jboolean)dark);
    });
}

@interface PanoMacUI : NSObject <WKNavigationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate>
- (void)menuClicked:(NSMenuItem *)sender;
- (void)appearanceChanged:(NSNotification *)notification;
@end

static PanoMacUI *ui;
static NSStatusItem *statusItem;
static NSWindow *loginWindow;
static WKWebView *loginWebView;
static NSString *callbackScheme, *cookieHost;

@implementation PanoMacUI
- (void)menuClicked:(NSMenuItem *)sender { trayAction(sender.representedObject); }
- (void)appearanceChanged:(NSNotification *)notification { themeChanged(); }
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completion {
    completion(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound);
}
- (void)webView:(WKWebView *)view decidePolicyForNavigationAction:(WKNavigationAction *)action
    decisionHandler:(void (^)(WKNavigationActionPolicy))decision {
    NSURL *url = action.request.URL;
    if (![url.scheme.lowercaseString isEqualToString:callbackScheme.lowercaseString]) {
        decision(WKNavigationActionPolicyAllow);
        return;
    }
    decision(WKNavigationActionPolicyCancel);
    NSString *callback = url.absoluteString;
    NSString *host = cookieHost;
    [view.configuration.websiteDataStore.httpCookieStore getAllCookies:^(NSArray<NSHTTPCookie *> *cookies) {
        NSMutableArray *values = [NSMutableArray array];
        for (NSHTTPCookie *cookie in cookies) {
            NSString *domain = [cookie.domain hasPrefix:@"."] ? [cookie.domain substringFromIndex:1] : cookie.domain;
            if ([host isEqualToString:domain] || [host hasSuffix:[@"." stringByAppendingString:domain]])
                [values addObject:[NSString stringWithFormat:@"%@=%@", cookie.name, cookie.value]];
        }
        withJava([&](JNIEnv *env) {
            if (webClass) env->CallStaticVoidMethod(webClass, env->GetStaticMethodID(webClass,
                "onCallback", "(Ljava/lang/String;[Ljava/lang/String;)V"), jstr(env, callback), jstrings(env, values));
        });
        [loginWindow orderOut:nil];
    }];
}
@end

static PanoMacUI *getUI() {
    if (!ui) ui = [PanoMacUI new];
    return ui;
}

// Use a subprocess for Apple Events: a stalled player must not block Cocoa's UI thread.
static NSDictionary *playerCommand(NSString *action, NSString *appId, NSString *value = nil) {
    if (![appId isEqualToString:@"com.apple.Music"] && ![appId isEqualToString:@"com.spotify.client"]) return nil;
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
    NSMutableArray *args = [@[@"-l", @"JavaScript", [nativeDir stringByAppendingPathComponent:@"player.js"], action, appId] mutableCopy];
    if (value) [args addObject:value];
    task.arguments = args;
    NSPipe *output = [NSPipe pipe];
    task.standardOutput = output;
    // JXA errors contain no credentials, but can be noisy when Automation permission is denied.
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    task.terminationHandler = ^(NSTask *finished) { dispatch_semaphore_signal(done); };
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) { logMessage(error.localizedDescription); return nil; }
    bool finished = false;
    for (int wait = 0; wait < 150 && !stopping; ++wait) {
        if (!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10))) {
            finished = true;
            break;
        }
    }
    if (!finished) {
        [task terminate];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC))) kill(task.processIdentifier, SIGKILL);
        return nil;
    }
    if (task.terminationStatus != 0) return nil;
    NSData *data = [output.fileHandleForReading readDataToEndOfFile];
    id result = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [result isKindOfClass:NSDictionary.class] ? result : nil;
}

static void playback(NSString *appId, NSString *state, jlong position) {
    withJava([&](JNIEnv *env) {
        env->CallStaticVoidMethod(coreClass, env->GetStaticMethodID(coreClass,
            "onPlaybackStateChanged", "(Ljava/lang/String;Ljava/lang/String;JZZ)V"),
            jstr(env, appId), jstr(env, state), position, (jboolean)true, (jboolean)false);
    });
}

static void pollPlayers() {
    static NSArray *lastIds;
    static NSMutableDictionary *lastMetadata = [NSMutableDictionary dictionary];
    static NSMutableDictionary *retryAfter = [NSMutableDictionary dictionary];
    NSMutableArray *ids = [NSMutableArray array], *names = [NSMutableArray array];
    for (NSString *appId in @[@"com.apple.Music", @"com.spotify.client"]) {
        NSArray<NSRunningApplication *> *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:appId];
        if (apps.count) {
            [ids addObject:appId];
            [names addObject:apps.firstObject.localizedName ?: appId];
        } else {
            [lastMetadata removeObjectForKey:appId];
            [retryAfter removeObjectForKey:appId];
        }
    }
    if (refresh.exchange(false) || ![lastIds isEqualToArray:ids]) {
        lastIds = [ids copy];
        [lastMetadata removeAllObjects];
        [retryAfter removeAllObjects];
        withJava([&](JNIEnv *env) {
            env->CallStaticVoidMethod(coreClass, env->GetStaticMethodID(coreClass,
                "onActiveSessionsChanged", "([Ljava/lang/String;[Ljava/lang/String;)V"), jstrings(env, ids), jstrings(env, names));
        });
    }
    for (NSString *appId in ids) {
        if (stopping) return;
        bool allowed = false;
        withJava([&](JNIEnv *env) {
            allowed = env->CallStaticBooleanMethod(coreClass, env->GetStaticMethodID(coreClass,
                "isAppIdAllowed", "(Ljava/lang/String;)Z"), jstr(env, appId));
        });
        if (!allowed) { [lastMetadata removeObjectForKey:appId]; continue; }
        if ([retryAfter[appId] timeIntervalSinceNow] > 0) continue;
        NSDictionary *snapshot = playerCommand(@"snapshot", appId);
        if (stopping) return;
        if (!snapshot) {
            playback(appId, @"Paused", -1);
            [lastMetadata removeObjectForKey:appId];
            retryAfter[appId] = [NSDate dateWithTimeIntervalSinceNow:30];
            logMessage([NSString stringWithFormat:@"Could not read %@. Check System Settings > Privacy & Security > Automation. Retrying in 30 seconds.", appId]);
            continue;
        }
        [retryAfter removeObjectForKey:appId];
        if (!snapshot[@"title"]) {
            playback(appId, @"Stopped", 0);
            [lastMetadata removeObjectForKey:appId];
            continue;
        }
        NSMutableDictionary *metadata = [snapshot mutableCopy];
        [metadata removeObjectsForKeys:@[@"position", @"state"]];
        if (![lastMetadata[appId] isEqual:metadata]) {
            lastMetadata[appId] = metadata;
            withJava([&](JNIEnv *env) {
                env->CallStaticVoidMethod(coreClass, env->GetStaticMethodID(coreClass, "onMetadataChanged",
                    "(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;IJFLjava/lang/String;Ljava/lang/String;)V"),
                    jstr(env, appId), jstr(env, snapshot[@"title"]), jstr(env, snapshot[@"artist"]),
                    jstr(env, snapshot[@"album"]), jstr(env, snapshot[@"albumArtist"]),
                    [snapshot[@"trackNumber"] intValue], [snapshot[@"duration"] longLongValue], (jfloat)-1,
                    jstr(env, snapshot[@"artUrl"]), jstr(env, snapshot[@"trackUrl"]));
            });
        }
        playback(appId, snapshot[@"state"], [snapshot[@"position"] longLongValue]);
    }
}

static bool unixAddress(NSString *name, sockaddr_un &address) {
    memset(&address, 0, sizeof(address));
    address.sun_family = AF_UNIX;
    return strlcpy(address.sun_path, name.fileSystemRepresentation, sizeof(address.sun_path)) < sizeof(address.sun_path);
}

static int connectSocket(NSString *name) {
    sockaddr_un address;
    if (!unixAddress(name, address)) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int noSigpipe = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, sizeof(noSigpipe));
    struct timeval timeout = {1, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    if (connect(fd, (sockaddr *)&address, sizeof(address)) != 0) { close(fd); return -1; }
    return fd;
}

static NSString *dataDir() {
    const char *configured = getenv("PANO_DATA_DIR");
    return configured ? @(configured) : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/pano-scrobbler"];
}

// The lock protects stale-socket cleanup and startup races. Socket names are scoped by data directory.
static void configureSocketPath() {
    if (socketPath) return;
    NSData *dir = [[dataDir() stringByStandardizingPath] dataUsingEncoding:NSUTF8StringEncoding];
    uint64_t hash = 14695981039346656037ULL;
    for (NSUInteger i = 0; i < dir.length; ++i) hash = (hash ^ ((const uint8_t *)dir.bytes)[i]) * 1099511628211ULL;
    socketPath = [NSString stringWithFormat:@"/tmp/pano-scrobbler-%u-%016llx.sock", getuid(), (unsigned long long)hash];
}

static bool ensureServer() {
    if (serverFd >= 0) return true;
    configureSocketPath();
    [[NSFileManager defaultManager] createDirectoryAtPath:dataDir() withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *lock = [dataDir() stringByAppendingPathComponent:@".instance.lock"];
    lockFd = open(lock.fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (lockFd < 0) return false;
    if (flock(lockFd, LOCK_EX | LOCK_NB) != 0) { close(lockFd); lockFd = -1; return false; }
    sockaddr_un address;
    if (!unixAddress(socketPath, address)) return false;
    unlink(socketPath.fileSystemRepresentation);
    serverFd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (serverFd < 0 || bind(serverFd, (sockaddr *)&address, sizeof(address)) || listen(serverFd, 8)) {
        if (serverFd >= 0) close(serverFd);
        serverFd = -1;
        close(lockFd); lockFd = -1;
        logMessage(@"Could not create the single-instance socket.");
        return false;
    }
    chmod(socketPath.fileSystemRepresentation, 0600);
    return true;
}

static bool writeAll(int fd, NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger sent = 0;
    while (sent < data.length) {
        ssize_t count = send(fd, bytes + sent, data.length - sent, 0);
        if (count <= 0) return false;
        sent += count;
    }
    return true;
}

static void receiveIpc(int fd) {
    int client = accept(fd, nullptr, nullptr);
    if (client < 0) return;
    struct timeval timeout = {1, 0};
    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    uid_t uid; gid_t gid;
    if (getpeereid(client, &uid, &gid) || uid != getuid()) { close(client); return; }
    NSMutableData *data = [NSMutableData data];
    char buffer[1024]; ssize_t count;
    while (data.length < 65536 && (count = recv(client, buffer, sizeof(buffer), 0)) > 0)
        [data appendBytes:buffer length:count];
    close(client);
    NSDictionary *command = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![command isKindOfClass:NSDictionary.class] || ![command[@"command"] isKindOfClass:NSString.class] ||
        ![command[@"arg"] isKindOfClass:NSString.class]) return;
    withJava([&](JNIEnv *env) {
        env->CallStaticVoidMethod(coreClass, env->GetStaticMethodID(coreClass,
            "onReceiveIpcCommand", "(Ljava/lang/String;Ljava/lang/String;)V"), jstr(env, command[@"command"]), jstr(env, command[@"arg"]));
    });
}

#include "DiscordIPC.h"

extern "C" {
JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *javaVm, void *) {
    vm = javaVm;
    JNIEnv *env;
    if (vm->GetEnv((void **)&env, JNI_VERSION_1_8) != JNI_OK) return JNI_ERR;
    coreClass = (jclass)env->NewGlobalRef(env->FindClass("com/arn/scrobble/PanoNativeComponents"));
    Dl_info info;
    if (dladdr((void *)JNI_OnLoad, &info)) nativeDir = [@(info.dli_fname) stringByDeletingLastPathComponent];
    return JNI_VERSION_1_8;
}

JNIEXPORT void JNICALL PANO(setEnvironmentVariable)(JNIEnv *env, jclass, jstring key, jstring value) {
    setenv(str(env, key).UTF8String, str(env, value).UTF8String, 1);
}
JNIEXPORT void JNICALL PANO(setLogFilePath)(JNIEnv *env, jclass, jstring file) {
    std::lock_guard<std::mutex> guard(logMutex);
    logPath = str(env, file);
}
JNIEXPORT void JNICALL PANO(startEventLoop)(JNIEnv *, jclass) {
    @autoreleasepool {
        { std::lock_guard<std::mutex> guard(ipcMutex); ensureServer(); }
        dispatch_async(dispatch_get_main_queue(), ^{
            getUI(); themeChanged();
            [[NSDistributedNotificationCenter defaultCenter] addObserver:ui selector:@selector(appearanceChanged:)
                name:@"AppleInterfaceThemeChangedNotification" object:nil];
        });
        while (!stopping) {
            @autoreleasepool {
                pollPlayers();
                int fd;
                { std::lock_guard<std::mutex> guard(ipcMutex); fd = serverFd; }
                struct pollfd event = {fd, POLLIN, 0};
                if (poll(&event, 1, 1000) > 0 && (event.revents & POLLIN)) receiveIpc(fd);
            }
        }
    }
}
JNIEXPORT void JNICALL PANO(stopEventLoop)(JNIEnv *, jclass) {
    stopping = true;
    { std::lock_guard<std::mutex> guard(discordMutex); discordClose(); }
    std::lock_guard<std::mutex> guard(ipcMutex);
    if (serverFd >= 0) { close(serverFd); serverFd = -1; }
    if (lockFd >= 0) {
        unlink(socketPath.fileSystemRepresentation);
        close(lockFd); lockFd = -1;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (statusItem) { [NSStatusBar.systemStatusBar removeStatusItem:statusItem]; statusItem = nil; }
        if (ui) [[NSDistributedNotificationCenter defaultCenter] removeObserver:ui];
    });
}
JNIEXPORT void JNICALL PANO(refreshSessions)(JNIEnv *, jclass) { refresh = true; }
JNIEXPORT void JNICALL PANO(skip)(JNIEnv *env, jclass, jstring app) { @autoreleasepool { playerCommand(@"skip", str(env, app)); } }

static NSMutableDictionary *mutedVolumes = [NSMutableDictionary dictionary];
static std::mutex volumeMutex;
JNIEXPORT void JNICALL PANO(mute)(JNIEnv *env, jclass, jstring app) {
    @autoreleasepool {
        std::lock_guard<std::mutex> guard(volumeMutex);
        NSString *appId = str(env, app);
        if (mutedVolumes[appId]) return;
        NSDictionary *result = playerCommand(@"volume", appId, @"0");
        if (result[@"volume"]) mutedVolumes[appId] = result[@"volume"];
    }
}
JNIEXPORT void JNICALL PANO(unmute)(JNIEnv *env, jclass, jstring app) {
    @autoreleasepool {
        std::lock_guard<std::mutex> guard(volumeMutex);
        NSString *appId = str(env, app);
        if (mutedVolumes[appId] && playerCommand(@"volume", appId, [mutedVolumes[appId] stringValue]))
            [mutedVolumes removeObjectForKey:appId];
    }
}
JNIEXPORT jstring JNICALL PANO(getMachineId)(JNIEnv *env, jclass) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"));
    NSString *identifier = nil;
    if (service) {
        identifier = CFBridgingRelease(IORegistryEntryCreateCFProperty(service, CFSTR(kIOPlatformUUIDKey), kCFAllocatorDefault, 0));
        IOObjectRelease(service);
    }
    return jstr(env, identifier ?: NSUserName());
}
JNIEXPORT jboolean JNICALL PANO(sendIpcCommand)(JNIEnv *env, jclass, jstring command, jstring arg) {
    @autoreleasepool {
        std::lock_guard<std::mutex> guard(ipcMutex);
        configureSocketPath();
        int fd = connectSocket(socketPath);
        if (fd < 0) {
            // Only launching the UI claims ownership; CLI commands must never create a server.
            if ([str(env, command) isEqualToString:@"focus-existing"]) {
                if (ensureServer()) return JNI_FALSE;
                // A concurrent launch may have the lock but not yet have bound its socket.
                for (int attempt = 0; attempt < 20 && fd < 0; ++attempt) { usleep(25000); fd = connectSocket(socketPath); }
            }
            if (fd < 0) return JNI_FALSE;
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"command": str(env, command), @"arg": str(env, arg)} options:0 error:nil];
        bool sent = writeAll(fd, data);
        shutdown(fd, SHUT_WR);
        close(fd);
        return sent;
    }
}
JNIEXPORT void JNICALL PANO(setTray)(JNIEnv *env, jclass, jstring iconsDir, jstring icon, jstring tooltip, jobjectArray ids, jobjectArray texts) {
    @autoreleasepool {
    NSString *name = str(env, icon), *tip = str(env, tooltip);
    NSArray *itemIds = strings(env, ids), *labels = strings(env, texts);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!statusItem) statusItem = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
        NSString *symbol = [name containsString:@"error"] ? @"exclamationmark.circle" :
            ([name containsString:@"scrobbling"] ? @"waveform" : @"music.note");
        NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:@"Pano Scrobbler"];
        [image setTemplate:YES];
        statusItem.button.image = image;
        statusItem.button.toolTip = tip;
        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"Pano Scrobbler"];
        menu.autoenablesItems = NO;
        for (NSUInteger i = 0; i < MIN(itemIds.count, labels.count); ++i) {
            if ([itemIds[i] hasPrefix:@"Separator"]) { [menu addItem:NSMenuItem.separatorItem]; continue; }
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:labels[i] action:@selector(menuClicked:) keyEquivalent:@""];
            item.target = getUI();
            item.representedObject = itemIds[i];
            [menu addItem:item];
        }
        statusItem.menu = menu;
    });
    }
}
JNIEXPORT void JNICALL PANO(notify)(JNIEnv *env, jclass, jstring title, jstring body) {
    @autoreleasepool {
    NSString *heading = str(env, title), *message = str(env, body);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![NSBundle.mainBundle.bundlePath.pathExtension isEqualToString:@"app"]) return;
        UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
        center.delegate = getUI();
        [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
            completionHandler:^(BOOL granted, NSError *error) {
            if (!granted) return;
            UNMutableNotificationContent *content = [UNMutableNotificationContent new];
            content.title = heading; content.body = message;
            UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:content trigger:nil];
            [center addNotificationRequest:request withCompletionHandler:nil];
        }];
    });
    }
}
JNIEXPORT void JNICALL PANO(fileChooser)(JNIEnv *env, jclass, jint request, jboolean save, jstring title, jstring name, jobjectArray extensions) {
    NSString *heading = str(env, title), *fileName = str(env, name);
    NSArray<NSString *> *suffixes = strings(env, extensions);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSSavePanel *panel = save ? [NSSavePanel savePanel] : [NSOpenPanel openPanel];
        panel.title = heading; panel.nameFieldStringValue = fileName;
        // allowedFileTypes accepts extensions; retain support for project-defined CSV/JSONL types.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        NSMutableArray *types = [NSMutableArray array];
        for (NSString *suffix in suffixes) [types addObject:[suffix hasPrefix:@"."] ? [suffix substringFromIndex:1] : suffix];
        panel.allowedFileTypes = types;
#pragma clang diagnostic pop
        if (!save) {
            NSOpenPanel *openPanel = (NSOpenPanel *)panel;
            openPanel.canChooseDirectories = NO; openPanel.allowsMultipleSelection = NO;
        }
        [panel beginWithCompletionHandler:^(NSModalResponse response) {
            NSString *url = response == NSModalResponseOK ? panel.URL.absoluteString : @"";
            withJava([&](JNIEnv *callbackEnv) {
                callbackEnv->CallStaticVoidMethod(coreClass, callbackEnv->GetStaticMethodID(coreClass,
                    "onFilePicked", "(ILjava/lang/String;)V"), request, jstr(callbackEnv, url));
            });
        }];
    });
}
// These methods are guarded by platform checks at their call sites.
JNIEXPORT void JNICALL PANO(applyWindowEffects)(JNIEnv *, jclass, jlong, jboolean, jboolean) {}
JNIEXPORT jboolean JNICALL PANO(isFileLockedWindows)(JNIEnv *, jclass, jstring) { return JNI_FALSE; }
JNIEXPORT jboolean JNICALL PANO(attachParentConsoleWindows)(JNIEnv *, jclass) { return JNI_FALSE; }
JNIEXPORT void JNICALL PANO(openUrlLinux)(JNIEnv *env, jclass, jstring url) {
    NSURL *target = [NSURL URLWithString:str(env, url)];
    if (target) dispatch_async(dispatch_get_main_queue(), ^{ [NSWorkspace.sharedWorkspace openURL:target]; });
}
JNIEXPORT void JNICALL PANO(autoStartLinux)(JNIEnv *, jclass, jboolean) {}
JNIEXPORT jboolean JNICALL PANO(updateDiscordActivity)(JNIEnv *env, jclass, jstring clientId, jstring name, jstring state, jstring details, jstring largeText, jlong startTime, jlong endTime, jstring artUrl, jstring detailsUrl, jboolean playing, jint statusLine, jstring buttonText, jstring buttonUrl) {
    @autoreleasepool {
        std::lock_guard<std::mutex> guard(discordMutex);
        if (!discordConnect(str(env, clientId))) return JNI_FALSE;
        NSMutableDictionary *activity = [@{@"type": @2, @"name": str(env, name),
            @"state": str(env, state), @"details": str(env, details)} mutableCopy];
        if (playing && startTime > 0) {
            NSMutableDictionary *timestamps = [@{@"start": @(startTime)} mutableCopy];
            if (endTime > startTime) timestamps[@"end"] = @(endTime);
            activity[@"timestamps"] = timestamps;
        }
        if (str(env, artUrl).length) activity[@"assets"] = @{@"large_image": str(env, artUrl), @"large_text": str(env, largeText)};
        if (str(env, buttonText).length && str(env, buttonUrl).length)
            activity[@"buttons"] = @[@{@"label": str(env, buttonText), @"url": str(env, buttonUrl)}];
        return discordActivity(activity);
    }
}
JNIEXPORT jboolean JNICALL PANO(clearDiscordActivity)(JNIEnv *, jclass, jboolean shutdown) {
    std::lock_guard<std::mutex> guard(discordMutex);
    bool result = discordFd < 0 || discordActivity(NSNull.null);
    if (shutdown) discordClose();
    return result;
}

JNIEXPORT void JNICALL WEB(startEventLoop)(JNIEnv *env, jclass clazz) {
    {
        std::lock_guard<std::mutex> guard(webMutex);
        if (!webClass) webClass = (jclass)env->NewGlobalRef(clazz);
    }
    std::unique_lock<std::mutex> guard(webMutex);
    webCondition.wait(guard, [] { return webQuit; });
}
JNIEXPORT void JNICALL WEB(launchWebView)(JNIEnv *env, jclass clazz, jstring initialUrl, jstring prefix, jstring cookiesUrl, jstring dataDir, jint proxyType, jstring proxyHost, jint proxyPort) {
    {
        std::lock_guard<std::mutex> guard(webMutex);
        if (!webClass) webClass = (jclass)env->NewGlobalRef(clazz);
    }
    NSString *url = str(env, initialUrl), *scheme = str(env, prefix);
    NSString *host = [NSURL URLWithString:str(env, cookiesUrl)].host ?: @"";
    NSString *proxy = str(env, proxyHost);
    dispatch_async(dispatch_get_main_queue(), ^{
        [loginWindow close];
        callbackScheme = scheme; cookieHost = host;
        WKWebViewConfiguration *config = [WKWebViewConfiguration new];
        // A fresh ephemeral store keeps account cookies out of other data-directory profiles.
        config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
        if (proxyType != 0 && proxy.length && proxyPort > 0) {
            NSURLComponents *components = [NSURLComponents componentsWithString:[@"http://" stringByAppendingString:proxy]];
            NSString *proxyName = components.host ?: proxy;
            nw_endpoint_t endpoint = nw_endpoint_create_host(proxyName.UTF8String, @(proxyPort).stringValue.UTF8String);
            nw_proxy_config_t proxyConfig = proxyType == 2 ? nw_proxy_config_create_socksv5(endpoint) : nw_proxy_config_create_http_connect(endpoint, nullptr);
            if (components.user.length) nw_proxy_config_set_username_and_password(proxyConfig, components.user.UTF8String, (components.password ?: @"").UTF8String);
            nw_proxy_config_set_failover_allowed(proxyConfig, false);
            config.websiteDataStore.proxyConfigurations = @[proxyConfig];
        }
        loginWebView = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 900, 700) configuration:config];
        loginWebView.navigationDelegate = getUI();
        loginWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 900, 700)
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        loginWindow.releasedWhenClosed = NO;
        loginWindow.title = @"Pano Scrobbler — Sign in";
        loginWindow.contentView = loginWebView;
        loginWindow.delegate = getUI();
        [loginWindow center];
        [loginWindow makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
        NSURL *target = [NSURL URLWithString:url];
        if (target) [loginWebView loadRequest:[NSURLRequest requestWithURL:target]];
    });
}
JNIEXPORT void JNICALL WEB(close)(JNIEnv *, jclass) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [loginWebView stopLoading]; [loginWindow close]; loginWebView = nil; loginWindow = nil;
    });
}
JNIEXPORT void JNICALL WEB(quit)(JNIEnv *, jclass) {
    { std::lock_guard<std::mutex> guard(webMutex); webQuit = true; }
    webCondition.notify_all();
    WEB(close)(nullptr, nullptr);
}
} // extern C
