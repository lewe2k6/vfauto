#import "GiaGocConfig.h"
#import <spawn.h>
#import <notify.h>
#import <signal.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import <fcntl.h>
#import <unistd.h>
#import <dlfcn.h>

extern char **environ;

#ifndef POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE
#define POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1
#endif
extern int posix_spawnattr_set_persona_np(const posix_spawnattr_t * __restrict, uid_t, uint32_t);
extern int posix_spawnattr_set_persona_uid_np(const posix_spawnattr_t * __restrict, uid_t);
extern int posix_spawnattr_set_persona_gid_np(const posix_spawnattr_t * __restrict, gid_t);

static BOOL writeGiaGocPlistAtomically(NSDictionary *dict, NSString *path) {
    if (!dict || path.length == 0) return NO;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dict
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:nil];
    if (!data) return NO;
    BOOL ok = [data writeToFile:path options:NSDataWritingAtomic error:nil];
    if (ok) {
        chmod([path fileSystemRepresentation], 0666);
        [[NSFileManager defaultManager] setAttributes:@{NSFileProtectionKey: NSFileProtectionNone}
                                         ofItemAtPath:path
                                                error:nil];
    }
    return ok;
}

@implementation GiaGocConfig

- (instancetype)init {
    self = [super init];
    if (self) {
        _masterEnabled     = NO;
        _statusPillEnabled = YES;
        _farePopupEnabled  = YES;
        _popupDurationSec  = 3.0;
        _popupPosition     = GiaGocPopupPositionTop;
        _driverAppBundleID = @"vn.gsm.md";
    }
    return self;
}

+ (instancetype)loadFromDisk {
    GiaGocConfig *cfg = [[GiaGocConfig alloc] init];
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kGiaGocConfigPath];
    if (![d isKindOfClass:[NSDictionary class]]) return cfg;
    if (d[@"masterEnabled"])     cfg.masterEnabled     = [d[@"masterEnabled"] boolValue];
    if (d[@"statusPillEnabled"]) cfg.statusPillEnabled = [d[@"statusPillEnabled"] boolValue];
    if (d[@"farePopupEnabled"])  cfg.farePopupEnabled  = [d[@"farePopupEnabled"] boolValue];
    if ([d[@"popupDurationSec"] respondsToSelector:@selector(doubleValue)]) {
        double sec = [d[@"popupDurationSec"] doubleValue];
        if (isfinite(sec)) cfg.popupDurationSec = fmax(1.5, fmin(6.0, sec));
    }
    if (d[@"popupPosition"]) {
        NSInteger p = [d[@"popupPosition"] integerValue];
        cfg.popupPosition = (p >= 0 && p <= 2) ? (GiaGocPopupPosition)p : GiaGocPopupPositionTop;
    }
    if ([d[@"driverAppBundleID"] isKindOfClass:[NSString class]] && [(NSString *)d[@"driverAppBundleID"] length] > 0) {
        cfg.driverAppBundleID = d[@"driverAppBundleID"];
    }
    return cfg;
}

- (void)saveToDiskAndNotify:(BOOL)sendNotify {
    NSDictionary *d = @{
        @"masterEnabled":     @(self.masterEnabled),
        @"statusPillEnabled": @(self.statusPillEnabled),
        @"farePopupEnabled":  @(self.farePopupEnabled),
        @"popupDurationSec":  @(fmax(1.5, fmin(6.0, self.popupDurationSec))),
        @"popupPosition":     @(self.popupPosition),
        @"driverAppBundleID": self.driverAppBundleID ?: @"vn.gsm.md"
    };
    writeGiaGocPlistAtomically(d, kGiaGocConfigPath);
    if (sendNotify) {
        notify_post(kGiaGocNotifyReload);
    }
}

@end

@implementation GiaGocRuntimeState

- (instancetype)init {
    self = [super init];
    if (self) {
        _seenCountToday = 0;
        _trackingDateYMD = LocalCalendarDateYMDForEpoch(0.0, nil);
        _workerHeartbeatEpoch = 0.0;
        _daemonBinaryPath = @"";
        _statusText = @"Đang tắt";
        _containerStatus = @"Chưa kiểm tra Xanh SM Driver";
    }
    return self;
}

+ (instancetype)loadState {
    GiaGocRuntimeState *st = [[GiaGocRuntimeState alloc] init];
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:kGiaGocStatePath];
    if (![d isKindOfClass:[NSDictionary class]]) return st;
    if (d[@"seenCountToday"])       st.seenCountToday = MAX(0, [d[@"seenCountToday"] integerValue]);
    if ([d[@"trackingDateYMD"] isKindOfClass:[NSString class]]) st.trackingDateYMD = d[@"trackingDateYMD"];
    if (d[@"workerHeartbeatEpoch"]) st.workerHeartbeatEpoch = [d[@"workerHeartbeatEpoch"] doubleValue];
    if ([d[@"daemonBinaryPath"] isKindOfClass:[NSString class]]) st.daemonBinaryPath = d[@"daemonBinaryPath"];
    if ([d[@"statusText"] isKindOfClass:[NSString class]]) st.statusText = d[@"statusText"];
    if ([d[@"containerStatus"] isKindOfClass:[NSString class]]) st.containerStatus = d[@"containerStatus"];
    return st;
}

- (void)saveStateAndNotify:(BOOL)sendNotify {
    NSDictionary *d = @{
        @"seenCountToday":       @(MAX(0, self.seenCountToday)),
        @"trackingDateYMD":      self.trackingDateYMD ?: @"",
        @"workerHeartbeatEpoch": @(self.workerHeartbeatEpoch),
        @"daemonBinaryPath":     self.daemonBinaryPath ?: @"",
        @"statusText":           self.statusText ?: @"",
        @"containerStatus":      self.containerStatus ?: @""
    };
    writeGiaGocPlistAtomically(d, kGiaGocStatePath);
    if (sendNotify) {
        notify_post(kGiaGocNotifyStats);
    }
}

@end

// Minimal FilterConfig stub so GSMOrderPayloadSniffer.m links cleanly without pulling TSUtil.m!
@implementation FilterConfig
- (instancetype)init {
    self = [super init];
    if (self) {
        _masterEnabled     = YES;
        _driverAppBundleID = @"vn.gsm.md";
        _driverAppExecName = @"GreenSMDriver";
    }
    return self;
}
+ (instancetype)loadFromDisk {
    FilterConfig *fc = [[FilterConfig alloc] init];
    GiaGocConfig *gc = [GiaGocConfig loadFromDisk];
    fc.masterEnabled = gc.masterEnabled;
    if (gc.driverAppBundleID.length > 0) fc.driverAppBundleID = gc.driverAppBundleID;
    return fc;
}
- (void)saveToDiskAndNotify:(BOOL)sendNotify { (void)sendNotify; }
@end

int spawnRootGiaGoc(NSString *path, NSArray<NSString *> *args) {
    if (path.length == 0 || ![[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
        return -1;
    }
    NSMutableArray<NSString *> *full = [NSMutableArray arrayWithObject:path];
    if (args.count > 0) [full addObjectsFromArray:args];

    char **argv = (char **)calloc(full.count + 1, sizeof(char *));
    if (!argv) return -1;
    for (NSUInteger i = 0; i < full.count; i++) {
        argv[i] = strdup([full[i] fileSystemRepresentation]);
    }

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_set_persona_np(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    posix_spawnattr_set_persona_uid_np(&attr, 0);
    posix_spawnattr_set_persona_gid_np(&attr, 0);

    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], NULL, &attr, argv, environ);
    posix_spawnattr_destroy(&attr);
    for (NSUInteger i = 0; i < full.count; i++) free(argv[i]);
    free(argv);
    return (rc == 0) ? 0 : rc;
}

NSString *resolveLiveGiaGocDaemonPath(void) {
    NSString *bundlePath = [[NSBundle mainBundle] bundlePath];
    if (bundlePath.length > 0) {
        NSString *cand = [bundlePath stringByAppendingPathComponent:@"giagocd"];
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:cand]) {
            return cand;
        }
    }
    GiaGocRuntimeState *st = [GiaGocRuntimeState loadState];
    if (st.daemonBinaryPath.length > 0 && [[NSFileManager defaultManager] isExecutableFileAtPath:st.daemonBinaryPath]) {
        return st.daemonBinaryPath;
    }
    return @"";
}

static pid_t readAlivePidFromPath(NSString *pidPath) {
    NSString *s = [NSString stringWithContentsOfFile:pidPath encoding:NSUTF8StringEncoding error:nil];
    if (!s || s.length == 0) return 0;
    pid_t p = (pid_t)[s integerValue];
    if (p <= 1) return 0;
    if (kill(p, 0) == 0 || errno == EPERM) return p;
    return 0;
}

pid_t getRunningGiaGocWorkerPID(void) {
    return readAlivePidFromPath(kGiaGocWorkerPidPath);
}

pid_t getRunningGiaGocWatchdogPID(void) {
    return readAlivePidFromPath(kGiaGocWatchdogPidPath);
}

BOOL startGiaGocDaemonIfNeeded(void) {
    pid_t wd = getRunningGiaGocWatchdogPID();
    pid_t wk = getRunningGiaGocWorkerPID();
    if (wd > 1 && wk > 1) {
        notify_post(kGiaGocNotifyReload);
        return YES;
    }
    NSString *binPath = resolveLiveGiaGocDaemonPath();
    if (binPath.length == 0) return NO;
    return (spawnRootGiaGoc(binPath, @[@"--launch"]) == 0);
}

void stopGiaGocDaemon(void) {
    notify_post(kGiaGocNotifyStop);
    NSString *binPath = resolveLiveGiaGocDaemonPath();
    if (binPath.length > 0) {
        spawnRootGiaGoc(binPath, @[@"--kill-all"]);
    }
}

BOOL isGiaGocScreenLocked(void) {
    static int sLockToken = -1;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        notify_register_check("com.apple.springboard.lockstate", &sLockToken);
    });
    if (sLockToken < 0) return NO;
    uint64_t state = 0;
    if (notify_get_state(sLockToken, &state) == NOTIFY_STATUS_OK) {
        return (state != 0);
    }
    return NO;
}

void appendGiaGocHistoryRecord(NSDictionary *rec) {
    if (![rec isKindOfClass:[NSDictionary class]]) return;
    NSMutableArray<NSDictionary *> *arr = [loadGiaGocHistoryRecords() mutableCopy];
    // Replace if same orderId already at top (e.g. FSCache enrichment frame)
    NSString *oid = [rec[@"orderId"] isKindOfClass:[NSString class]] ? rec[@"orderId"] : @"";
    if (oid.length > 0) {
        for (NSUInteger i = 0; i < arr.count; i++) {
            if ([arr[i][@"orderId"] isEqualToString:oid]) {
                [arr removeObjectAtIndex:i];
                break;
            }
        }
    }
    [arr insertObject:rec atIndex:0];
    while (arr.count > 50) {
        [arr removeLastObject];
    }
    NSMutableString *out = [NSMutableString stringWithCapacity:(arr.count * 180)];
    for (NSDictionary *it in arr) {
        NSData *jd = [NSJSONSerialization dataWithJSONObject:it options:0 error:nil];
        if (!jd) continue;
        NSString *ln = [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding];
        if (ln.length > 0) {
            [out appendString:[ln stringByReplacingOccurrencesOfString:@"\n" withString:@" "]];
            [out appendString:@"\n"];
        }
    }
    [out writeToFile:kGiaGocHistoryPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chmod([kGiaGocHistoryPath fileSystemRepresentation], 0666);
    [[NSFileManager defaultManager] setAttributes:@{NSFileProtectionKey: NSFileProtectionNone}
                                     ofItemAtPath:kGiaGocHistoryPath
                                            error:nil];
}

NSArray<NSDictionary *> *loadGiaGocHistoryRecords(void) {
    NSString *raw = [NSString stringWithContentsOfFile:kGiaGocHistoryPath encoding:NSUTF8StringEncoding error:nil];
    if (!raw || raw.length == 0) return @[];
    NSArray<NSString *> *lines = [raw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSDictionary *> *out = [NSMutableArray arrayWithCapacity:lines.count];
    for (NSString *ln in lines) {
        if (ln.length < 2) continue;
        NSData *d = [ln dataUsingEncoding:NSUTF8StringEncoding];
        if (!d) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if ([obj isKindOfClass:[NSDictionary class]]) [out addObject:(NSDictionary *)obj];
    }
    return [out copy];
}

void clearGiaGocHistoryRecords(void) {
    [@"" writeToFile:kGiaGocHistoryPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chmod([kGiaGocHistoryPath fileSystemRepresentation], 0666);
}

NSString *formatGiaGocVND(NSInteger vnd) {
    if (vnd <= 0) return @"0đ";
    NSString *digits = [NSString stringWithFormat:@"%ld", (long)vnd];
    NSMutableString *out = [NSMutableString string];
    NSInteger len = (NSInteger)digits.length;
    for (NSInteger i = 0; i < len; i++) {
        if (i > 0 && ((len - i) % 3 == 0)) [out appendString:@"."];
        [out appendFormat:@"%C", [digits characterAtIndex:(NSUInteger)i]];
    }
    [out appendString:@"đ"];
    return out;
}
