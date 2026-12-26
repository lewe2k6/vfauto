#import "SharedConfig.h"
#import <AudioToolbox/AudioToolbox.h>
#import <mach/mach.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <spawn.h>
#import <signal.h>
#import <notify.h>
#import <fcntl.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/time.h>
#import <sys/wait.h>
#import <unistd.h>
#import <errno.h>
#import <string.h>
#import <math.h>

#ifndef errSecSuccess
#define errSecSuccess 0
#endif

#ifndef SZOMB
#define SZOMB 5
#endif

#ifndef POSIX_SPAWN_CLOEXEC_DEFAULT
#define POSIX_SPAWN_CLOEXEC_DEFAULT 0x4000
#endif

#ifndef F_SETPROTECTIONCLASS
#define F_SETPROTECTIONCLASS 64
#endif

#ifndef PROTECTION_CLASS_D
#define PROTECTION_CLASS_D 4
#endif

#ifdef MAP_RELAY_STANDALONE
#define kDaemonControlLockPath "/var/mobile/Library/Preferences/com.vn.utility.maprelay.ctl.lock"
#else
#define kDaemonControlLockPath "/var/mobile/Library/Preferences/com.vn.utility.batterycheck.ctl.lock"
#endif

#define POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE 1
typedef int (*persona_np_f)(const posix_spawnattr_t * __restrict, uid_t, uint32_t);
typedef int (*persona_id_f)(const posix_spawnattr_t * __restrict, uid_t);
typedef void (*BKSTerminateApp_f)(CFStringRef bundleID, int reasonID, bool report, CFStringRef description);
typedef int (*SBSLaunchApp_f)(CFStringRef bundleID, Boolean suspended);
typedef CFStringRef (*SBSCopyFrontmostApp_f)(void);
extern char **environ;

@implementation InstalledAppInfo
@end

#pragma mark - Lock-Screen Safe (PROTECTION_CLASS_D) Atomic File I/O

static void markFileProtectionNone(const char *cPath) {
    if (!cPath || cPath[0] == '\0') return;
    int fd = open(cPath, O_RDWR);
    if (fd < 0) {
        fd = open(cPath, O_RDONLY);
    }
    if (fd >= 0) {
        fcntl(fd, F_SETPROTECTIONCLASS, PROTECTION_CLASS_D);
        close(fd);
    }
    if (geteuid() == 0) {
        chown(cPath, 501, 501);
    }
    chmod(cPath, 0666);
}

static BOOL writeDictUnprotectedAtomically(NSDictionary *dict, NSString *path) {
    if (!dict || !path || path.length == 0) return NO;
    NSError *err = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:dict
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:&err];
    if (!data || err) return NO;

    BOOL ok = [data writeToFile:path
                        options:(NSDataWritingAtomic | NSDataWritingFileProtectionNone)
                          error:nil];
    if (!ok) {
        ok = [data writeToFile:path options:NSDataWritingAtomic error:nil];
    }
    markFileProtectionNone([path fileSystemRepresentation]);
    return ok;
}

BOOL writeStringUnprotectedAtomically(NSString *str, NSString *path) {
    if (!path || path.length == 0) return NO;
    NSData *data = [(str ?: @"") dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return NO;

    BOOL ok = [data writeToFile:path
                        options:(NSDataWritingAtomic | NSDataWritingFileProtectionNone)
                          error:nil];
    if (!ok) {
        ok = [data writeToFile:path options:NSDataWritingAtomic error:nil];
    }
    markFileProtectionNone([path fileSystemRepresentation]);
    return ok;
}

void upgradeSharedFilesProtectionNone(void) {
    NSArray<NSString *> *paths = @[
        kConfigPlistPath,
        kRuntimeStatePath,
        kMapRelayQueuePath,
        kGmapsBundleCachePath,
        kGmapsSyncStatePath,
        kGmapsInfoBackupPath,
        kDaemonLogPath,
        kDaemonPidPath,
        kWatchdogPidPath
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in paths) {
        const char *cPath = [p fileSystemRepresentation];
        if (cPath && access(cPath, F_OK) == 0) {
            [fm setAttributes:@{ NSFileProtectionKey: NSFileProtectionNone } ofItemAtPath:p error:nil];
            markFileProtectionNone(cPath);
        }
    }
}

static NSDictionary *readDictSafelyWithRetry(NSString *path) {
    if (!path || path.length == 0) return nil;
    const char *cPath = [path fileSystemRepresentation];
    if (!cPath || (access(cPath, F_OK) != 0 && errno == ENOENT)) {
        return nil;
    }

    for (int attempt = 0; attempt < 4; attempt++) {
        if (attempt > 0) {
            usleep(18000);
        }
        NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingUncached error:nil];
        if (data.length > 0) {
            id obj = [NSPropertyListSerialization propertyListWithData:data
                                                               options:NSPropertyListImmutable
                                                                format:NULL
                                                                 error:nil];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                return (NSDictionary *)obj;
            }
        }
        NSDictionary *fallback = [NSDictionary dictionaryWithContentsOfFile:path];
        if ([fallback isKindOfClass:[NSDictionary class]]) {
            return fallback;
        }
    }
    return nil;
}

BOOL readMasterEnabledSafely(BOOL defaultIfUnreadable) {
    const char *cPath = [kConfigPlistPath fileSystemRepresentation];
    if (!cPath) return NO;
    if (access(cPath, F_OK) != 0) {
        if (errno == ENOENT) {
            return NO;
        }
        return defaultIfUnreadable;
    }
    NSDictionary *dict = readDictSafelyWithRetry(kConfigPlistPath);
    if (!dict) {
        // File exists on disk, so a nil dictionary means transient lock/I/O contention — NEVER kill Watchdog!
        return defaultIfUnreadable;
    }
    id val = dict[@"masterEnabled"];
    return val ? [val boolValue] : NO;
}

NSString *generateRandomMapRelayTopic(void) {
    static const char kAlphabet[] = "abcdefghjkmnpqrstuvwxyz23456789";
    char buf[9];
    for (int i = 0; i < 8; i++) {
        buf[i] = kAlphabet[arc4random_uniform((uint32_t)(sizeof(kAlphabet) - 1))];
    }
    buf[8] = '\0';
    return [NSString stringWithFormat:@"vf-map-%s", buf];
}

NSString *sanitizeMapRelayTopic(NSString *rawTopic) {
    if (!rawTopic || rawTopic.length == 0) return @"";
    NSString *low = [rawTopic.lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableString *clean = [NSMutableString stringWithCapacity:low.length];
    for (NSUInteger i = 0; i < low.length && clean.length < 48; i++) {
        unichar c = [low characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_') {
            [clean appendFormat:@"%C", c];
        }
    }
    while ([clean hasPrefix:@"-"] || [clean hasPrefix:@"_"]) {
        [clean deleteCharactersInRange:NSMakeRange(0, 1)];
    }
    return [clean copy];
}

NSString *buildMapRelayViewerURLString(NSString *topic) {
    NSString *clean = sanitizeMapRelayTopic(topic);
    if (clean.length < 4) clean = @"vf-map";
    return [NSString stringWithFormat:@"%@?k=%@", kMapRelayViewerBaseURL, clean];
}

NSString *sanitizeBarkKeyOrURL(NSString *rawInput) {
    if (!rawInput || ![rawInput isKindOfClass:[NSString class]] || rawInput.length == 0) {
        return @"";
    }
    NSCharacterSet *trimSet = [NSCharacterSet characterSetWithCharactersInString:@" \t\r\n\"'`"];
    NSString *s = [rawInput stringByTrimmingCharactersInSet:trimSet];
    if (s.length == 0) return @"";

    // Handle full Bark URL copied from Bark app (e.g. https://api.day.app/AbCdEfGhIjKlMnOpQrStUv/Here_is_body)
    NSRange schemeRange = [s rangeOfString:@"://"];
    if (schemeRange.location != NSNotFound) {
        NSString *scheme = [[s substringToIndex:schemeRange.location] lowercaseString];
        NSString *afterScheme = [s substringFromIndex:schemeRange.location + 3];
        NSRange qPos = [afterScheme rangeOfString:@"?"];
        if (qPos.location != NSNotFound) {
            afterScheme = [afterScheme substringToIndex:qPos.location];
        }
        NSRange hashPos = [afterScheme rangeOfString:@"#"];
        if (hashPos.location != NSNotFound) {
            afterScheme = [afterScheme substringToIndex:hashPos.location];
        }
        NSArray<NSString *> *parts = [afterScheme componentsSeparatedByString:@"/"];
        if (parts.count >= 2) {
            NSString *host = [parts[0] stringByTrimmingCharactersInSet:trimSet];
            NSString *firstSeg = @"";
            for (NSUInteger i = 1; i < parts.count; i++) {
                NSString *cand = [parts[i] stringByTrimmingCharactersInSet:trimSet];
                if (cand.length > 0 &&
                    ![cand.lowercaseString isEqualToString:@"push"] &&
                    ![cand.lowercaseString isEqualToString:@"ping"]) {
                    firstSeg = cand;
                    break;
                }
            }
            NSMutableString *cleanKey = [NSMutableString stringWithCapacity:firstSeg.length];
            for (NSUInteger i = 0; i < firstSeg.length && cleanKey.length < 64; i++) {
                unichar c = [firstSeg characterAtIndex:i];
                if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '-' || c == '_') {
                    [cleanKey appendFormat:@"%C", c];
                }
            }
            if (cleanKey.length >= 6) {
                if ([host.lowercaseString isEqualToString:@"api.day.app"]) {
                    return [cleanKey copy];
                }
                if (host.length > 0 && ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])) {
                    return [NSString stringWithFormat:@"%@://%@/%@", scheme, host, cleanKey];
                }
                return [cleanKey copy];
            }
        }
        return @"";
    }

    // Raw key or path-like string (e.g. "/AbCdEfGhIjKlMnOpQrStUv/Here_is_body")
    while ([s hasPrefix:@"/"]) {
        s = [s substringFromIndex:1];
    }
    NSRange slashPos = [s rangeOfString:@"/"];
    if (slashPos.location != NSNotFound) {
        s = [s substringToIndex:slashPos.location];
    }
    NSRange qPos = [s rangeOfString:@"?"];
    if (qPos.location != NSNotFound) {
        s = [s substringToIndex:qPos.location];
    }
    NSMutableString *clean = [NSMutableString stringWithCapacity:s.length];
    for (NSUInteger i = 0; i < s.length && clean.length < 64; i++) {
        unichar c = [s characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '-' || c == '_') {
            [clean appendFormat:@"%C", c];
        }
    }
    return [clean copy];
}

@implementation RuntimeDaemonState

- (instancetype)init {
    self = [super init];
    if (self) {
        _statAcceptedCount    = 0;
        _statRejectedCount    = 0;
        _pauseEndEpoch        = 0.0;
        _workerHeartbeatEpoch = 0.0;
        _phaseDescription     = @"Đang rảnh / Canh đơn";
        _daemonVersion        = @"";
        _daemonBinaryPath     = @"";
        _lastRelayedSummary   = @"";
        _lastRelayedEpoch     = 0.0;
        _arRecoveryActive     = NO;
        _arRecoveryTier       = ARRecoveryTierNormal;
        _arEffectivePct       = -1.0;
        _arServerPct          = -1.0;
        _arServerSyncEpoch    = 0.0;
        _arServerRank         = @"";
        _arTrackingDateYMD    = @"";
        _arUnlockNotifiedToday = NO;
    }
    return self;
}

+ (instancetype)loadState {
    RuntimeDaemonState *st = [[RuntimeDaemonState alloc] init];
    NSDictionary *d = readDictSafelyWithRetry(kRuntimeStatePath);
    if (!d) return st;
    if (d[@"statAcceptedCount"])    st.statAcceptedCount    = [d[@"statAcceptedCount"] integerValue];
    if (d[@"statRejectedCount"])    st.statRejectedCount    = [d[@"statRejectedCount"] integerValue];
    if (d[@"pauseEndEpoch"])        st.pauseEndEpoch        = [d[@"pauseEndEpoch"] doubleValue];
    if (d[@"workerHeartbeatEpoch"]) st.workerHeartbeatEpoch = [d[@"workerHeartbeatEpoch"] doubleValue];
    if ([d[@"phaseDescription"] isKindOfClass:[NSString class]])   st.phaseDescription   = d[@"phaseDescription"];
    if ([d[@"daemonVersion"] isKindOfClass:[NSString class]])      st.daemonVersion      = d[@"daemonVersion"];
    if ([d[@"daemonBinaryPath"] isKindOfClass:[NSString class]])   st.daemonBinaryPath   = d[@"daemonBinaryPath"];
    if ([d[@"lastRelayedSummary"] isKindOfClass:[NSString class]]) st.lastRelayedSummary = d[@"lastRelayedSummary"];
    if (d[@"lastRelayedEpoch"])     st.lastRelayedEpoch     = [d[@"lastRelayedEpoch"] doubleValue];
    if (d[@"arRecoveryActive"])     st.arRecoveryActive     = [d[@"arRecoveryActive"] boolValue];
    if (d[@"arRecoveryTier"])       st.arRecoveryTier       = (ARRecoveryTier)[d[@"arRecoveryTier"] integerValue];
    if (d[@"arEffectivePct"]) {
        double v = [d[@"arEffectivePct"] doubleValue];
        st.arEffectivePct = isfinite(v) ? v : -1.0;
    }
    if (d[@"arServerPct"]) {
        double v = [d[@"arServerPct"] doubleValue];
        st.arServerPct = isfinite(v) ? v : -1.0;
    }
    if (d[@"arServerSyncEpoch"])    st.arServerSyncEpoch    = [d[@"arServerSyncEpoch"] doubleValue];
    if ([d[@"arServerRank"] isKindOfClass:[NSString class]])       st.arServerRank       = d[@"arServerRank"];
    if ([d[@"arTrackingDateYMD"] isKindOfClass:[NSString class]])  st.arTrackingDateYMD  = d[@"arTrackingDateYMD"];
    if (d[@"arUnlockNotifiedToday"]) st.arUnlockNotifiedToday = [d[@"arUnlockNotifiedToday"] boolValue];
    return st;
}

- (void)saveStateAndNotify:(BOOL)sendNotify {
    NSDictionary *existing = [NSDictionary dictionaryWithContentsOfFile:kRuntimeStatePath];
    if ([existing isKindOfClass:[NSDictionary class]]) {
        double diskRelayEpoch = [existing[@"lastRelayedEpoch"] doubleValue];
        if (diskRelayEpoch > self.lastRelayedEpoch) {
            self.lastRelayedEpoch = diskRelayEpoch;
            if ([existing[@"lastRelayedSummary"] isKindOfClass:[NSString class]]) {
                self.lastRelayedSummary = existing[@"lastRelayedSummary"];
            }
        }
        double diskHbEpoch = [existing[@"workerHeartbeatEpoch"] doubleValue];
        if (self.workerHeartbeatEpoch > 0.0 && diskHbEpoch > self.workerHeartbeatEpoch) {
            self.workerHeartbeatEpoch = diskHbEpoch;
        }
    }

    NSDictionary *d = @{
        @"statAcceptedCount":    @(self.statAcceptedCount),
        @"statRejectedCount":    @(self.statRejectedCount),
        @"pauseEndEpoch":        @(self.pauseEndEpoch),
        @"workerHeartbeatEpoch": @(self.workerHeartbeatEpoch),
        @"phaseDescription":     self.phaseDescription ?: @"",
        @"daemonVersion":        self.daemonVersion ?: @"",
        @"daemonBinaryPath":     self.daemonBinaryPath ?: @"",
        @"lastRelayedSummary":   self.lastRelayedSummary ?: @"",
        @"lastRelayedEpoch":     @(self.lastRelayedEpoch),
        @"arRecoveryActive":     @(self.arRecoveryActive),
        @"arRecoveryTier":       @(self.arRecoveryTier),
        @"arEffectivePct":       @(isfinite(self.arEffectivePct) ? self.arEffectivePct : -1.0),
        @"arServerPct":          @(isfinite(self.arServerPct) ? self.arServerPct : -1.0),
        @"arServerSyncEpoch":     @(self.arServerSyncEpoch),
        @"arServerRank":          self.arServerRank ?: @"",
        @"arTrackingDateYMD":     self.arTrackingDateYMD ?: @"",
        @"arUnlockNotifiedToday": @(self.arUnlockNotifiedToday)
    };
    writeDictUnprotectedAtomically(d, kRuntimeStatePath);
    if (sendNotify) {
        notify_post(kNotifyStatsUpdated);
    }
}

@end

@implementation FilterConfig

- (instancetype)init {
    self = [super init];
    if (self) {
#ifdef MAP_RELAY_STANDALONE
        _masterEnabled            = YES;
#else
        _masterEnabled            = NO;
#endif
        _autoAcceptBike             = YES;
        _filterBikeEnabled          = NO;
        _rejectAllBike              = NO;
        _minBikePriceVND            = 50000;
        _expressBlockLongChau       = YES;
        _expressBlockedNoteKeywords = kDefaultExpressBlockedNotes;
        _expressRejectCloserDropoff = YES;
        _expressCloserExemptFareVND = 50000;
        _expressCloserApplyToGroup  = NO;
        _filterExpress2HNormalEnabled   = NO;
        _rejectAllExpress2HNormal       = NO;
        _minExpress2HNormalPriceVND     = 35000;
        _filterExpress2HShopeeEnabled   = NO;
        _rejectAllExpress2HShopee       = NO;
        _minExpress2HShopeePriceVND     = 35000;
        _express2HShopeeNightAutoBlock  = NO;
        _express2HShopeeNightStartMin   = 1200; // 20:00 VN
        _express2HShopeeNightEndMin     = 480;  // 08:00 VN
        _rejectAllFood              = NO;
        _minFoodPriceVND          = 25000;
        _foodBlockMallAndBasement = YES;
        _foodBlockCrowdedChains   = YES;
        _foodMaxMerchantOrders    = 8000;
        _foodMallKeywords         = kDefaultFoodMallKeywords;
        _foodChainKeywords        = kDefaultFoodChainKeywords;
        _foodAcceptLongDistance     = YES;
        _minFoodDistanceKm          = 3.0;
        _arGuardEnabled             = YES;
        _arEnterPct                 = 55;
        _arExitPct                  = 60;
        _arCriticalPct              = 52;
        _arRecoveryMaxBikeKm        = 6.0;
        _arAntiStreakOfflineEnabled = YES;
        _arAntiStreakPauseSec       = 90;
        _arHardFloor50Protect       = YES;
        _arAutoResetDaily           = YES;
        _smartCoolMode              = YES;
        _statusPillHUDEnabled     = YES;
        _tapVerifyRetries         = 2;
        _hapticEnabled            = YES;
        _dryRunMode               = NO;

        _pauseAfterRejectFood     = YES;
        _pauseDurationSec         = 120; // 2 minutes
        _autoKillAndRelaunchApp   = NO;
        _relaunchLeadSec          = 15;
        _driverAppBundleID        = @"";
        _driverAppExecName        = @"";
        _driverAppDisplayName     = @"Tự động dò Xanh SM";

        _mapRelayEnabled          = YES;
        _mapRelayTopic            = @"";
        _mapRelayBarkKey          = @"";
        _mapRelayReturnToDriver   = YES;
        _autoRelayPhoneToBark     = YES;

        _telegramLogEnabled        = NO;
        _telegramBotToken          = @"";
        _telegramChatId            = @"";
        _telegramLogMode           = 1;
        _telegramAutoSendDailyFile = YES;

        _coordMode                = CoordModeAutoOCRWithOffset;
        _closeXRatio              = 0.903; // 338.6 / 375.0 measured on iPhone 8
        _closeOffsetX             = 0.0;
        _closeOffsetY             = 0.0;
        _acceptOffsetX            = 0.0;
        _acceptOffsetY            = 0.0;
        _onlineOffsetX            = 0.0;
        _onlineOffsetY            = 0.0;

        // Exact coordinates measured from real iPhone 8 (375 x 667 pt) screenshots
        _manualCloseX             = 339.0;
        _manualCloseY             = 52.0;
        _manualAcceptX            = 187.0;
        _manualAcceptY            = 640.0;
        _manualOfflineX           = 40.0;
        _manualOfflineY           = 455.0;
        _manualOnlineX            = 187.0;
        _manualOnlineY            = 307.0;

        _scanIntervalMs           = 350;
        _acceptDelayMinMs         = 180;
        _acceptDelayMaxMs         = 420;
        _rejectDelayMinMs         = 400;
        _rejectDelayMaxMs         = 850;
        _jitterRadiusPt           = 5.0;
        _holdMinMs                = 45;
        _holdMaxMs                = 85;
        _cooldownMs               = 2500;
    }
    return self;
}

+ (instancetype)loadFromDisk {
    FilterConfig *cfg = [[FilterConfig alloc] init];
    NSDictionary *dict = readDictSafelyWithRetry(kConfigPlistPath);
    if (!dict) {
        const char *cPath = [kConfigPlistPath fileSystemRepresentation];
        if (cPath && access(cPath, F_OK) == 0) {
            // Existing config file had a momentary lock/I/O contention -> keep Master ON safely!
            cfg.masterEnabled = YES;
        }
        cfg.mapRelayTopic = generateRandomMapRelayTopic();
        if (geteuid() != 0 && ![NSThread isMainThread]) {
            InstalledAppInfo *detected = autoDetectDriverApp();
            if (detected) {
                cfg.driverAppBundleID    = detected.bundleID;
                cfg.driverAppExecName    = detected.executableName;
                cfg.driverAppDisplayName = detected.displayName;
            }
            if (!cPath || access(cPath, F_OK) != 0) {
                [cfg saveToDiskAndNotify:NO];
            }
        }
        return cfg;
    }

    #define LOAD_FINITE_DBL(key, prop, defVal) do { \
        if (dict[key]) { \
            double _v = [dict[key] doubleValue]; \
            cfg.prop = isfinite(_v) ? _v : (defVal); \
        } \
    } while (0)

    if (dict[@"masterEnabled"])          cfg.masterEnabled          = [dict[@"masterEnabled"] boolValue];
    if (dict[@"autoAcceptBike"])         cfg.autoAcceptBike         = [dict[@"autoAcceptBike"] boolValue];
    if (dict[@"filterBikeEnabled"])      cfg.filterBikeEnabled      = [dict[@"filterBikeEnabled"] boolValue];
    if (dict[@"rejectAllBike"])          cfg.rejectAllBike          = [dict[@"rejectAllBike"] boolValue];
    if (dict[@"minBikePriceVND"])        cfg.minBikePriceVND        = [dict[@"minBikePriceVND"] integerValue];
    if (dict[@"expressBlockLongChau"])   cfg.expressBlockLongChau   = [dict[@"expressBlockLongChau"] boolValue];
    if ([dict[@"expressBlockedNoteKeywords"] isKindOfClass:[NSString class]]) {
        NSString *savedExpNotes = [dict[@"expressBlockedNoteKeywords"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        cfg.expressBlockedNoteKeywords = (savedExpNotes.length > 0) ? savedExpNotes : kDefaultExpressBlockedNotes;
    }
    if (dict[@"expressRejectCloserDropoff"]) cfg.expressRejectCloserDropoff = [dict[@"expressRejectCloserDropoff"] boolValue];
    if (dict[@"expressCloserExemptFareVND"]) cfg.expressCloserExemptFareVND = [dict[@"expressCloserExemptFareVND"] integerValue];
    if (dict[@"expressCloserApplyToGroup"])  cfg.expressCloserApplyToGroup  = [dict[@"expressCloserApplyToGroup"] boolValue];
    if (dict[@"filterExpress2HNormalEnabled"])  cfg.filterExpress2HNormalEnabled  = [dict[@"filterExpress2HNormalEnabled"] boolValue];
    if (dict[@"rejectAllExpress2HNormal"])      cfg.rejectAllExpress2HNormal      = [dict[@"rejectAllExpress2HNormal"] boolValue];
    if (dict[@"minExpress2HNormalPriceVND"])    cfg.minExpress2HNormalPriceVND    = [dict[@"minExpress2HNormalPriceVND"] integerValue];
    if (dict[@"filterExpress2HShopeeEnabled"])  cfg.filterExpress2HShopeeEnabled  = [dict[@"filterExpress2HShopeeEnabled"] boolValue];
    if (dict[@"rejectAllExpress2HShopee"])      cfg.rejectAllExpress2HShopee      = [dict[@"rejectAllExpress2HShopee"] boolValue];
    if (dict[@"minExpress2HShopeePriceVND"])    cfg.minExpress2HShopeePriceVND    = [dict[@"minExpress2HShopeePriceVND"] integerValue];
    if (dict[@"express2HShopeeNightAutoBlock"]) cfg.express2HShopeeNightAutoBlock = [dict[@"express2HShopeeNightAutoBlock"] boolValue];
    if (dict[@"express2HShopeeNightStartMin"])  cfg.express2HShopeeNightStartMin  = [dict[@"express2HShopeeNightStartMin"] integerValue];
    if (dict[@"express2HShopeeNightEndMin"])    cfg.express2HShopeeNightEndMin    = [dict[@"express2HShopeeNightEndMin"] integerValue];
    if (dict[@"rejectAllFood"])          cfg.rejectAllFood          = [dict[@"rejectAllFood"] boolValue];
    if (dict[@"minFoodPriceVND"])        cfg.minFoodPriceVND        = [dict[@"minFoodPriceVND"] integerValue];
    if (dict[@"foodBlockMallAndBasement"]) cfg.foodBlockMallAndBasement = [dict[@"foodBlockMallAndBasement"] boolValue];
    if (dict[@"foodBlockCrowdedChains"])   cfg.foodBlockCrowdedChains   = [dict[@"foodBlockCrowdedChains"] boolValue];
    if (dict[@"foodMaxMerchantOrders"])    cfg.foodMaxMerchantOrders    = [dict[@"foodMaxMerchantOrders"] integerValue];
    if ([dict[@"foodMallKeywords"] isKindOfClass:[NSString class]]) {
        NSString *savedMall = dict[@"foodMallKeywords"];
        NSString *v47DefaultMall = @"vincom, aeon, lotte mall, lotte center, lotte mart, royal city, times city, park hill, big c, bigc, go! thang long, tops market, mega market, the garden, indochina, iph, the loop, keangnam, landmark 72, tasco mall, savico, artemis, discovery complex, trang tien plaza, ho guom plaza, mac plaza, machinco, mipec, the zei, tnr tower, sun plaza, cho dong xuan, trung tam thuong mai, tttm, tang ham, ham b1, ham b2, ham b3, gian hang, kiosk, food court, goods court, tang l1, tang l2, tang l3, tang l4, tang l5, 72a nguyen trai, 458 minh khai, 191 ba trieu, 54a nguyen chi thanh, 119 tran duy hung, 222 tran duy hung, 272 vo chi cong, 54 lieu giai, 241 xuan thuy, 27 co linh, 302 cau giay";
        cfg.foodMallKeywords = [savedMall isEqualToString:v47DefaultMall] ? kDefaultFoodMallKeywords : savedMall;
    }
    if ([dict[@"foodChainKeywords"] isKindOfClass:[NSString class]]) {
        NSString *savedChain = dict[@"foodChainKeywords"];
        NSString *v47DefaultChain = @"phe la, katinat, ca phe muoi chu long, phuc long, koi the, the alley, gong cha, chagee, starbucks, lotteria, kfc, jollibee, mcdonald, popeyes, texas chicken, burger king, pizza 4p, pizza hut, domino, al fresco, com tho anh nguyen, com suon cay himc, bami king, haidilao, dookki, manwah, gogi house, kichi kichi, marukame";
        cfg.foodChainKeywords = [savedChain isEqualToString:v47DefaultChain] ? kDefaultFoodChainKeywords : savedChain;
    }
    if (dict[@"foodAcceptLongDistance"])     cfg.foodAcceptLongDistance     = [dict[@"foodAcceptLongDistance"] boolValue];
    LOAD_FINITE_DBL(@"minFoodDistanceKm", minFoodDistanceKm, 3.0);
    if (dict[@"arGuardEnabled"])             cfg.arGuardEnabled             = [dict[@"arGuardEnabled"] boolValue];
    if (dict[@"arEnterPct"])                 cfg.arEnterPct                 = [dict[@"arEnterPct"] integerValue];
    if (dict[@"arExitPct"])                  cfg.arExitPct                  = [dict[@"arExitPct"] integerValue];
    if (dict[@"arCriticalPct"])              cfg.arCriticalPct              = [dict[@"arCriticalPct"] integerValue];
    LOAD_FINITE_DBL(@"arRecoveryMaxBikeKm", arRecoveryMaxBikeKm, 6.0);
    if (dict[@"arAntiStreakOfflineEnabled"]) cfg.arAntiStreakOfflineEnabled = [dict[@"arAntiStreakOfflineEnabled"] boolValue];
    if (dict[@"arAntiStreakPauseSec"])       cfg.arAntiStreakPauseSec       = [dict[@"arAntiStreakPauseSec"] integerValue];
    if (dict[@"arHardFloor50Protect"])       cfg.arHardFloor50Protect       = [dict[@"arHardFloor50Protect"] boolValue];
    if (dict[@"arAutoResetDaily"])           cfg.arAutoResetDaily           = [dict[@"arAutoResetDaily"] boolValue];
    if (dict[@"smartCoolMode"])              cfg.smartCoolMode              = [dict[@"smartCoolMode"] boolValue];
    if (dict[@"statusPillHUDEnabled"])   cfg.statusPillHUDEnabled   = [dict[@"statusPillHUDEnabled"] boolValue];
    if (dict[@"tapVerifyRetries"])       cfg.tapVerifyRetries       = [dict[@"tapVerifyRetries"] integerValue];
    if (dict[@"hapticEnabled"])          cfg.hapticEnabled          = [dict[@"hapticEnabled"] boolValue];
    if (dict[@"dryRunMode"])             cfg.dryRunMode             = [dict[@"dryRunMode"] boolValue];

    if (dict[@"pauseAfterRejectFood"])   cfg.pauseAfterRejectFood   = [dict[@"pauseAfterRejectFood"] boolValue];
    if (dict[@"pauseDurationSec"])       cfg.pauseDurationSec       = [dict[@"pauseDurationSec"] integerValue];
    if (dict[@"autoKillAndRelaunchApp"]) cfg.autoKillAndRelaunchApp = [dict[@"autoKillAndRelaunchApp"] boolValue];
    if (dict[@"relaunchLeadSec"])        cfg.relaunchLeadSec        = [dict[@"relaunchLeadSec"] integerValue];
    if ([dict[@"driverAppBundleID"] isKindOfClass:[NSString class]])    cfg.driverAppBundleID    = dict[@"driverAppBundleID"];
    if ([dict[@"driverAppExecName"] isKindOfClass:[NSString class]])    cfg.driverAppExecName    = dict[@"driverAppExecName"];
    if ([dict[@"driverAppDisplayName"] isKindOfClass:[NSString class]]) cfg.driverAppDisplayName = dict[@"driverAppDisplayName"];

    if (dict[@"mapRelayEnabled"])        cfg.mapRelayEnabled        = [dict[@"mapRelayEnabled"] boolValue];
    if ([dict[@"mapRelayTopic"] isKindOfClass:[NSString class]]) {
        cfg.mapRelayTopic = sanitizeMapRelayTopic(dict[@"mapRelayTopic"]);
    }
    if ([dict[@"mapRelayBarkKey"] isKindOfClass:[NSString class]]) {
        cfg.mapRelayBarkKey = sanitizeBarkKeyOrURL(dict[@"mapRelayBarkKey"]);
    }
    if (dict[@"mapRelayReturnToDriver"]) cfg.mapRelayReturnToDriver = [dict[@"mapRelayReturnToDriver"] boolValue];
    if (dict[@"autoRelayPhoneToBark"])   cfg.autoRelayPhoneToBark   = [dict[@"autoRelayPhoneToBark"] boolValue];

    if (dict[@"telegramLogEnabled"])        cfg.telegramLogEnabled        = [dict[@"telegramLogEnabled"] boolValue];
    if ([dict[@"telegramBotToken"] isKindOfClass:[NSString class]]) {
        cfg.telegramBotToken = [dict[@"telegramBotToken"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if ([dict[@"telegramChatId"] isKindOfClass:[NSString class]]) {
        cfg.telegramChatId = [dict[@"telegramChatId"] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if (dict[@"telegramLogMode"]) {
        NSInteger tm = [dict[@"telegramLogMode"] integerValue];
        cfg.telegramLogMode = (tm == 0) ? 0 : 1;
    }
    if (dict[@"telegramAutoSendDailyFile"]) cfg.telegramAutoSendDailyFile = [dict[@"telegramAutoSendDailyFile"] boolValue];

    BOOL generatedNewTopic = NO;
    if (cfg.mapRelayTopic.length < 4) {
        cfg.mapRelayTopic = generateRandomMapRelayTopic();
        generatedNewTopic = YES;
    }

    if (dict[@"coordMode"])              cfg.coordMode              = (CoordMode)[dict[@"coordMode"] integerValue];
    LOAD_FINITE_DBL(@"closeXRatio",    closeXRatio,    0.903);
    LOAD_FINITE_DBL(@"closeOffsetX",   closeOffsetX,   0.0);
    LOAD_FINITE_DBL(@"closeOffsetY",   closeOffsetY,   0.0);
    LOAD_FINITE_DBL(@"acceptOffsetX",  acceptOffsetX,  0.0);
    LOAD_FINITE_DBL(@"acceptOffsetY",  acceptOffsetY,  0.0);
    LOAD_FINITE_DBL(@"onlineOffsetX",  onlineOffsetX,  0.0);
    LOAD_FINITE_DBL(@"onlineOffsetY",  onlineOffsetY,  0.0);

    LOAD_FINITE_DBL(@"manualCloseX",   manualCloseX,   339.0);
    LOAD_FINITE_DBL(@"manualCloseY",   manualCloseY,   52.0);
    LOAD_FINITE_DBL(@"manualAcceptX",  manualAcceptX,  187.0);
    LOAD_FINITE_DBL(@"manualAcceptY",  manualAcceptY,  640.0);
    LOAD_FINITE_DBL(@"manualOfflineX", manualOfflineX, 40.0);
    LOAD_FINITE_DBL(@"manualOfflineY", manualOfflineY, 455.0);
    LOAD_FINITE_DBL(@"manualOnlineX",  manualOnlineX,  187.0);
    LOAD_FINITE_DBL(@"manualOnlineY",  manualOnlineY,  307.0);

    if (dict[@"scanIntervalMs"])         cfg.scanIntervalMs         = [dict[@"scanIntervalMs"] integerValue];
    if (dict[@"acceptDelayMinMs"])       cfg.acceptDelayMinMs       = [dict[@"acceptDelayMinMs"] integerValue];
    if (dict[@"acceptDelayMaxMs"])       cfg.acceptDelayMaxMs       = [dict[@"acceptDelayMaxMs"] integerValue];
    if (dict[@"rejectDelayMinMs"])       cfg.rejectDelayMinMs       = [dict[@"rejectDelayMinMs"] integerValue];
    if (dict[@"rejectDelayMaxMs"])       cfg.rejectDelayMaxMs       = [dict[@"rejectDelayMaxMs"] integerValue];
    LOAD_FINITE_DBL(@"jitterRadiusPt", jitterRadiusPt, 5.0);
    if (dict[@"holdMinMs"])              cfg.holdMinMs              = [dict[@"holdMinMs"] integerValue];
    if (dict[@"holdMaxMs"])              cfg.holdMaxMs              = [dict[@"holdMaxMs"] integerValue];
    if (dict[@"cooldownMs"])             cfg.cooldownMs             = [dict[@"cooldownMs"] integerValue];

    #undef LOAD_FINITE_DBL

    if (cfg.driverAppBundleID.length == 0 || cfg.driverAppExecName.length == 0) {
        InstalledAppInfo *matched = autoDetectDriverApp();
        if (matched) {
            if (cfg.driverAppBundleID.length == 0)    cfg.driverAppBundleID    = matched.bundleID;
            if (cfg.driverAppExecName.length == 0)    cfg.driverAppExecName    = matched.executableName;
            if (cfg.driverAppDisplayName.length == 0 || [cfg.driverAppDisplayName isEqualToString:@"Tự động dò Xanh SM"]) {
                cfg.driverAppDisplayName = matched.displayName;
            }
        }
    } else if (![cfg.driverAppBundleID isEqualToString:@"vn.gsm.md"]) {
        // Auto-migrate stale legacy bundle ID (e.g. com.gsm.driver.xanhsm / vn.gsm.driver) when GreenSMDriver 3.18.0 (vn.gsm.md) is installed
        InstalledAppInfo *detected = autoDetectDriverApp();
        if (detected && [detected.bundleID isEqualToString:@"vn.gsm.md"]) {
            cfg.driverAppBundleID    = detected.bundleID;
            cfg.driverAppExecName    = detected.executableName;
            cfg.driverAppDisplayName = detected.displayName;
        }
    }

    if (cfg.acceptDelayMaxMs < cfg.acceptDelayMinMs) cfg.acceptDelayMaxMs = cfg.acceptDelayMinMs + 50;
    if (cfg.rejectDelayMaxMs < cfg.rejectDelayMinMs) cfg.rejectDelayMaxMs = cfg.rejectDelayMinMs + 50;
    if (cfg.holdMaxMs < cfg.holdMinMs) cfg.holdMaxMs = cfg.holdMinMs + 15;
    if (cfg.scanIntervalMs < 150) cfg.scanIntervalMs = 150;
    if (cfg.pauseDurationSec < 20) cfg.pauseDurationSec = 20;
    if (cfg.tapVerifyRetries < 0) cfg.tapVerifyRetries = 0;
    if (cfg.tapVerifyRetries > 4) cfg.tapVerifyRetries = 4;
    if (cfg.foodMaxMerchantOrders < 0) cfg.foodMaxMerchantOrders = 0;
    if (cfg.foodMaxMerchantOrders > 200000) cfg.foodMaxMerchantOrders = 200000;
    if (cfg.minFoodDistanceKm < 0.5) cfg.minFoodDistanceKm = 0.5;
    if (cfg.minFoodDistanceKm > 25.0) cfg.minFoodDistanceKm = 25.0;
    if (cfg.minBikePriceVND < 5000) cfg.minBikePriceVND = 5000;
    if (cfg.minBikePriceVND > 1000000) cfg.minBikePriceVND = 1000000;
    if (cfg.expressCloserExemptFareVND < 0) cfg.expressCloserExemptFareVND = 0;
    if (cfg.expressCloserExemptFareVND > 1000000) cfg.expressCloserExemptFareVND = 1000000;
    if (cfg.minExpress2HNormalPriceVND < 5000) cfg.minExpress2HNormalPriceVND = 5000;
    if (cfg.minExpress2HNormalPriceVND > 1000000) cfg.minExpress2HNormalPriceVND = 1000000;
    if (cfg.minExpress2HShopeePriceVND < 5000) cfg.minExpress2HShopeePriceVND = 5000;
    if (cfg.minExpress2HShopeePriceVND > 1000000) cfg.minExpress2HShopeePriceVND = 1000000;
    cfg.express2HShopeeNightStartMin = ((cfg.express2HShopeeNightStartMin % 1440) + 1440) % 1440;
    cfg.express2HShopeeNightEndMin   = ((cfg.express2HShopeeNightEndMin % 1440) + 1440) % 1440;
    if (cfg.arEnterPct < 50) cfg.arEnterPct = 50;
    if (cfg.arEnterPct > 85) cfg.arEnterPct = 85;
    if (cfg.arExitPct < cfg.arEnterPct + 2) cfg.arExitPct = MIN(95, cfg.arEnterPct + 5);
    if (cfg.arExitPct > 95) cfg.arExitPct = 95;
    if (cfg.arCriticalPct < 45) cfg.arCriticalPct = 45;
    if (cfg.arCriticalPct > cfg.arEnterPct) cfg.arCriticalPct = cfg.arEnterPct;
    if (cfg.arRecoveryMaxBikeKm < 0.0) cfg.arRecoveryMaxBikeKm = 0.0;
    if (cfg.arRecoveryMaxBikeKm > 30.0) cfg.arRecoveryMaxBikeKm = 30.0;
    if (cfg.arAntiStreakPauseSec < 20) cfg.arAntiStreakPauseSec = 20;
    if (cfg.arAntiStreakPauseSec > 300) cfg.arAntiStreakPauseSec = 300;

    if (generatedNewTopic && geteuid() != 0) {
        [cfg saveToDiskAndNotify:NO];
    }

    return cfg;
}

- (void)saveToDiskAndNotify:(BOOL)sendNotify {
    NSString *cleanTopic = sanitizeMapRelayTopic(self.mapRelayTopic);
    if (cleanTopic.length < 4) {
        cleanTopic = generateRandomMapRelayTopic();
        self.mapRelayTopic = cleanTopic;
    }
    NSDictionary *dict = @{
        @"masterEnabled":              @(self.masterEnabled),
        @"autoAcceptBike":             @(self.autoAcceptBike),
        @"filterBikeEnabled":          @(self.filterBikeEnabled),
        @"rejectAllBike":              @(self.rejectAllBike),
        @"minBikePriceVND":            @(self.minBikePriceVND),
        @"expressBlockLongChau":       @(self.expressBlockLongChau),
        @"expressBlockedNoteKeywords": self.expressBlockedNoteKeywords ?: kDefaultExpressBlockedNotes,
        @"expressRejectCloserDropoff": @(self.expressRejectCloserDropoff),
        @"expressCloserExemptFareVND": @(self.expressCloserExemptFareVND),
        @"expressCloserApplyToGroup":  @(self.expressCloserApplyToGroup),
        @"filterExpress2HNormalEnabled":  @(self.filterExpress2HNormalEnabled),
        @"rejectAllExpress2HNormal":      @(self.rejectAllExpress2HNormal),
        @"minExpress2HNormalPriceVND":    @(self.minExpress2HNormalPriceVND),
        @"filterExpress2HShopeeEnabled":  @(self.filterExpress2HShopeeEnabled),
        @"rejectAllExpress2HShopee":      @(self.rejectAllExpress2HShopee),
        @"minExpress2HShopeePriceVND":    @(self.minExpress2HShopeePriceVND),
        @"express2HShopeeNightAutoBlock": @(self.express2HShopeeNightAutoBlock),
        @"express2HShopeeNightStartMin":  @(self.express2HShopeeNightStartMin),
        @"express2HShopeeNightEndMin":    @(self.express2HShopeeNightEndMin),
        @"rejectAllFood":              @(self.rejectAllFood),
        @"minFoodPriceVND":          @(self.minFoodPriceVND),
        @"foodBlockMallAndBasement": @(self.foodBlockMallAndBasement),
        @"foodBlockCrowdedChains":   @(self.foodBlockCrowdedChains),
        @"foodMaxMerchantOrders":    @(self.foodMaxMerchantOrders),
        @"foodMallKeywords":         self.foodMallKeywords ?: kDefaultFoodMallKeywords,
        @"foodChainKeywords":        self.foodChainKeywords ?: kDefaultFoodChainKeywords,
        @"foodAcceptLongDistance":     @(self.foodAcceptLongDistance),
        @"minFoodDistanceKm":          @(self.minFoodDistanceKm),
        @"arGuardEnabled":             @(self.arGuardEnabled),
        @"arEnterPct":                 @(self.arEnterPct),
        @"arExitPct":                  @(self.arExitPct),
        @"arCriticalPct":              @(self.arCriticalPct),
        @"arRecoveryMaxBikeKm":        @(self.arRecoveryMaxBikeKm),
        @"arAntiStreakOfflineEnabled": @(self.arAntiStreakOfflineEnabled),
        @"arAntiStreakPauseSec":       @(self.arAntiStreakPauseSec),
        @"arHardFloor50Protect":       @(self.arHardFloor50Protect),
        @"arAutoResetDaily":           @(self.arAutoResetDaily),
        @"smartCoolMode":              @(self.smartCoolMode),
        @"statusPillHUDEnabled":     @(self.statusPillHUDEnabled),
        @"tapVerifyRetries":         @(self.tapVerifyRetries),
        @"hapticEnabled":            @(self.hapticEnabled),
        @"dryRunMode":               @(self.dryRunMode),

        @"pauseAfterRejectFood":     @(self.pauseAfterRejectFood),
        @"pauseDurationSec":         @(self.pauseDurationSec),
        @"autoKillAndRelaunchApp":   @(self.autoKillAndRelaunchApp),
        @"relaunchLeadSec":          @(self.relaunchLeadSec),
        @"driverAppBundleID":        self.driverAppBundleID ?: @"",
        @"driverAppExecName":        self.driverAppExecName ?: @"",
        @"driverAppDisplayName":     self.driverAppDisplayName ?: @"",

        @"mapRelayEnabled":          @(self.mapRelayEnabled),
        @"mapRelayTopic":            cleanTopic,
        @"mapRelayBarkKey":          sanitizeBarkKeyOrURL(self.mapRelayBarkKey) ?: @"",
        @"mapRelayReturnToDriver":   @(self.mapRelayReturnToDriver),
        @"autoRelayPhoneToBark":     @(self.autoRelayPhoneToBark),

        @"telegramLogEnabled":        @(self.telegramLogEnabled),
        @"telegramBotToken":          [(self.telegramBotToken ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]],
        @"telegramChatId":            [(self.telegramChatId ?: @"") stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]],
        @"telegramLogMode":           @(self.telegramLogMode == 0 ? 0 : 1),
        @"telegramAutoSendDailyFile": @(self.telegramAutoSendDailyFile),

        @"coordMode":                @(self.coordMode),
        @"closeXRatio":              @(self.closeXRatio),
        @"closeOffsetX":             @(self.closeOffsetX),
        @"closeOffsetY":             @(self.closeOffsetY),
        @"acceptOffsetX":            @(self.acceptOffsetX),
        @"acceptOffsetY":            @(self.acceptOffsetY),
        @"onlineOffsetX":            @(self.onlineOffsetX),
        @"onlineOffsetY":            @(self.onlineOffsetY),

        @"manualCloseX":             @(self.manualCloseX),
        @"manualCloseY":             @(self.manualCloseY),
        @"manualAcceptX":            @(self.manualAcceptX),
        @"manualAcceptY":            @(self.manualAcceptY),
        @"manualOfflineX":           @(self.manualOfflineX),
        @"manualOfflineY":           @(self.manualOfflineY),
        @"manualOnlineX":            @(self.manualOnlineX),
        @"manualOnlineY":            @(self.manualOnlineY),

        @"scanIntervalMs":           @(self.scanIntervalMs),
        @"acceptDelayMinMs":         @(self.acceptDelayMinMs),
        @"acceptDelayMaxMs":         @(self.acceptDelayMaxMs),
        @"rejectDelayMinMs":         @(self.rejectDelayMinMs),
        @"rejectDelayMaxMs":         @(self.rejectDelayMaxMs),
        @"jitterRadiusPt":           @(self.jitterRadiusPt),
        @"holdMinMs":                @(self.holdMinMs),
        @"holdMaxMs":                @(self.holdMaxMs),
        @"cooldownMs":               @(self.cooldownMs)
    };

    writeDictUnprotectedAtomically(dict, kConfigPlistPath);

    if (sendNotify) {
        notify_post(kNotifyReloadConfig);
        FilterConfig *snapshotCfg = self;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            syncGoogleMapsSchemeInterceptionForConfig(snapshotCfg);
        });
    }
}

@end

#pragma mark - Frontmost App, Screen Lock & Memory Footprint Helpers

static NSString *cachedAutoDetectedDriverBundleID(void) {
    static NSString *sCachedBid = nil;
    static NSTimeInterval sLastDetectUp = 0.0;
    NSTimeInterval nowUp = [NSProcessInfo processInfo].systemUptime;
    if (sCachedBid.length > 0 && (nowUp - sLastDetectUp) < 120.0) {
        return sCachedBid;
    }
    if ((nowUp - sLastDetectUp) < 15.0) {
        return sCachedBid;
    }
    sLastDetectUp = nowUp;
    InstalledAppInfo *det = autoDetectDriverApp();
    if (det && det.bundleID.length > 0) {
        sCachedBid = [det.bundleID copy];
    }
    return sCachedBid;
}

BOOL bundleIDMatchesDriverApp(NSString *bid, FilterConfig *config) {
    if (!bid || bid.length == 0) return NO;
    if (config && config.driverAppBundleID.length > 0) {
        if ([bid isEqualToString:config.driverAppBundleID] ||
            [bid rangeOfString:config.driverAppBundleID options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return YES;
        }
    }
    NSString *autoBid = cachedAutoDetectedDriverBundleID();
    if (autoBid.length > 0 &&
        ([bid isEqualToString:autoBid] ||
         [bid rangeOfString:autoBid options:NSCaseInsensitiveSearch].location != NSNotFound)) {
        return YES;
    }
    NSString *lower = bid.lowercaseString;
    if ([lower containsString:@"gsm"] ||
        [lower containsString:@"xanhsm"] ||
        [lower containsString:@"greensm"] ||
        [lower containsString:@"xanh.sm"] ||
        [lower containsString:@"green.sm"] ||
        [lower containsString:@"bactai"] ||
        [lower containsString:@"sm.driver"] ||
        [lower containsString:@"vinfast"]) {
        return YES;
    }
    if (config && config.dryRunMode && [lower containsString:@"com.apple.mobileslideshow"]) {
        return YES;
    }
    return NO;
}

static BOOL isSystemOverlayIdentifier(NSString *ident) {
    if (!ident || ident.length == 0) return YES;
    NSString *lower = ident.lowercaseString;
    if ([lower isEqualToString:@"com.apple.springboard"] ||
        [lower containsString:@"home-screen"] ||
        [lower containsString:@"homescreen"] ||
        [lower containsString:@"app-switcher"] ||
        [lower containsString:@"spotlight"] ||
        [lower containsString:@"today-view"]) {
        return NO; // Real iOS Home Screen / App Switcher surface (NOT a transparent overlay)
    }
    NSArray<NSString *> *overlays = @[
        @"accessibilityuiserver",
        @"assistivetouch",
        @"inputui",
        @"textinput",
        @"bannerkit",
        @"druid",
        @"posterboard",
        @"systemaperture",
        @"passbookuiservice",
        @"coreauthui",
        @"siri",
        @"status-bar",
        @"statusbar",
        @"control-center",
        @"controlcenter",
        @"cover-sheet",
        @"coversheet",
        @"passcodelock",
        @"screenshotservices",
        @"pip",
        @"universalcontrol",
        @"carplay",
        @"springboard." // e.g. com.apple.springboard.status-bar
    ];
    for (NSString *ov in overlays) {
        if ([lower containsString:ov]) {
            return YES;
        }
    }
    return NO;
}

static NSString *normalizeSceneIdentifierToBundleID(NSString *raw) {
    if (!raw || raw.length == 0) return nil;
    if ([raw containsString:@"com.google.Maps"]) {
        return @"com.google.Maps";
    }
    NSString *lower = raw.lowercaseString;
    if ([lower isEqualToString:@"com.apple.springboard"] ||
        ([lower hasPrefix:@"com.apple.springboard"] && !isSystemOverlayIdentifier(raw)) ||
        [lower isEqualToString:@"home-screen"] ||
        [lower isEqualToString:@"homescreen"]) {
        return @"com.apple.springboard";
    }
    NSString *s = raw;
    if ([s hasPrefix:@"sceneID:"]) {
        s = [s substringFromIndex:8];
        NSRange defRange = [s rangeOfString:@"-default" options:NSBackwardsSearch];
        if (defRange.location != NSNotFound) {
            s = [s substringToIndex:defRange.location];
        } else {
            NSRange dashRange = [s rangeOfString:@"-" options:NSBackwardsSearch];
            if (dashRange.location != NSNotFound && dashRange.location > 3) {
                s = [s substringToIndex:dashRange.location];
            }
        }
    }
    return s;
}

static NSRecursiveLock *frontMonitorLock(void) {
    static NSRecursiveLock *sLock = nil;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        sLock = [[NSRecursiveLock alloc] init];
        dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_LAZY);
        dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
    });
    return sLock;
}

static id gLayoutMonitor       = nil;
static id gLatestLayout        = nil;
static NSTimeInterval gLatestLayoutUp = 0.0;
static NSTimeInterval gLastLayoutInitUp = 0.0;
static int gNilLayoutStreak    = 0;

static id gAppStateMonitor     = nil;
static NSTimeInterval gLastBKSInitUp = 0.0;

static void invalidateMonitorSafely(id mon) {
    if (!mon) return;
    SEL invSel = NSSelectorFromString(@"invalidate");
    if ([mon respondsToSelector:invSel]) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(mon, invSel);
        } @catch (NSException *ex) {}
    }
}

static id ensureSharedBKSMonitorLocked(NSTimeInterval nowUp, id __strong *outOldToInvalidate) {
    if (!gAppStateMonitor || (nowUp - gLastBKSInitUp) > 45.0) {
        if (outOldToInvalidate) {
            *outOldToInvalidate = gAppStateMonitor;
        }
        gAppStateMonitor = nil;
        Class bksMonCls = NSClassFromString(@"BKSApplicationStateMonitor");
        if (bksMonCls) {
            gAppStateMonitor = [[bksMonCls alloc] init];
            gLastBKSInitUp = nowUp;
        }
    }
    return gAppStateMonitor;
}

void resetFrontmostAppMonitors(void) {
    // CRITICAL: Never call -[FBSDisplayLayoutMonitor invalidate] while holding frontMonitorLock()!
    // FBSDisplayLayoutMonitor's internal serial queue runs handlerBlock (which acquires frontMonitorLock()),
    // so invalidating inside frontMonitorLock() can cause an AB-BA deadlock during app kill or Camera scene transitions.
    // Clearing cached layout state forces an immediate fresh query on the next tick with zero XPC teardown/deadlock risk!
    NSRecursiveLock *lk = frontMonitorLock();
    [lk lock];
    gLatestLayout    = nil;
    gLatestLayoutUp  = 0.0;
    gNilLayoutStreak = 0;
    [lk unlock];
}

BOOL isDriverAppCurrentlyForeground(FilterConfig *config) {
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, false);

    NSRecursiveLock *lk = frontMonitorLock();
    NSTimeInterval nowUp = [NSProcessInfo processInfo].systemUptime;
    id oldBksToInvalidate = nil;
    BOOL isForeground = NO;

    [lk lock];
    @try {
        id bksMon = ensureSharedBKSMonitorLocked(nowUp, &oldBksToInvalidate);
        SEL appStateSel = NSSelectorFromString(@"applicationStateForApplication:");
        if (bksMon && [bksMon respondsToSelector:appStateSel]) {
            if (config && config.dryRunMode) {
                unsigned int photoSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(
                    bksMon, appStateSel, @"com.apple.mobileslideshow");
                if ((photoSt & 8U) != 0) {
                    isForeground = YES;
                    return YES;
                }
            }

            NSString *effectiveDriverBid = (config && config.driverAppBundleID.length > 0)
                ? config.driverAppBundleID
                : cachedAutoDetectedDriverBundleID();
            if (effectiveDriverBid.length > 0) {
                unsigned int drvSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(
                    bksMon, appStateSel, effectiveDriverBid);
                if ((drvSt & 8U) != 0) {
                    isForeground = YES;
                    return YES;
                }
            }

            for (NSString *knownGsmBid in @[@"vn.gsm.md", @"vn.gsm.driver"]) {
                if (effectiveDriverBid && [effectiveDriverBid isEqualToString:knownGsmBid]) continue;
                unsigned int gsmSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(
                    bksMon, appStateSel, knownGsmBid);
                if ((gsmSt & 8U) != 0) {
                    isForeground = YES;
                    return YES;
                }
            }
        }

        if (gLayoutMonitor) {
            id layout = [gLayoutMonitor valueForKey:@"currentLayout"];
            if (!layout && gLatestLayout && (nowUp - gLatestLayoutUp) <= 1.5) {
                layout = gLatestLayout;
            }
            if (layout) {
                NSArray *elements = [layout valueForKey:@"elements"];
                for (id elem in elements) {
                    NSString *bid   = nil;
                    NSString *ident = nil;
                    @try { bid   = [elem valueForKey:@"bundleIdentifier"]; } @catch (NSException *e) {}
                    @try { ident = [elem valueForKey:@"identifier"]; }       @catch (NSException *e) {}
                    if (bundleIDMatchesDriverApp(bid, config) || bundleIDMatchesDriverApp(ident, config)) {
                        isForeground = YES;
                        return YES;
                    }
                }
            }
        }
    } @catch (NSException *ex) {
    } @finally {
        [lk unlock];
        if (oldBksToInvalidate) {
            invalidateMonitorSafely(oldBksToInvalidate);
        }
    }
    return isForeground;
}

NSString *currentFrontmostAppBundleIDForConfig(FilterConfig *config) {
    // Drain pending XPC / Mach notifications so FrontBoard & BackBoard never stall on a raw C loop
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.001, false);

    NSRecursiveLock *lk = frontMonitorLock();
    NSTimeInterval nowUp = [NSProcessInfo processInfo].systemUptime;
    BOOL mapsInForeground = NO;
    BOOL springBoardInForeground = NO;
    id oldBksToInvalidate = nil;
    id oldLayoutToInvalidate = nil;

    [lk lock];
    @try {
        // 1. Refresh BKSApplicationStateMonitor every 45s (reduces BackBoard XPC load >73% on iPhone 8 A11)
        id bksMon = ensureSharedBKSMonitorLocked(nowUp, &oldBksToInvalidate);

        // Layer B1: Check foreground bitmask (bit 3 == 8 == BKSApplicationStateForeground; can be 8|32 == 40 on iOS 16!)
        SEL appStateSel = NSSelectorFromString(@"applicationStateForApplication:");
        if (bksMon && [bksMon respondsToSelector:appStateSel]) {
            if (config && config.dryRunMode) {
                unsigned int photoSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(
                    bksMon, appStateSel, @"com.apple.mobileslideshow");
                if ((photoSt & 8U) != 0) {
                    return @"com.apple.mobileslideshow";
                }
            }

            NSString *effectiveDriverBid = (config && config.driverAppBundleID.length > 0)
                ? config.driverAppBundleID
                : cachedAutoDetectedDriverBundleID();
            if (effectiveDriverBid.length > 0) {
                unsigned int drvSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(
                    bksMon, appStateSel, effectiveDriverBid);
                if ((drvSt & 8U) != 0) {
                    return effectiveDriverBid;
                }
            }

            // Always directly verify Xanh SM Driver bundle IDs (vn.gsm.md & vn.gsm.driver) in BKSApplicationStateMonitor
            // so even if cachedAutoDetectedDriverBundleID() was nil at boot, foreground Xanh SM is detected in 0.05ms!
            for (NSString *knownGsmBid in @[@"vn.gsm.md", @"vn.gsm.driver"]) {
                if (effectiveDriverBid && [effectiveDriverBid isEqualToString:knownGsmBid]) continue;
                unsigned int gsmSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(
                    bksMon, appStateSel, knownGsmBid);
                if ((gsmSt & 8U) != 0) {
                    return knownGsmBid;
                }
            }

            unsigned int mapsSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(
                bksMon, appStateSel, @"com.google.Maps");
            if ((mapsSt & 8U) != 0) {
                mapsInForeground = YES;
            }

            unsigned int sbSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(
                bksMon, appStateSel, @"com.apple.springboard");
            if ((sbSt & 8U) != 0) {
                springBoardInForeground = YES;
            }
        }

        // 2. Periodically recycle FBSDisplayLayoutMonitor every 90s (invalidate OUTSIDE lock to prevent AB-BA deadlock!)
        if (gLayoutMonitor && (nowUp - gLastLayoutInitUp) > 90.0) {
            oldLayoutToInvalidate = gLayoutMonitor;
            gLayoutMonitor = nil;
        }
        if (!gLayoutMonitor && (nowUp - gLastLayoutInitUp) > 2.0) {
            gLastLayoutInitUp = nowUp;
            Class cfgCls = NSClassFromString(@"FBSDisplayLayoutMonitorConfiguration");
            Class monCls = NSClassFromString(@"FBSDisplayLayoutMonitor");
            SEL cfgSel   = NSSelectorFromString(@"configurationForDefaultMainDisplayMonitor");
            SEL monSel   = NSSelectorFromString(@"monitorWithConfiguration:");

            if (cfgCls && monCls && [cfgCls respondsToSelector:cfgSel] && [monCls respondsToSelector:monSel]) {
                id mCfg = ((id (*)(id, SEL))objc_msgSend)(cfgCls, cfgSel);
                if (mCfg) {
                    SEL prioSel = NSSelectorFromString(@"setNeedsUserInteractivePriority:");
                    if ([mCfg respondsToSelector:prioSel]) {
                        ((void (*)(id, SEL, BOOL))objc_msgSend)(mCfg, prioSel, YES);
                    }
                    SEL handlerSel = NSSelectorFromString(@"setTransitionHandler:");
                    if ([mCfg respondsToSelector:handlerSel]) {
                        void (^handlerBlock)(id, id) = ^(id mon, id layout) {
                            if (layout) {
                                NSRecursiveLock *hlk = frontMonitorLock();
                                [hlk lock];
                                gLatestLayout   = layout;
                                gLatestLayoutUp = [NSProcessInfo processInfo].systemUptime;
                                [hlk unlock];
                            }
                        };
                        ((void (*)(id, SEL, id))objc_msgSend)(mCfg, handlerSel, handlerBlock);
                    }
                    gLayoutMonitor = ((id (*)(id, SEL, id))objc_msgSend)(monCls, monSel, mCfg);
                }
            }
        }

        // Layer A: Inspect visible display scenes (both bundleIdentifier and sceneID:<bundleID>, ignoring AssistiveTouch/InputUI overlays)
        if (gLayoutMonitor) {
            id layout = [gLayoutMonitor valueForKey:@"currentLayout"];
            if (!layout && gLatestLayout && (nowUp - gLatestLayoutUp) <= 2.5) {
                layout = gLatestLayout;
            }

            if (!layout) {
                gNilLayoutStreak++;
                if (gNilLayoutStreak >= 3) {
                    if (!oldLayoutToInvalidate) {
                        oldLayoutToInvalidate = gLayoutMonitor;
                    }
                    gLayoutMonitor = nil;
                    gNilLayoutStreak = 0;
                }
            } else {
                gNilLayoutStreak = 0;
                NSArray *elements = [layout valueForKey:@"elements"];
                NSString *topAppBundle = nil;
                NSInteger topLevel = NSIntegerMin;

                for (id elem in elements) {
                    NSString *bid   = nil;
                    NSString *ident = nil;
                    @try { bid   = [elem valueForKey:@"bundleIdentifier"]; } @catch (NSException *e) {}
                    @try { ident = [elem valueForKey:@"identifier"]; }       @catch (NSException *e) {}

                    // Priority 1: If Xanh SM (or Photos in Dry-Run) is visible in ANY scene, return it immediately!
                    if (bundleIDMatchesDriverApp(bid, config)) {
                        return bid;
                    }
                    if (bundleIDMatchesDriverApp(ident, config)) {
                        NSString *eff = (config && config.driverAppBundleID.length > 0)
                            ? config.driverAppBundleID
                            : cachedAutoDetectedDriverBundleID();
                        return eff.length > 0 ? eff : @"vn.gsm.md";
                    }

                    if (ident.length > 0 && isSystemOverlayIdentifier(ident)) {
                        continue;
                    }
                    NSString *cand = (bid.length > 0) ? bid : normalizeSceneIdentifierToBundleID(ident);
                    if (!cand || cand.length == 0) continue;
                    if (isSystemOverlayIdentifier(cand)) {
                        continue;
                    }

                    NSNumber *lvlNum = nil;
                    @try { lvlNum = [elem valueForKey:@"level"]; } @catch (NSException *e) {}
                    NSInteger lvl = lvlNum ? [lvlNum integerValue] : 0;
                    if (lvl >= topLevel) {
                        topLevel = lvl;
                        topAppBundle = cand;
                    }
                }

                if (topAppBundle.length > 0) {
                    return topAppBundle;
                }
                // If layout is valid (elements != nil) and there are 0 non-overlay app scenes while neither Xanh SM nor Maps has bit 8,
                // the phone is sitting on the iOS Home Screen (SpringBoard)!
                if (elements != nil && !mapsInForeground) {
                    return @"com.apple.springboard";
                }
            }
        }
    } @catch (NSException *ex) {
    } @finally {
        [lk unlock];
        if (oldBksToInvalidate) {
            invalidateMonitorSafely(oldBksToInvalidate);
        }
        if (oldLayoutToInvalidate) {
            invalidateMonitorSafely(oldLayoutToInvalidate);
        }
    }

    if (mapsInForeground) {
        return @"com.google.Maps";
    }
    if (springBoardInForeground) {
        return @"com.apple.springboard";
    }

    // Fail-open (nil -> canScan = YES) if neither monitor identified a foreign app
    return nil;
}

BOOL isDeviceScreenLocked(void) {
    static int sLockToken = -1;
    static dispatch_once_t sLockOnce;
    dispatch_once(&sLockOnce, ^{
        notify_register_check("com.apple.springboard.lockstate", &sLockToken);
    });
    if (sLockToken == -1) return NO;
    uint64_t state64 = 0;
    if (notify_get_state(sLockToken, &state64) == NOTIFY_STATUS_OK) {
        return (state64 != 0);
    }
    return NO;
}

BOOL isLowRAMDevice(void) {
    static BOOL sIsLow = NO;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        unsigned long long mem = [NSProcessInfo processInfo].physicalMemory;
        // iPhone 8 / SE2 / X <= 2.75 GB RAM -> aggressive proactive RAM trim & safe Jetsam priority
        sIsLow = (mem > 0 && mem <= (2800ULL * 1024ULL * 1024ULL));
    });
    return sIsLow;
}

uint64_t currentProcessFootprintMB(void) {
    task_vm_info_data_t vmInfo;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vmInfo, &count);
    if (kr == KERN_SUCCESS) {
        return (uint64_t)(vmInfo.phys_footprint / (1024ULL * 1024ULL));
    }
    return 0;
}

#pragma mark - LaunchServices App Discovery, Kill & Relaunch

NSArray<InstalledAppInfo *> *listInstalledUserApps(void) {
    NSMutableArray<InstalledAppInfo *> *result = [NSMutableArray array];
    Class wsCls = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsCls) return result;

    NSArray *proxies = nil;
    @try {
        SEL defSel = NSSelectorFromString(@"defaultWorkspace");
        if (![wsCls respondsToSelector:defSel]) return result;
        id workspace = ((id (*)(id, SEL))objc_msgSend)(wsCls, defSel);
        if (!workspace) return result;

        SEL allSel = NSSelectorFromString(@"allInstalledApplications");
        if (![workspace respondsToSelector:allSel]) return result;
        id rawProxies = ((id (*)(id, SEL))objc_msgSend)(workspace, allSel);
        if ([rawProxies isKindOfClass:[NSArray class]]) {
            proxies = (NSArray *)rawProxies;
        }
    } @catch (NSException *ex) {
        return result;
    }
    if (!proxies) return result;

    for (id proxy in proxies) {
        @try {
            id rawType = [proxy valueForKey:@"applicationType"];
            NSString *appType = [rawType isKindOfClass:[NSString class]] ? (NSString *)rawType : nil;
            if (appType && ![appType isEqualToString:@"User"]) continue;

            id rawBid = [proxy valueForKey:@"applicationIdentifier"];
            if (![rawBid isKindOfClass:[NSString class]]) continue;
            NSString *bid = (NSString *)rawBid;
            if (bid.length == 0 || [bid isEqualToString:kAppBundleID] || [bid hasPrefix:@"com.apple."]) continue;

            NSString *name = nil;
            SEL locSel = NSSelectorFromString(@"localizedName");
            if ([proxy respondsToSelector:locSel]) {
                id rawLoc = ((id (*)(id, SEL))objc_msgSend)(proxy, locSel);
                if ([rawLoc isKindOfClass:[NSString class]]) name = (NSString *)rawLoc;
            }
            if (!name || name.length == 0) {
                id rawItemName = [proxy valueForKey:@"itemName"];
                name = ([rawItemName isKindOfClass:[NSString class]] && [(NSString *)rawItemName length] > 0)
                    ? (NSString *)rawItemName
                    : bid;
            }

            id rawExec = [proxy valueForKey:@"bundleExecutable"];
            NSString *exec = [rawExec isKindOfClass:[NSString class]] ? (NSString *)rawExec : @"";

            InstalledAppInfo *info = [[InstalledAppInfo alloc] init];
            info.bundleID       = bid;
            info.displayName    = name;
            info.executableName = exec;
            [result addObject:info];
        } @catch (NSException *ex) {}
    }

    [result sortUsingComparator:^NSComparisonResult(InstalledAppInfo *a, InstalledAppInfo *b) {
        NSString *na = a.displayName ?: a.bundleID ?: @"";
        NSString *nb = b.displayName ?: b.bundleID ?: @"";
        return [na localizedCaseInsensitiveCompare:nb];
    }];
    return result;
}

InstalledAppInfo *autoDetectDriverApp(void) {
    static InstalledAppInfo *sCachedDriverApp = nil;
    static double sLastDetectEpoch = 0.0;
    double now = [[NSDate date] timeIntervalSince1970];
    @synchronized ([InstalledAppInfo class]) {
        if (sCachedDriverApp && sLastDetectEpoch > 0.0 && fabs(now - sLastDetectEpoch) < 45.0) {
            return sCachedDriverApp;
        }
    }

    NSArray<InstalledAppInfo *> *apps = listInstalledUserApps();
    InstalledAppInfo *found = nil;

    // Pass 1: Exact Bundle ID match for GreenSMDriver 3.18.0 (vn.gsm.md) & legacy GSM driver bundles
    for (InstalledAppInfo *app in apps) {
        NSString *normBid = app.bundleID.lowercaseString;
        if ([normBid isEqualToString:@"vn.gsm.md"] ||
            [normBid isEqualToString:@"vn.gsm.driver"] ||
            [normBid hasPrefix:@"vn.gsm."] ||
            [normBid containsString:@"gsm.driver"] ||
            [normBid containsString:@"xanhsm.driver"]) {
            found = app;
            break;
        }
    }

    // Pass 2: Display Name / Secondary Bundle ID match ("Tài xế Green SM", "Green SM Driver", "Xanh SM Bác Tài")
    if (!found) {
        for (InstalledAppInfo *app in apps) {
            NSString *normName = NormalizeVNText(app.displayName);
            NSString *normBid  = app.bundleID.lowercaseString;
            if ([normName containsString:@"green sm"] ||
                [normName containsString:@"greensm"] ||
                [normName containsString:@"xanh sm"] ||
                [normName containsString:@"bac tai"] ||
                ([normName containsString:@"xanh"] && ([normName containsString:@"tai"] || [normName containsString:@"driver"] || [normName containsString:@"platform"])) ||
                ([normName containsString:@"green"] && ([normName containsString:@"tai"] || [normName containsString:@"driver"])) ||
                [normBid containsString:@"xanhsm"] ||
                [normBid containsString:@"greensm"]) {
                found = app;
                break;
            }
        }
    }

    // Pass 3: Direct <0.3ms filesystem scan of /var/containers/Bundle/Application/*/Driver.app/Info.plist (works as root/daemon even if lsd is busy)
    if (!found) {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *appsRoot = @"/var/containers/Bundle/Application";
        NSArray<NSString *> *uuids = [fm contentsOfDirectoryAtPath:appsRoot error:nil];
        for (NSString *u in uuids) {
            NSString *uuidDir = [appsRoot stringByAppendingPathComponent:u];
            NSString *driverPlist = [uuidDir stringByAppendingPathComponent:@"Driver.app/Info.plist"];
            if ([fm fileExistsAtPath:driverPlist]) {
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:driverPlist];
                NSString *bid = [info[@"CFBundleIdentifier"] isKindOfClass:[NSString class]] ? info[@"CFBundleIdentifier"] : @"";
                if ([bid.lowercaseString hasPrefix:@"vn.gsm"] || [bid.lowercaseString containsString:@"xanhsm"]) {
                    InstalledAppInfo *fsApp = [[InstalledAppInfo alloc] init];
                    fsApp.bundleID       = bid;
                    fsApp.executableName = [info[@"CFBundleExecutable"] isKindOfClass:[NSString class]] ? info[@"CFBundleExecutable"] : @"Driver";
                    fsApp.displayName    = @"Tài xế Green SM";
                    found = fsApp;
                    break;
                }
            }
        }
    }

    @synchronized ([InstalledAppInfo class]) {
        sCachedDriverApp = found;
        sLastDetectEpoch = [[NSDate date] timeIntervalSince1970];
    }
    return found;
}

static BOOL isUserAppPidAlive(pid_t pid) {
    if (pid <= 1) return NO;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, (int)pid };
    struct kinfo_proc info;
    size_t len = sizeof(info);
    memset(&info, 0, sizeof(info));
    if (sysctl(mib, 4, &info, &len, NULL, 0) == 0 && len > 0 && info.kp_proc.p_pid == pid) {
        return (info.kp_proc.p_stat != SZOMB);
    }
    return (kill(pid, 0) == 0 || errno == EPERM);
}

static NSArray<NSNumber *> *findRunningAppPIDs(NSString *bundleID, NSString *execName) {
    NSMutableSet<NSNumber *> *pidSet = [NSMutableSet set];
    pid_t selfPid = getpid();

    // Source 1: Exact PID from shared BackBoardServices applicationInfoForApplication: (zero per-call XPC monitor churn!)
    if (bundleID.length > 0) {
        void *bks = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
        NSRecursiveLock *lk = frontMonitorLock();
        NSTimeInterval nowUp = [NSProcessInfo processInfo].systemUptime;
        id oldBksToInvalidate = nil;
        [lk lock];
        @try {
            id mon = ensureSharedBKSMonitorLocked(nowUp, &oldBksToInvalidate);
            SEL infoSel = NSSelectorFromString(@"applicationInfoForApplication:");
            if (mon && [mon respondsToSelector:infoSel]) {
                NSDictionary *info = ((NSDictionary * (*)(id, SEL, NSString *))objc_msgSend)(mon, infoSel, bundleID);
                if ([info isKindOfClass:[NSDictionary class]]) {
                    NSNumber *pidNum = info[@"SBApplicationStateProcessIDKey"] ?: info[@"BKSApplicationStateProcessIDKey"];
                    if (!pidNum && bks) {
                        NSString * const *symKey = (NSString * const *)dlsym(bks, "BKSApplicationStateProcessIDKey");
                        if (symKey && *symKey) {
                            pidNum = info[*symKey];
                        }
                    }
                    if ([pidNum respondsToSelector:@selector(intValue)]) {
                        pid_t p = (pid_t)[pidNum intValue];
                        if (p > 1 && p != selfPid && isUserAppPidAlive(p)) {
                            [pidSet addObject:@(p)];
                        }
                    }
                }
            }
        } @catch (NSException *ex) {
        } @finally {
            [lk unlock];
            if (oldBksToInvalidate) {
                invalidateMonitorSafely(oldBksToInvalidate);
            }
        }
    }

    // Source 2: Kernel process table match against executableName (p_comm holds up to MAXCOMLEN=16 chars)
    if (execName.length > 0) {
        const char *execCStr = [execName UTF8String];
        size_t cmpLen = strlen(execCStr);
        if (cmpLen > 16) cmpLen = 16;

        if (cmpLen > 0 &&
            strncmp(execCStr, "pind", 4) != 0 &&
            strncmp(execCStr, "PinNhietDo", 10) != 0 &&
            strncmp(execCStr, "BanMapXanh", 10) != 0 &&
            strncmp(execCStr, "SpringBoard", 11) != 0) {
            int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
            size_t size = 0;
            if (sysctl(mib, 4, NULL, &size, NULL, 0) == 0 && size > 0) {
                size_t allocSize = size + (size / 4);
                struct kinfo_proc *procs = (struct kinfo_proc *)malloc(allocSize);
                if (procs) {
                    if (sysctl(mib, 4, procs, &allocSize, NULL, 0) == 0) {
                        size_t count = allocSize / sizeof(struct kinfo_proc);
                        for (size_t i = 0; i < count; i++) {
                            pid_t p = procs[i].kp_proc.p_pid;
                            if (p <= 1 || p == selfPid || procs[i].kp_proc.p_stat == SZOMB) continue;
                            if (strncmp(procs[i].kp_proc.p_comm, execCStr, cmpLen) == 0) {
                                [pidSet addObject:@(p)];
                            }
                        }
                    }
                    free(procs);
                }
            }
        }
    }

    return [pidSet allObjects];
}

static NSString *canonicalizedPathString(NSString *rawPath) {
    if (!rawPath || rawPath.length == 0) return nil;
    char resolved[PATH_MAX];
    const char *cStr = [rawPath fileSystemRepresentation];
    if (cStr && realpath(cStr, resolved) != NULL) {
        return [NSString stringWithUTF8String:resolved];
    }
    return rawPath;
}

NSString *resolveLiveAppPindBinaryPath(void) {
    static NSString *sCachedPind = nil;
    static double sLastPindCheckEpoch = 0.0;
    double now = [[NSDate date] timeIntervalSince1970];

    @synchronized ([InstalledAppInfo class]) {
        if (sCachedPind.length > 0 &&
            (now - sLastPindCheckEpoch) < 25.0 &&
            access([sCachedPind fileSystemRepresentation], X_OK) == 0) {
            return sCachedPind;
        }
    }

    NSFileManager *fm = [NSFileManager defaultManager];

    // Priority 1: Current process mainBundle (0ms, zero XPC to lsd)
    NSString *candBundle = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"pind"];
    if (candBundle.length > 0 && access([candBundle fileSystemRepresentation], X_OK) == 0) {
        NSString *res = canonicalizedPathString(candBundle);
        @synchronized ([InstalledAppInfo class]) {
            sCachedPind = res;
            sLastPindCheckEpoch = now;
        }
        return res;
    }

    // Priority 2: Direct filesystem scan of /var/containers/Bundle/Application/*/<App>.app/pind (<0.2ms, zero XPC to lsd!)
    NSString *appsRoot = @"/var/containers/Bundle/Application";
    NSArray<NSString *> *uuids = [fm contentsOfDirectoryAtPath:appsRoot error:nil];
    NSString *newestPind = nil;
    time_t newestMtime = 0;
    NSString *relTarget = [kAppBundleFolderName stringByAppendingPathComponent:@"pind"];
    for (NSString *u in uuids) {
        NSString *cand = [[appsRoot stringByAppendingPathComponent:u] stringByAppendingPathComponent:relTarget];
        struct stat st;
        if (stat([cand fileSystemRepresentation], &st) == 0 && S_ISREG(st.st_mode)) {
            if (!newestPind || st.st_mtime >= newestMtime) {
                newestMtime = st.st_mtime;
                newestPind  = cand;
            }
        }
    }
    if (newestPind) {
        NSString *res = canonicalizedPathString(newestPind);
        @synchronized ([InstalledAppInfo class]) {
            sCachedPind = res;
            sLastPindCheckEpoch = now;
        }
        return res;
    }

    // Priority 3: Live LaunchServices bundle lookup fallback
    Class proxyCls = NSClassFromString(@"LSApplicationProxy");
    if (proxyCls) {
        @try {
            SEL prxSel = NSSelectorFromString(@"applicationProxyForIdentifier:");
            if ([proxyCls respondsToSelector:prxSel]) {
                id proxy = ((id (*)(id, SEL, NSString *))objc_msgSend)(proxyCls, prxSel, kAppBundleID);
                NSURL *bUrl = proxy ? [proxy valueForKey:@"bundleURL"] : nil;
                NSString *bPath = [bUrl isKindOfClass:[NSURL class]] ? bUrl.path : nil;
                if (bPath.length > 0) {
                    NSString *cand = [bPath stringByAppendingPathComponent:@"pind"];
                    if ([fm fileExistsAtPath:cand]) {
                        NSString *res = canonicalizedPathString(cand);
                        @synchronized ([InstalledAppInfo class]) {
                            sCachedPind = res;
                            sLastPindCheckEpoch = now;
                        }
                        return res;
                    }
                }
            }
        } @catch (NSException *ex) {}
    }

    // Priority 4: argv[0] fallback if still present on disk
    NSString *arg0 = [NSProcessInfo processInfo].arguments.firstObject;
    if (arg0.length > 0 && [arg0.lastPathComponent isEqualToString:@"pind"] && [fm fileExistsAtPath:arg0]) {
        return canonicalizedPathString(arg0);
    }
    return nil;
}

static NSString *resolvePindBinaryPath(void) {
    return resolveLiveAppPindBinaryPath();
}

BOOL killAppByBundleIDAndExec(NSString *bundleID, NSString *execName) {
    if (!bundleID || bundleID.length == 0 || !execName || execName.length == 0) {
        InstalledAppInfo *det = nil;
        if (bundleID.length > 0) {
            for (InstalledAppInfo *app in listInstalledUserApps()) {
                if ([app.bundleID isEqualToString:bundleID]) {
                    det = app;
                    break;
                }
            }
        }
        if (!det) det = autoDetectDriverApp();
        if (det) {
            if (!bundleID || bundleID.length == 0) bundleID = det.bundleID;
            if (!execName || execName.length == 0) execName = det.executableName;
        }
    }
    if (!bundleID || bundleID.length == 0) return NO;

    NSArray<NSNumber *> *initialPIDs = findRunningAppPIDs(bundleID, execName);

    // Layer 1: Modern FrontBoardServices FBSSystemService termination (cleans scene & app switcher state)
    dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_LAZY);
    Class fbsSysCls = NSClassFromString(@"FBSSystemService");
    if (fbsSysCls) {
        @try {
            SEL sharedSel = NSSelectorFromString(@"sharedService");
            SEL termSel   = NSSelectorFromString(@"terminateApplication:forReason:andReport:withDescription:");
            if ([fbsSysCls respondsToSelector:sharedSel]) {
                id sysSvc = ((id (*)(id, SEL))objc_msgSend)(fbsSysCls, sharedSel);
                if (sysSvc && [sysSvc respondsToSelector:termSel]) {
                    ((void (*)(id, SEL, NSString *, NSInteger, BOOL, NSString *))objc_msgSend)(
                        sysSvc, termSel, bundleID, 5, NO, @"Session refresh");
                }
            }
        } @catch (NSException *ex) {}
    }

    // Layer 2: BackBoardServices BKSTerminateApplicationForReasonAndReportWithDescription
    void *bks = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
    if (bks) {
        BKSTerminateApp_f fnTerm = (BKSTerminateApp_f)dlsym(bks, "BKSTerminateApplicationForReasonAndReportWithDescription");
        if (fnTerm) {
            fnTerm((__bridge CFStringRef)bundleID, 5, false, CFSTR("Session refresh"));
        }
    }

    // Wait up to 350ms to verify whether FrontBoard/BackBoard actually terminated the process
    for (int i = 0; i < 7; i++) {
        usleep(50000);
        NSArray<NSNumber *> *aliveNow = findRunningAppPIDs(bundleID, execName);
        if (aliveNow.count == 0) {
            BOOL anyInitialAlive = NO;
            for (NSNumber *n in initialPIDs) {
                if (isUserAppPidAlive((pid_t)[n intValue])) {
                    anyInitialAlive = YES;
                    break;
                }
            }
            if (!anyInitialAlive) {
                resetFrontmostAppMonitors();
                return YES;
            }
        }
    }

    // Layer 3: Ironclad Kernel SIGTERM -> SIGKILL (+ root fallback) on any surviving PID
    NSMutableSet<NSNumber *> *remaining = [NSMutableSet setWithArray:findRunningAppPIDs(bundleID, execName)];
    for (NSNumber *n in initialPIDs) {
        if (isUserAppPidAlive((pid_t)[n intValue])) {
            [remaining addObject:n];
        }
    }

    NSString *pindBin = resolvePindBinaryPath();
    uid_t savedEuid = geteuid();
    BOOL elevatedToRoot = NO;
    if (savedEuid != 0 && getuid() == 0) {
        if (seteuid(0) == 0) {
            elevatedToRoot = YES;
        }
    }
    for (NSNumber *n in remaining) {
        pid_t targetPid = (pid_t)[n intValue];
        if (targetPid <= 1) continue;

        kill(targetPid, SIGTERM);
        usleep(80000);
        if (isUserAppPidAlive(targetPid)) {
            if (kill(targetPid, SIGKILL) != 0 && errno == EPERM && pindBin) {
                spawnRoot(pindBin, @[@"--kill-pid", [NSString stringWithFormat:@"%d", targetPid]]);
            }
            usleep(80000);
        }
    }
    if (elevatedToRoot) {
        seteuid(savedEuid);
    }

    resetFrontmostAppMonitors();
    NSArray<NSNumber *> *afterKill = findRunningAppPIDs(bundleID, execName);
    return (afterKill.count == 0);
}

static BOOL isAppCurrentlyForeground(NSString *bundleID) {
    if (!bundleID || bundleID.length == 0) return NO;
    NSRecursiveLock *lk = frontMonitorLock();
    NSTimeInterval nowUp = [NSProcessInfo processInfo].systemUptime;
    id oldBksToInvalidate = nil;
    BOOL fg = NO;
    [lk lock];
    @try {
        id mon = ensureSharedBKSMonitorLocked(nowUp, &oldBksToInvalidate);
        SEL stSel = NSSelectorFromString(@"applicationStateForApplication:");
        if (mon && [mon respondsToSelector:stSel]) {
            unsigned int st = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(mon, stSel, bundleID);
            fg = ((st & 8U) != 0);
        }
    } @catch (NSException *ex) {
    } @finally {
        [lk unlock];
        if (oldBksToInvalidate) {
            invalidateMonitorSafely(oldBksToInvalidate);
        }
    }
    return fg;
}

BOOL isDriverAppTrulyFrontmostAndOursBackgrounded(NSString *targetBid) {
    if (!targetBid || targetBid.length == 0) return NO;
    NSRecursiveLock *lk = frontMonitorLock();
    NSTimeInterval nowUp = [NSProcessInfo processInfo].systemUptime;
    id oldBksToInvalidate = nil;
    BOOL ok = NO;
    [lk lock];
    @try {
        id mon = ensureSharedBKSMonitorLocked(nowUp, &oldBksToInvalidate);
        SEL stSel = NSSelectorFromString(@"applicationStateForApplication:");
        if (mon && [mon respondsToSelector:stSel]) {
            unsigned int targetSt = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(mon, stSel, targetBid);
            unsigned int ourSt    = ((unsigned int (*)(id, SEL, NSString *))objc_msgSend)(mon, stSel, kAppBundleID);
            // During SpringBoard's 450ms openURL transition from Driver -> PinNhietDo, BOTH apps have bit 8 set.
            // Only consider the bounce-back complete when targetBid is Foreground (bit 8) AND PinNhietDo is NOT Foreground!
            ok = (((targetSt & 8U) != 0) && ((ourSt & 8U) == 0));
        }
    } @catch (NSException *ex) {
    } @finally {
        [lk unlock];
        if (oldBksToInvalidate) {
            invalidateMonitorSafely(oldBksToInvalidate);
        }
    }
    return ok;
}

BOOL launchAppByBundleID(NSString *bundleID) {
    if (!bundleID || bundleID.length == 0) {
        InstalledAppInfo *det = autoDetectDriverApp();
        if (!det) return NO;
        bundleID = det.bundleID;
    }

    BOOL invokedAny = NO;

    // Layer 1: FrontBoardServices FBSOpenApplicationService with explicit foreground activation options
    void *fbs = dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_LAZY);
    Class fbsOpenCls = NSClassFromString(@"FBSOpenApplicationService");
    Class fbsOptCls  = NSClassFromString(@"FBSOpenApplicationOptions");
    if (fbsOpenCls) {
        @try {
            SEL epSel   = NSSelectorFromString(@"serviceWithDefaultShellEndpoint");
            SEL openSel = NSSelectorFromString(@"openApplication:withOptions:completion:");
            SEL optSel  = NSSelectorFromString(@"optionsWithDictionary:");
            if ([fbsOpenCls respondsToSelector:epSel]) {
                id openSvc = ((id (*)(id, SEL))objc_msgSend)(fbsOpenCls, epSel);
                if (openSvc && [openSvc respondsToSelector:openSel]) {
                    NSMutableDictionary *optDict = [NSMutableDictionary dictionary];
                    optDict[@"__ActivateSuspended"]  = @NO;
                    optDict[@"__UnlockDevice"]       = @YES;
                    optDict[@"__PromptUnlockDevice"] = @YES;
                    if (fbs) {
                        NSString * const *kSusp = (NSString * const *)dlsym(fbs, "FBSOpenApplicationOptionKeyActivateSuspended");
                        if (kSusp && *kSusp) optDict[*kSusp] = @NO;
                        NSString * const *kUnlk = (NSString * const *)dlsym(fbs, "FBSOpenApplicationOptionKeyUnlockDevice");
                        if (kUnlk && *kUnlk) optDict[*kUnlk] = @YES;
                        NSString * const *kPrmp = (NSString * const *)dlsym(fbs, "FBSOpenApplicationOptionKeyPromptUnlockDevice");
                        if (kPrmp && *kPrmp) optDict[*kPrmp] = @YES;
                    }
                    id fbsOpts = (fbsOptCls && [fbsOptCls respondsToSelector:optSel])
                        ? ((id (*)(id, SEL, NSDictionary *))objc_msgSend)(fbsOptCls, optSel, optDict)
                        : nil;
                    ((void (*)(id, SEL, NSString *, id, id))objc_msgSend)(openSvc, openSel, bundleID, fbsOpts, nil);
                    invokedAny = YES;
                }
            }
        } @catch (NSException *ex) {}
    }

    usleep(95000);
    if (isDriverAppTrulyFrontmostAndOursBackgrounded(bundleID)) {
        return YES;
    }

    // Layer 2: LSApplicationWorkspace openApplicationWithBundleID:
    Class wsCls = NSClassFromString(@"LSApplicationWorkspace");
    if (wsCls) {
        @try {
            SEL defSel = NSSelectorFromString(@"defaultWorkspace");
            id workspace = ((id (*)(id, SEL))objc_msgSend)(wsCls, defSel);
            SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
            if (workspace && [workspace respondsToSelector:openSel]) {
                if (((BOOL (*)(id, SEL, NSString *))objc_msgSend)(workspace, openSel, bundleID)) {
                    invokedAny = YES;
                }
            }
        } @catch (NSException *ex) {}
    }

    usleep(95000);
    if (isDriverAppTrulyFrontmostAndOursBackgrounded(bundleID)) {
        return YES;
    }

    // Layer 3: SpringBoardServices fallback
    void *sbs = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    if (sbs) {
        SBSLaunchApp_f fnLaunch = (SBSLaunchApp_f)dlsym(sbs, "SBSLaunchApplicationWithIdentifier");
        if (fnLaunch) {
            if (fnLaunch((__bridge CFStringRef)bundleID, false) == 0) {
                invokedAny = YES;
            }
        }
    }

    return invokedAny || isDriverAppTrulyFrontmostAndOursBackgrounded(bundleID);
}

#pragma mark - TrollStore Root Spawner & Dual-Process Daemon Control

int spawnRoot(NSString *path, NSArray<NSString *> *args) {
    if (!path || path.length == 0) return -1;

    NSMutableArray *fullArgs = [NSMutableArray arrayWithObject:path];
    if (args) [fullArgs addObjectsFromArray:args];

    int argc = (int)fullArgs.count;
    char **argv = calloc(argc + 1, sizeof(char *));
    if (!argv) return -1;
    for (int i = 0; i < argc; i++) {
        argv[i] = strdup([fullArgs[i] UTF8String]);
    }
    argv[argc] = NULL;

    posix_spawn_file_actions_t fileActions;
    posix_spawn_file_actions_init(&fileActions);
    posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO,  "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&fileActions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&fileActions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);

    persona_np_f fnSetPersona = (persona_np_f)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_np");
    persona_id_f fnSetUid     = (persona_id_f)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_uid_np");
    persona_id_f fnSetGid     = (persona_id_f)dlsym(RTLD_DEFAULT, "posix_spawnattr_set_persona_gid_np");

    if (fnSetPersona) fnSetPersona(&attr, 99, POSIX_SPAWN_PERSONA_FLAGS_OVERRIDE);
    if (fnSetUid)     fnSetUid(&attr, 0);
    if (fnSetGid)     fnSetGid(&attr, 0);

    posix_spawnattr_setpgroup(&attr, 0);
    short flags = (short)(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT);
    posix_spawnattr_setflags(&attr, flags);

    pid_t pid = 0;
    uid_t savedEuid = geteuid();
    BOOL elevatedToRoot = NO;
    if (savedEuid != 0 && getuid() == 0) {
        if (seteuid(0) == 0) {
            elevatedToRoot = YES;
        }
    }
    int ret = posix_spawn(&pid, [path fileSystemRepresentation], &fileActions, &attr, argv, environ);
    if (ret != 0) {
        // Fallback without CLOEXEC_DEFAULT in case an older kernel rejects the flag
        posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
        ret = posix_spawn(&pid, [path fileSystemRepresentation], &fileActions, &attr, argv, environ);
    }
    if (elevatedToRoot) {
        seteuid(savedEuid);
    }

    posix_spawn_file_actions_destroy(&fileActions);
    posix_spawnattr_destroy(&attr);
    for (int i = 0; i < argc; i++) free(argv[i]);
    free(argv);

    if (ret == 0 && pid > 0 && args.count > 0) {
        NSString *firstArg = args.firstObject;
        if ([firstArg isEqualToString:@"--daemonize"] ||
            [firstArg isEqualToString:@"--stop"] ||
            [firstArg isEqualToString:@"--kill-pid"] ||
            [firstArg isEqualToString:@"--restore-gmaps"] ||
            [firstArg isEqualToString:@"--sync-gmaps-scheme"]) {
            int maxWaitTicks = ([firstArg isEqualToString:@"--stop"] ||
                                [firstArg isEqualToString:@"--restore-gmaps"] ||
                                [firstArg isEqualToString:@"--sync-gmaps-scheme"]) ? 75 : 25;
            int wstatus = 0;
            for (int w = 0; w < maxWaitTicks; w++) {
                pid_t r = waitpid(pid, &wstatus, WNOHANG);
                if (r == pid || r == -1) break;
                usleep(20000);
            }
        } else {
            pid_t childToReap = pid;
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                int wstatus = 0;
                waitpid(childToReap, &wstatus, 0);
            });
        }
    }

    return (ret == 0) ? (int)pid : -ret;
}

static BOOL isPidAlivePind(pid_t pid) {
    if (pid <= 1) return NO;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, (int)pid };
    struct kinfo_proc info;
    size_t len = sizeof(info);
    memset(&info, 0, sizeof(info));
    if (sysctl(mib, 4, &info, &len, NULL, 0) == 0 && len > 0 && info.kp_proc.p_pid == pid) {
        if (info.kp_proc.p_stat == SZOMB) {
            return NO;
        }
        return (strncmp(info.kp_proc.p_comm, "pind", 4) == 0);
    }
    return (kill(pid, 0) == 0 || errno == EPERM);
}

static pid_t readAlivePidFromFile(NSString *filePath) {
    NSData *data = [NSData dataWithContentsOfFile:filePath options:NSDataReadingUncached error:nil];
    if (!data || data.length == 0) return 0;
    NSString *pidStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!pidStr) return 0;
    pid_t pid = (pid_t)[pidStr intValue];
    if (pid <= 1) return 0;
    if (isPidAlivePind(pid)) {
        return pid;
    }
    return 0;
}

pid_t getRunningDaemonPID(void) {
    return readAlivePidFromFile(kDaemonPidPath);
}

pid_t getRunningWatchdogPID(void) {
    return readAlivePidFromFile(kWatchdogPidPath);
}

static NSRecursiveLock *daemonControlMutex(void) {
    static NSRecursiveLock *sCtlLock = nil;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        sCtlLock = [[NSRecursiveLock alloc] init];
    });
    return sCtlLock;
}

static int acquireCrossProcessCtlLock(void) {
    int openFlags = O_CREAT | O_RDWR;
#ifdef O_CLOEXEC
    openFlags |= O_CLOEXEC;
#endif
    int fd = open(kDaemonControlLockPath, openFlags, 0666);
    if (fd >= 0) {
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        fcntl(fd, F_SETPROTECTIONCLASS, PROTECTION_CLASS_D);
        if (geteuid() == 0) {
            chown(kDaemonControlLockPath, 501, 501);
        }
        chmod(kDaemonControlLockPath, 0666);

        BOOL locked = NO;
        for (int i = 0; i < 24; i++) {
            if (flock(fd, LOCK_EX | LOCK_NB) == 0) {
                locked = YES;
                break;
            }
            usleep(50000);
        }
        if (!locked) {
            // Break stale lock held by any hung/orphaned descriptor so control never deadlocks!
            close(fd);
            unlink(kDaemonControlLockPath);
            fd = open(kDaemonControlLockPath, openFlags, 0666);
            if (fd >= 0) {
                fcntl(fd, F_SETFD, FD_CLOEXEC);
                fcntl(fd, F_SETPROTECTIONCLASS, PROTECTION_CLASS_D);
                chmod(kDaemonControlLockPath, 0666);
                flock(fd, LOCK_EX | LOCK_NB);
            }
        }
    }
    return fd;
}

static void releaseCrossProcessCtlLock(int fd) {
    if (fd >= 0) {
        flock(fd, LOCK_UN);
        close(fd);
    }
}

static void stopFilterDaemonUnlocked(void) {
    notify_post(kNotifyStopDaemon);
    usleep(120000);

    // Clear stale Food Pause & Heartbeat so next start begins scanning immediately at 0ms!
    RuntimeDaemonState *st = [RuntimeDaemonState loadState];
    if (st.pauseEndEpoch > 0.0 || st.workerHeartbeatEpoch > 0.0) {
        st.pauseEndEpoch        = 0.0;
        st.workerHeartbeatEpoch = 0.0;
        st.phaseDescription     = @"Đang trực tuyến / Canh đơn";
        [st saveStateAndNotify:NO];
    }

    // Execute --stop as uid=0 via spawnRoot so root Watchdog & Worker are guaranteed terminated cleanly
    NSString *daemonPath = resolvePindBinaryPath();
    if (daemonPath.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:daemonPath]) {
        chmod([daemonPath fileSystemRepresentation], 0755);
        spawnRoot(daemonPath, @[@"--stop"]);
        usleep(100000);
    } else {
        pid_t wdPid = getRunningWatchdogPID();
        if (wdPid > 1) kill(wdPid, SIGKILL);
        pid_t wkPid = getRunningDaemonPID();
        if (wkPid > 1) kill(wkPid, SIGKILL);
    }

    unlink([kWatchdogPidPath fileSystemRepresentation]);
    unlink([kDaemonPidPath fileSystemRepresentation]);
}

BOOL startFilterDaemonIfNeeded(void) {
    NSRecursiveLock *mtx = daemonControlMutex();
    [mtx lock];
    int lockFd = acquireCrossProcessCtlLock();
    BOOL finalResult = NO;

    @try {
        upgradeSharedFilesProtectionNone();

        NSString *liveDaemonPath = resolvePindBinaryPath();
        if (!liveDaemonPath || liveDaemonPath.length == 0) {
            liveDaemonPath = canonicalizedPathString([[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"pind"]);
        }

        pid_t existingWatchdog = getRunningWatchdogPID();
        if (existingWatchdog > 0) {
            // Wait up to 1.2s if Watchdog is in the middle of spawning/recycling Worker
            for (int w = 0; w < 6 && getRunningDaemonPID() <= 0; w++) {
                usleep(200000);
                if (getRunningWatchdogPID() <= 0) break;
            }

            existingWatchdog = getRunningWatchdogPID();
            pid_t existingWorker = getRunningDaemonPID();
            RuntimeDaemonState *st = [RuntimeDaemonState loadState];

            BOOL sameBundlePath = (liveDaemonPath.length == 0) ||
                                  (st.daemonBinaryPath.length > 0 &&
                                   [st.daemonBinaryPath isEqualToString:liveDaemonPath] &&
                                   access([liveDaemonPath fileSystemRepresentation], X_OK) == 0);

            if (existingWatchdog > 0 && existingWorker > 0 &&
                [st.daemonVersion isEqualToString:kCurrentDaemonVersion] &&
                sameBundlePath) {
                double now = [[NSDate date] timeIntervalSince1970];
                if (st.workerHeartbeatEpoch > 0.0 && fabs(now - st.workerHeartbeatEpoch) < 22.0) {
                    notify_post(kNotifyReloadConfig);
                    finalResult = YES;
                    return finalResult;
                }

                // Device may have just woken from pocket sleep -> poke Worker and wait up to 1.5s
                notify_post(kNotifyReloadConfig);
                for (int k = 0; k < 6; k++) {
                    usleep(250000);
                    st  = [RuntimeDaemonState loadState];
                    now = [[NSDate date] timeIntervalSince1970];
                    if (getRunningWatchdogPID() > 0 &&
                        getRunningDaemonPID() > 0 &&
                        st.workerHeartbeatEpoch > 0.0 &&
                        fabs(now - st.workerHeartbeatEpoch) < 22.0) {
                        finalResult = YES;
                        return finalResult;
                    }
                }
            }
        }

        // Clear stale Food Pause & Heartbeat before spawning fresh Watchdog.
        // CRITICAL: Do NOT call notify_post(kNotifyStopDaemon) before spawnRoot!
        // If PinNhietDo is being suspended by SpringBoard (e.g. during a Map Relay bounce-back),
        // posting kNotifyStopDaemon before spawnRoot would kill Watchdog & Worker without spawning a replacement!
        // Instead, pind --watchdog calls killAllOtherPindProcesses() AFTER it is alive as root (uid=0).
        pid_t prevWatchdog = getRunningWatchdogPID();
        pid_t prevWorker   = getRunningDaemonPID();
        RuntimeDaemonState *preSt = [RuntimeDaemonState loadState];
        if (preSt.pauseEndEpoch > 0.0 || preSt.workerHeartbeatEpoch > 0.0) {
            preSt.pauseEndEpoch        = 0.0;
            preSt.workerHeartbeatEpoch = 0.0;
            preSt.phaseDescription     = @"Đang trực tuyến / Canh đơn";
            [preSt saveStateAndNotify:NO];
        }

        NSString *daemonPath = liveDaemonPath;
        if (!daemonPath || daemonPath.length == 0) {
            daemonPath = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"pind"];
        }
        chmod([daemonPath fileSystemRepresentation], 0755);

        // Double-spawn via --daemonize so launchd (PID 1) adopts Watchdog cleanly (immune to UI App Switcher swipe-kill!)
        int res = spawnRoot(daemonPath, @[@"--daemonize"]);
        if (res > 0) {
            for (int i = 0; i < 20; i++) {
                usleep(60000);
                pid_t curWd = getRunningWatchdogPID();
                pid_t curWk = getRunningDaemonPID();
                if ((curWd > 0 && curWd != prevWatchdog) ||
                    (curWk > 0 && curWk != prevWorker) ||
                    (i >= 4 && (curWd > 0 || curWk > 0))) {
                    finalResult = YES;
                    return finalResult;
                }
            }
            if (getRunningWatchdogPID() > 0 || getRunningDaemonPID() > 0) {
                finalResult = YES;
                return finalResult;
            }
        }

        // Direct fallback to --watchdog if --daemonize didn't materialize PID files yet
        res = spawnRoot(daemonPath, @[@"--watchdog"]);
        if (res > 0) {
            for (int i = 0; i < 16; i++) {
                usleep(60000);
                if (getRunningWatchdogPID() > 0 || getRunningDaemonPID() > 0) {
                    finalResult = YES;
                    return finalResult;
                }
            }
            finalResult = YES;
            return finalResult;
        }

        appendDaemonLog(@"[LỖI] Không kích được pind v%@ (mã: %d). Hãy kiểm tra đã cài qua TrollStore chưa.", kCurrentDaemonVersion, res);
        finalResult = NO;
    } @finally {
        releaseCrossProcessCtlLock(lockFd);
        [mtx unlock];
    }
    return finalResult;
}

BOOL forceRestartFilterDaemon(void) {
    NSRecursiveLock *mtx = daemonControlMutex();
    [mtx lock];
    int lockFd = acquireCrossProcessCtlLock();
    @try {
        stopFilterDaemonUnlocked();
        usleep(120000);
    } @finally {
        releaseCrossProcessCtlLock(lockFd);
        [mtx unlock];
    }
    return startFilterDaemonIfNeeded();
}

void stopFilterDaemon(void) {
    NSRecursiveLock *mtx = daemonControlMutex();
    [mtx lock];
    int lockFd = acquireCrossProcessCtlLock();
    @try {
        stopFilterDaemonUnlocked();
    } @finally {
        releaseCrossProcessCtlLock(lockFd);
        [mtx unlock];
    }
}

#pragma mark - Logging, Full Daily Storage (.log + .jsonl) & Haptics

static DaemonLogLineSinkBlock sDaemonLogLineSink = nil;
static NSString *sLastPrunedDailyLogYMD = nil;

static dispatch_queue_t sharedDailyLogQueue(void) {
    static dispatch_queue_t sLogQueue = nil;
    static dispatch_once_t sLogOnce;
    dispatch_once(&sLogOnce, ^{
        sLogQueue = dispatch_queue_create("com.vn.utility.batterycheck.logq", DISPATCH_QUEUE_SERIAL);
    });
    return sLogQueue;
}

static void ensureDailyLogsDirectoryExistsLocked(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:kDailyLogsDirPath isDirectory:&isDir] || !isDir) {
        [fm createDirectoryAtPath:kDailyLogsDirPath
      withIntermediateDirectories:YES
                       attributes:@{
                           NSFilePosixPermissions: @(0777),
                           NSFileProtectionKey: NSFileProtectionNone
                       }
                            error:nil];
        chmod([kDailyLogsDirPath fileSystemRepresentation], 0777);
    }
}

static void appendUTF8LineFastLocked(NSString *lineWithNewline, NSString *filePath) {
    if (!lineWithNewline || lineWithNewline.length == 0 || !filePath || filePath.length == 0) return;
    ensureDailyLogsDirectoryExistsLocked();
    const char *cPath = [filePath fileSystemRepresentation];
    if (!cPath) return;
    int fd = open(cPath, O_WRONLY | O_CREAT | O_APPEND, 0666);
    if (fd < 0) return;
    NSData *utf8 = [lineWithNewline dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8.length > 0) {
        const uint8_t *bytes = (const uint8_t *)utf8.bytes;
        size_t rem = utf8.length;
        while (rem > 0) {
            ssize_t w = write(fd, bytes, rem);
            if (w <= 0) break;
            bytes += w;
            rem -= (size_t)w;
        }
    }
    fchmod(fd, 0666);
    close(fd);
    [[NSFileManager defaultManager] setAttributes:@{NSFileProtectionKey: NSFileProtectionNone}
                                     ofItemAtPath:filePath
                                            error:nil];
}

static NSString *sanitizedDateYMDOrToday(NSString *dateYMD) {
    if (dateYMD && dateYMD.length == 10) {
        NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"0123456789-"];
        if ([[dateYMD stringByTrimmingCharactersInSet:allowed] length] == 0) {
            return dateYMD;
        }
    }
    return LocalCalendarDateYMDForEpoch(0.0, nil);
}

NSString *dailyFullLogFilePathForDateYMD(NSString *dateYMD) {
    NSString *ymd = sanitizedDateYMDOrToday(dateYMD);
    return [kDailyLogsDirPath stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.log", ymd]];
}

NSString *dailyOrderJSONLFilePathForDateYMD(NSString *dateYMD) {
    NSString *ymd = sanitizedDateYMDOrToday(dateYMD);
    return [kDailyLogsDirPath stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jsonl", ymd]];
}

void pruneOldDailyLogsKeepingDays(NSInteger keepDays) {
    NSInteger keep = MAX(1, MIN(30, keepDays));
    dispatch_sync(sharedDailyLogQueue(), ^{
        ensureDailyLogsDirectoryExistsLocked();
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:kDailyLogsDirPath error:nil];
        if (items.count == 0) return;
        NSMutableSet<NSString *> *dates = [NSMutableSet set];
        for (NSString *fn in items) {
            if (fn.length >= 14 && ([fn hasSuffix:@".log"] || [fn hasSuffix:@".jsonl"])) {
                NSString *stem = [fn substringToIndex:10];
                [dates addObject:stem];
            }
        }
        NSArray<NSString *> *sortedDesc = [[dates allObjects] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [b compare:a];
        }];
        if ((NSInteger)sortedDesc.count <= keep) return;
        NSSet<NSString *> *keepSet = [NSSet setWithArray:[sortedDesc subarrayWithRange:NSMakeRange(0, (NSUInteger)keep)]];
        for (NSString *fn in items) {
            if (fn.length >= 14 && ([fn hasSuffix:@".log"] || [fn hasSuffix:@".jsonl"])) {
                NSString *stem = [fn substringToIndex:10];
                if (![keepSet containsObject:stem]) {
                    [fm removeItemAtPath:[kDailyLogsDirPath stringByAppendingPathComponent:fn] error:nil];
                }
            }
        }
    });
}

NSArray<NSString *> *listAvailableDailyLogDateYMDs(void) {
    __block NSArray<NSString *> *result = nil;
    dispatch_sync(sharedDailyLogQueue(), ^{
        ensureDailyLogsDirectoryExistsLocked();
        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSString *> *items = [fm contentsOfDirectoryAtPath:kDailyLogsDirPath error:nil];
        NSMutableSet<NSString *> *dates = [NSMutableSet set];
        NSString *today = LocalCalendarDateYMDForEpoch(0.0, nil);
        if (today.length == 10) [dates addObject:today];
        for (NSString *fn in items) {
            if (fn.length >= 14 && ([fn hasSuffix:@".log"] || [fn hasSuffix:@".jsonl"])) {
                NSString *stem = [fn substringToIndex:10];
                if (stem.length == 10) [dates addObject:stem];
            }
        }
        result = [[dates allObjects] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [b compare:a];
        }];
    });
    return result ?: @[];
}

void setDaemonLogLineSink(DaemonLogLineSinkBlock sink) {
    dispatch_sync(sharedDailyLogQueue(), ^{
        sDaemonLogLineSink = [sink copy];
    });
}

void appendDaemonLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    static NSDateFormatter *sDateFmt  = nil;
    static dispatch_once_t sFmtOnce;
    dispatch_once(&sFmtOnce, ^{
        sDateFmt  = [[NSDateFormatter alloc] init];
        sDateFmt.dateFormat = @"HH:mm:ss";
    });

    __block NSString *formattedLine = nil;
    __block DaemonLogLineSinkBlock sinkCopy = nil;
    __block BOOL needsPrune = NO;
    dispatch_sync(sharedDailyLogQueue(), ^{
        double nowEpoch = [[NSDate date] timeIntervalSince1970];
        sDateFmt.timeZone = [NSTimeZone systemTimeZone] ?: [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
        NSString *line = [NSString stringWithFormat:@"[%@] %@", [sDateFmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:nowEpoch]], msg];
        formattedLine = line;
        sinkCopy = sDaemonLogLineSink;

        // 1. Append FULL untruncated line into daily file (O_APPEND, <0.1ms, never capped at 65 lines)
        NSString *todayYMD = LocalCalendarDateYMDForEpoch(nowEpoch, nil);
        if (todayYMD.length == 10) {
            NSString *dailyPath = dailyFullLogFilePathForDateYMD(todayYMD);
            appendUTF8LineFastLocked([line stringByAppendingString:@"\n"], dailyPath);
            if (![sLastPrunedDailyLogYMD isEqualToString:todayYMD]) {
                sLastPrunedDailyLogYMD = todayYMD;
                needsPrune = YES;
            }
        }

        // 2. Maintain legacy 65-line preview file for instant lightweight preview box
        NSString *existing = [NSString stringWithContentsOfFile:kDaemonLogPath encoding:NSUTF8StringEncoding error:nil];
        NSMutableArray<NSString *> *lines = existing
            ? [[existing componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] mutableCopy]
            : [NSMutableArray array];
        [lines removeObject:@""];
        [lines addObject:line];

        while (lines.count > 65) {
            [lines removeObjectAtIndex:0];
        }

        NSString *joined = [lines componentsJoinedByString:@"\n"];
        writeStringUnprotectedAtomically(joined, kDaemonLogPath);
    });

    if (needsPrune) {
        pruneOldDailyLogsKeepingDays(7);
    }
    if (sinkCopy && formattedLine.length > 0) {
        sinkCopy(formattedLine);
    }
}

void appendStructuredOrderLogRecord(NSDictionary *recordDict) {
    if (![recordDict isKindOfClass:[NSDictionary class]] || recordDict.count == 0) return;
    double ts = [recordDict[@"ts"] respondsToSelector:@selector(doubleValue)]
        ? [recordDict[@"ts"] doubleValue]
        : [[NSDate date] timeIntervalSince1970];
    if (ts <= 0.0) ts = [[NSDate date] timeIntervalSince1970];
    NSString *dateYMD = [recordDict[@"dateYMD"] isKindOfClass:[NSString class]] && [(NSString *)recordDict[@"dateYMD"] length] == 10
        ? recordDict[@"dateYMD"]
        : LocalCalendarDateYMDForEpoch(ts, nil);

    NSError *err = nil;
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:recordDict options:0 error:&err];
    if (!jsonData || err) return;
    NSString *jsonLine = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
    if (!jsonLine || jsonLine.length == 0) return;
    jsonLine = [[jsonLine stringByReplacingOccurrencesOfString:@"\n" withString:@" "] stringByAppendingString:@"\n"];

    dispatch_sync(sharedDailyLogQueue(), ^{
        NSString *jsonlPath = dailyOrderJSONLFilePathForDateYMD(dateYMD);
        appendUTF8LineFastLocked(jsonLine, jsonlPath);
    });
}

NSArray<NSDictionary *> *loadStructuredOrderLogsForDateYMD(NSString *dateYMD) {
    NSString *path = dailyOrderJSONLFilePathForDateYMD(dateYMD);
    NSString *raw = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!raw || raw.length == 0) return @[];
    NSArray<NSString *> *lines = [raw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSDictionary *> *out = [NSMutableArray arrayWithCapacity:lines.count];
    for (NSString *ln in lines) {
        if (ln.length < 2) continue;
        NSData *d = [ln dataUsingEncoding:NSUTF8StringEncoding];
        if (!d) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            [out addObject:(NSDictionary *)obj];
        }
    }
    return [out copy];
}

NSArray<NSString *> *loadRawFullLogLinesForDateYMD(NSString *dateYMD) {
    NSString *path = dailyFullLogFilePathForDateYMD(dateYMD);
    NSString *raw = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if ((!raw || raw.length == 0) && [sanitizedDateYMDOrToday(dateYMD) isEqualToString:LocalCalendarDateYMDForEpoch(0.0, nil)]) {
        raw = [NSString stringWithContentsOfFile:kDaemonLogPath encoding:NSUTF8StringEncoding error:nil];
    }
    if (!raw || raw.length == 0) return @[];
    NSMutableArray<NSString *> *lines = [[raw componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] mutableCopy];
    [lines removeObject:@""];
    return [lines copy];
}

void clearDailyLogsForDateYMD(NSString *dateYMD) {
    NSString *ymd = sanitizedDateYMDOrToday(dateYMD);
    dispatch_sync(sharedDailyLogQueue(), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:dailyFullLogFilePathForDateYMD(ymd) error:nil];
        [fm removeItemAtPath:dailyOrderJSONLFilePathForDateYMD(ymd) error:nil];
        if ([ymd isEqualToString:LocalCalendarDateYMDForEpoch(0.0, nil)]) {
            writeStringUnprotectedAtomically(@"", kDaemonLogPath);
        }
    });
}

NSString *readDaemonLogs(void) {
    NSString *txt = [NSString stringWithContentsOfFile:kDaemonLogPath encoding:NSUTF8StringEncoding error:nil];
    if (!txt || txt.length == 0) {
        return @"Chưa có nhật ký hoạt động...";
    }
    return txt;
}

void clearDaemonLogs(void) {
    clearDailyLogsForDateYMD(LocalCalendarDateYMDForEpoch(0.0, nil));
}

void triggerHapticFeedback(BOOL isAccept) {
    if (isAccept) {
        AudioServicesPlaySystemSound(1520);
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);
        usleep(160000);
        AudioServicesPlaySystemSound(1520);
    } else {
        AudioServicesPlaySystemSound(1519);
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate);
    }
}

#pragma mark - Navigation URL Interceptor & Dual-Path Peer Relay (ntfy.sh + Bark + Anti-DNS-Poison IP Fallback)

typedef struct __SecCode const *SecStaticCodeRef;
typedef uint32_t SecCSFlags;
static const SecCSFlags kTS_SecCSDefaultFlags = 0;
static const SecCSFlags kTS_SecCSSigningInformation = (1 << 1);
typedef OSStatus (*SecStaticCodeCreateWithPathAndAttributes_f)(CFURLRef path, SecCSFlags flags, CFDictionaryRef attributes, SecStaticCodeRef *staticCode);
typedef OSStatus (*SecCodeCopySigningInformation_f)(SecStaticCodeRef code, SecCSFlags flags, CFDictionaryRef *information);

static NSDictionary *dumpEntitlementsFromBinaryAtPath(NSString *binaryPath, NSString *bundlePath) {
    if (!binaryPath || binaryPath.length == 0) return @{};

    // 1. Primary: Security.framework SecStaticCodeCreateWithPathAndAttributes + SecCodeCopySigningInformation
    static void *sSecHandle = NULL;
    static SecStaticCodeCreateWithPathAndAttributes_f sCreateCode = NULL;
    static SecCodeCopySigningInformation_f sCopyInfo = NULL;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        sSecHandle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY);
        if (sSecHandle) {
            sCreateCode = (SecStaticCodeCreateWithPathAndAttributes_f)dlsym(sSecHandle, "SecStaticCodeCreateWithPathAndAttributes");
            sCopyInfo   = (SecCodeCopySigningInformation_f)dlsym(sSecHandle, "SecCodeCopySigningInformation");
        }
    });

    if (sCreateCode && sCopyInfo) {
        NSURL *binURL = [NSURL fileURLWithPath:binaryPath];
        if (binURL) {
            SecStaticCodeRef codeRef = NULL;
            NSDictionary *attrs = @{ @"SecCFBundleArchitecture": @"arm64" };
            OSStatus st = sCreateCode((__bridge CFURLRef)binURL, kTS_SecCSDefaultFlags, (__bridge CFDictionaryRef)attrs, &codeRef);
            if (st != errSecSuccess || codeRef == NULL) {
                st = sCreateCode((__bridge CFURLRef)binURL, kTS_SecCSDefaultFlags, NULL, &codeRef);
            }
            if (st == errSecSuccess && codeRef != NULL) {
                CFDictionaryRef signingInfo = NULL;
                OSStatus infoSt = sCopyInfo(codeRef, kTS_SecCSSigningInformation, &signingInfo);
                CFRelease(codeRef);
                if (infoSt == errSecSuccess && signingInfo != NULL) {
                    NSDictionary *nsInfo = (__bridge_transfer NSDictionary *)signingInfo;
                    NSDictionary *entDict = nsInfo[@"entitlements-dict"];
                    if ([entDict isKindOfClass:[NSDictionary class]]) {
                        return entDict;
                    }
                }
            }
        }
    }

    // 2. Fallback: Scan Mach-O SuperBlob for CSMAGIC_EMBEDDED_ENTITLEMENTS (0xFADE7171 big-endian)
    @try {
        NSData *binData = [NSData dataWithContentsOfFile:binaryPath options:NSDataReadingMappedIfSafe error:nil];
        if (binData.length > 16) {
            const uint8_t magic[4] = { 0xFA, 0xDE, 0x71, 0x71 };
            NSData *magicData = [NSData dataWithBytes:magic length:4];
            NSRange searchRange = NSMakeRange(0, binData.length);
            while (searchRange.location + 8 < binData.length) {
                NSRange found = [binData rangeOfData:magicData options:0 range:searchRange];
                if (found.location == NSNotFound || found.location + 8 > binData.length) break;
                uint32_t beLen = 0;
                [binData getBytes:&beLen range:NSMakeRange(found.location + 4, 4)];
                uint32_t blobLen = OSSwapBigToHostInt32(beLen);
                if (blobLen > 8 && blobLen < 512 * 1024 && (found.location + blobLen) <= binData.length) {
                    NSData *xmlData = [binData subdataWithRange:NSMakeRange(found.location + 8, blobLen - 8)];
                    id plist = [NSPropertyListSerialization propertyListWithData:xmlData
                                                                         options:NSPropertyListImmutable
                                                                          format:NULL
                                                                           error:nil];
                    if ([plist isKindOfClass:[NSDictionary class]]) {
                        return (NSDictionary *)plist;
                    }
                }
                searchRange.location = found.location + 4;
                searchRange.length   = binData.length - searchRange.location;
            }
        }
    } @catch (NSException *ex) {}

    // 3. Fallback: Read entitlements from container metadata if available
    if (bundlePath.length > 0) {
        NSString *parentDir = [bundlePath stringByDeletingLastPathComponent];
        NSString *metaPath = [parentDir stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
        NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
        NSDictionary *metaInfo = [meta[@"MCMMetadataInfo"] isKindOfClass:[NSDictionary class]] ? meta[@"MCMMetadataInfo"] : nil;
        NSDictionary *metaEnt = [metaInfo[@"Entitlements"] isKindOfClass:[NSDictionary class]] ? metaInfo[@"Entitlements"] : nil;
        if (metaEnt) return metaEnt;
    }

    return @{};
}

static NSString *findExistingAppDataContainerPath(NSString *bundleID) {
    if (!bundleID || bundleID.length == 0) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dataRoot = @"/var/mobile/Containers/Data/Application";
    NSArray<NSString *> *uuids = [fm contentsOfDirectoryAtPath:dataRoot error:nil];
    for (NSString *u in uuids) {
        NSString *contDir = [dataRoot stringByAppendingPathComponent:u];
        NSString *metaPath = [contDir stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
        if (![fm fileExistsAtPath:metaPath]) continue;
        NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
        NSString *ident = [meta[@"MCMMetadataIdentifier"] isKindOfClass:[NSString class]] ? meta[@"MCMMetadataIdentifier"] : @"";
        if ([ident caseInsensitiveCompare:bundleID] == NSOrderedSame) {
            return contDir;
        }
    }
    return nil;
}

static NSString *normalizeBundlePathForToken(NSString *rawPath) {
    if (!rawPath || ![rawPath isKindOfClass:[NSString class]]) return nil;
    NSString *s = [rawPath stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length == 0 || [s isEqualToString:@"NONE"] || [s isEqualToString:@"none"]) return nil;
    while ([s hasSuffix:@"/"] && s.length > 1) {
        s = [s substringToIndex:s.length - 1];
    }
    if ([s hasPrefix:@"/private/var/"]) {
        s = [s substringFromIndex:@"/private".length];
    }
    return s;
}

static void reloadSpringBoardHomeScreenIconsSafely(void) {
    @try {
        dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
        Class hsCls = NSClassFromString(@"SBSHomeScreenService");
        if (hsCls) {
            id hsSvc = [[hsCls alloc] init];
            SEL relSel = NSSelectorFromString(@"reloadIcons");
            if (hsSvc && [hsSvc respondsToSelector:relSel]) {
                ((void (*)(id, SEL))objc_msgSend)(hsSvc, relSel);
            }
        }
    } @catch (NSException *ex) {}
}

BOOL isGoogleMapsCurrentlyVisibleOnHomeScreen(void) {
    Class proxyCls = NSClassFromString(@"LSApplicationProxy");
    if (!proxyCls) return NO;
    @try {
        SEL prxSel = NSSelectorFromString(@"applicationProxyForIdentifier:");
        if (![proxyCls respondsToSelector:prxSel]) return NO;
        id proxy = ((id (*)(id, SEL, NSString *))objc_msgSend)(proxyCls, prxSel, @"com.google.Maps");
        if (!proxy) return NO;

        SEL instSel = NSSelectorFromString(@"isInstalled");
        if ([proxy respondsToSelector:instSel]) {
            BOOL installed = ((BOOL (*)(id, SEL))objc_msgSend)(proxy, instSel);
            if (!installed) return NO;
        }
        NSURL *bUrl = [proxy valueForKey:@"bundleURL"];
        NSString *bPath = [bUrl isKindOfClass:[NSURL class]] ? bUrl.path : nil;
        if (bPath.length > 0) {
            if (geteuid() == 0) {
                return [[NSFileManager defaultManager] fileExistsAtPath:bPath];
            }
            return YES;
        }
    } @catch (NSException *ex) {}
    return NO;
}

// Ported directly from TrollStore/RootHelper/uicache.m (registerApplicationDictionary:)
// STRICTLY ONLY FOR com.google.Maps (Maps.app) — NEVER touches PinNhietDo.app so PinNhietDo never crashes or gets terminated!
static BOOL registerGoogleMapsBundleInLS(NSString *rawPath, BOOL stripURLSchemesDuringParse) {
    if (!rawPath || rawPath.length == 0) return NO;
    NSString *path = [[rawPath stringByResolvingSymlinksInPath] stringByStandardizingPath];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSString *appInfoPlistPath = [path stringByAppendingPathComponent:@"Info.plist"];
    if (![fm fileExistsAtPath:appInfoPlistPath]) return NO;

    NSData *origInfoData = [NSData dataWithContentsOfFile:appInfoPlistPath];
    struct stat origStat;
    BOOL hasOrigStat = (stat([appInfoPlistPath fileSystemRepresentation], &origStat) == 0);

    NSDictionary *infoDict = [NSDictionary dictionaryWithContentsOfFile:appInfoPlistPath];
    if (![infoDict isKindOfClass:[NSDictionary class]]) return NO;

    NSString *appId = infoDict[@"CFBundleIdentifier"];
    if (![appId isKindOfClass:[NSString class]] || [appId caseInsensitiveCompare:@"com.google.Maps"] != NSOrderedSame) {
        // HARD GUARD: Never touch PinNhietDo.app or any other app!
        return NO;
    }

    // If Maps.app Info.plist had CFBundleURLTypes stripped by an interrupted run, restore from backup first
    if (infoDict[@"CFBundleURLTypes"] == nil && [fm fileExistsAtPath:kGmapsInfoBackupPath]) {
        NSData *backupData = [NSData dataWithContentsOfFile:kGmapsInfoBackupPath];
        if (backupData.length > 0) {
            origInfoData = backupData;
            [backupData writeToFile:appInfoPlistPath atomically:YES];
            infoDict = [NSDictionary dictionaryWithContentsOfFile:appInfoPlistPath] ?: infoDict;
        }
    } else if (infoDict[@"CFBundleURLTypes"] != nil && origInfoData.length > 0 && ![fm fileExistsAtPath:kGmapsInfoBackupPath]) {
        [origInfoData writeToFile:kGmapsInfoBackupPath atomically:YES];
        markFileProtectionNone([kGmapsInfoBackupPath fileSystemRepresentation]);
    }

    // Extract entitlements BEFORE any temporary Info.plist edit so SecStaticCode validation sees the untouched bundle!
    NSString *appExecName = infoDict[@"CFBundleExecutable"];
    NSString *appMainBinaryPath = (appExecName.length > 0) ? [path stringByAppendingPathComponent:appExecName] : nil;
    NSDictionary *appEntitlements = dumpEntitlementsFromBinaryAtPath(appMainBinaryPath, path) ?: @{};

    Class wsCls = NSClassFromString(@"LSApplicationWorkspace");
    if (!wsCls) return NO;
    SEL defSel = NSSelectorFromString(@"defaultWorkspace");
    if (![wsCls respondsToSelector:defSel]) return NO;
    id workspace = ((id (*)(id, SEL))objc_msgSend)(wsCls, defSel);
    if (!workspace) return NO;

    SEL regDictSel = NSSelectorFromString(@"registerApplicationDictionary:");
    if (![workspace respondsToSelector:regDictSel]) return NO;

    BOOL modifiedPlist = NO;
    BOOL regOK = NO;

    @try {
        if (stripURLSchemesDuringParse && infoDict[@"CFBundleURLTypes"] != nil) {
            NSMutableDictionary *stripped = [infoDict mutableCopy];
            [stripped removeObjectForKey:@"CFBundleURLTypes"];
            NSData *strippedData = [NSPropertyListSerialization dataWithPropertyList:stripped
                                                                              format:NSPropertyListBinaryFormat_v1_0
                                                                             options:0
                                                                               error:nil];
            if (strippedData.length > 0 && [strippedData writeToFile:appInfoPlistPath atomically:YES]) {
                modifiedPlist = YES;
            }
        }

        dlopen("/System/Library/PrivateFrameworks/MobileContainerManager.framework/MobileContainerManager", RTLD_LAZY);
        Class mcmAppCls    = NSClassFromString(@"MCMAppDataContainer");
        Class mcmPluginCls = NSClassFromString(@"MCMPluginKitPluginDataContainer");
        Class mcmGroupCls  = NSClassFromString(@"MCMSharedDataContainer");
        Class mcmSysGrpCls = NSClassFromString(@"MCMSystemDataContainer");
        SEL contSel = NSSelectorFromString(@"containerWithIdentifier:createIfNecessary:existed:error:");

        id (^fetchMCMContainerURL)(Class, NSString *, BOOL) = ^id(Class cls, NSString *ident, BOOL createIfNeeded) {
            if (!cls || !ident || ident.length == 0 || ![cls respondsToSelector:contSel]) return nil;
            BOOL existed = NO;
            NSError *err = nil;
            id cont = ((id (*)(id, SEL, NSString *, BOOL, BOOL *, NSError **))objc_msgSend)(
                cls, contSel, ident, createIfNeeded, &existed, &err);
            if (!cont) return nil;
            NSURL *u = [cont valueForKey:@"url"];
            return [u isKindOfClass:[NSURL class]] ? u.path : nil;
        };

        NSString *appDataContainerPath = fetchMCMContainerURL(mcmAppCls, appId, YES);
        if (!appDataContainerPath) {
            appDataContainerPath = findExistingAppDataContainerPath(appId);
        }

        NSMutableDictionary *dictToRegister = [NSMutableDictionary dictionary];
        if (appEntitlements) {
            dictToRegister[@"Entitlements"]       = appEntitlements;
        }
        dictToRegister[@"ApplicationType"]        = @"User";
        dictToRegister[@"CFBundleIdentifier"]     = appId;
        dictToRegister[@"CodeInfoIdentifier"]     = appId;
        dictToRegister[@"CompatibilityState"]     = @0;
        dictToRegister[@"IsContainerized"]        = @YES;
        if (appDataContainerPath.length > 0) {
            dictToRegister[@"Container"]          = appDataContainerPath;
            dictToRegister[@"EnvironmentVariables"] = @{
                @"CFFIXED_USER_HOME": appDataContainerPath,
                @"HOME":              appDataContainerPath,
                @"TMPDIR":            [appDataContainerPath stringByAppendingPathComponent:@"tmp"]
            };
        }
        dictToRegister[@"IsDeletable"]            = @YES;
        dictToRegister[@"Path"]                   = path;
        dictToRegister[@"SignerOrganization"]     = @"Apple Inc.";
        dictToRegister[@"SignatureVersion"]       = @132352;
        dictToRegister[@"SignerIdentity"]         = @"Apple iPhone OS Application Signing";
        dictToRegister[@"IsAdHocSigned"]          = @YES;
        dictToRegister[@"LSInstallType"]          = @1;
        dictToRegister[@"HasMIDBasedSINF"]        = @0;
        dictToRegister[@"MissingSINF"]            = @0;
        dictToRegister[@"FamilyID"]               = @0;
        dictToRegister[@"IsOnDemandInstallCapable"] = @0;

        NSString *teamIdentifier = [appEntitlements[@"com.apple.developer.team-identifier"] isKindOfClass:[NSString class]]
            ? appEntitlements[@"com.apple.developer.team-identifier"]
            : nil;
        if (teamIdentifier) {
            dictToRegister[@"TeamIdentifier"]     = teamIdentifier;
        }

        // App & System group containers
        NSMutableDictionary *groupContainers = [NSMutableDictionary dictionary];
        NSArray *appGroups = appEntitlements[@"com.apple.security.application-groups"];
        if ([appGroups isKindOfClass:[NSArray class]]) {
            for (NSString *groupID in appGroups) {
                if (![groupID isKindOfClass:[NSString class]]) continue;
                NSString *gPath = fetchMCMContainerURL(mcmGroupCls, groupID, YES);
                if (gPath.length > 0) {
                    groupContainers[groupID] = gPath;
                    dictToRegister[@"HasAppGroupContainers"] = @YES;
                }
            }
        }
        NSArray *sysGroups = appEntitlements[@"com.apple.security.system-groups"];
        if ([sysGroups isKindOfClass:[NSArray class]]) {
            for (NSString *sGroupID in sysGroups) {
                if (![sGroupID isKindOfClass:[NSString class]]) continue;
                NSString *sgPath = fetchMCMContainerURL(mcmSysGrpCls, sGroupID, YES);
                if (!sgPath) {
                    NSString *candSg = [@"/var/containers/Shared/SystemGroup" stringByAppendingPathComponent:sGroupID];
                    if ([fm fileExistsAtPath:candSg]) sgPath = candSg;
                }
                if (sgPath.length > 0) {
                    groupContainers[sGroupID] = sgPath;
                    dictToRegister[@"HasSystemGroupContainers"] = @YES;
                }
            }
        }
        if (groupContainers.count > 0) {
            dictToRegister[@"GroupContainers"] = [groupContainers copy];
        }

        // PlugIns (.appex) — must use ApplicationType = "PluginKitPlugin" per TrollStore/RootHelper/uicache.m
        NSString *pluginsPath = [path stringByAppendingPathComponent:@"PlugIns"];
        NSArray<NSString *> *plugins = [fm contentsOfDirectoryAtPath:pluginsPath error:nil];
        NSMutableDictionary *bundlePlugins = [NSMutableDictionary dictionary];
        for (NSString *pluginName in plugins) {
            if (![pluginName hasSuffix:@".appex"]) continue;
            NSString *pluginFullPath = [pluginsPath stringByAppendingPathComponent:pluginName];
            NSString *pluginPlistPath = [pluginFullPath stringByAppendingPathComponent:@"Info.plist"];
            NSDictionary *pluginInfo = [NSDictionary dictionaryWithContentsOfFile:pluginPlistPath];
            if (![pluginInfo isKindOfClass:[NSDictionary class]]) continue;

            NSString *pluginId = pluginInfo[@"CFBundleIdentifier"];
            NSString *pluginExec = pluginInfo[@"CFBundleExecutable"];
            if (![pluginId isKindOfClass:[NSString class]] || pluginId.length == 0 ||
                ![pluginExec isKindOfClass:[NSString class]] || pluginExec.length == 0) continue;

            NSString *pluginBin = [pluginFullPath stringByAppendingPathComponent:pluginExec];
            NSDictionary *pluginEnt = dumpEntitlementsFromBinaryAtPath(pluginBin, pluginFullPath) ?: @{};
            NSString *pluginDataPath = fetchMCMContainerURL(mcmPluginCls, pluginId, YES);

            NSMutableDictionary *pluginDict = [NSMutableDictionary dictionary];
            if (pluginEnt) {
                pluginDict[@"Entitlements"]       = pluginEnt;
            }
            pluginDict[@"ApplicationType"]      = @"PluginKitPlugin";
            pluginDict[@"CFBundleIdentifier"]   = pluginId;
            pluginDict[@"CodeInfoIdentifier"]   = pluginId;
            pluginDict[@"CompatibilityState"]   = @0;
            pluginDict[@"IsContainerized"]      = @YES;
            if (pluginDataPath.length > 0) {
                pluginDict[@"Container"]        = pluginDataPath;
                pluginDict[@"EnvironmentVariables"] = @{
                    @"CFFIXED_USER_HOME": pluginDataPath,
                    @"HOME":              pluginDataPath,
                    @"TMPDIR":            [pluginDataPath stringByAppendingPathComponent:@"tmp"]
                };
            }
            pluginDict[@"Path"]                 = pluginFullPath;
            pluginDict[@"PluginOwnerBundleID"]  = appId;
            pluginDict[@"SignerOrganization"]   = @"Apple Inc.";
            pluginDict[@"SignatureVersion"]     = @132352;
            pluginDict[@"SignerIdentity"]       = @"Apple iPhone OS Application Signing";

            NSString *pluginTeamId = [pluginEnt[@"com.apple.developer.team-identifier"] isKindOfClass:[NSString class]]
                ? pluginEnt[@"com.apple.developer.team-identifier"]
                : nil;
            if (pluginTeamId) {
                pluginDict[@"TeamIdentifier"]   = pluginTeamId;
            }

            NSMutableDictionary *pluginGroupContainers = [NSMutableDictionary dictionary];
            NSArray *pAppGroups = pluginEnt[@"com.apple.security.application-groups"];
            if ([pAppGroups isKindOfClass:[NSArray class]]) {
                for (NSString *gID in pAppGroups) {
                    if (![gID isKindOfClass:[NSString class]]) continue;
                    NSString *gPath = fetchMCMContainerURL(mcmGroupCls, gID, YES);
                    if (gPath.length > 0) {
                        pluginGroupContainers[gID] = gPath;
                        pluginDict[@"HasAppGroupContainers"] = @YES;
                    }
                }
            }
            NSArray *pSysGroups = pluginEnt[@"com.apple.security.system-groups"];
            if ([pSysGroups isKindOfClass:[NSArray class]]) {
                for (NSString *gID in pSysGroups) {
                    if (![gID isKindOfClass:[NSString class]]) continue;
                    NSString *gPath = fetchMCMContainerURL(mcmSysGrpCls, gID, YES);
                    if (gPath.length > 0) {
                        pluginGroupContainers[gID] = gPath;
                        pluginDict[@"HasSystemGroupContainers"] = @YES;
                    }
                }
            }
            if (pluginGroupContainers.count > 0) {
                pluginDict[@"GroupContainers"] = [pluginGroupContainers copy];
            }
            bundlePlugins[pluginId] = pluginDict;
        }
        dictToRegister[@"_LSBundlePlugins"] = bundlePlugins;

        regOK = ((BOOL (*)(id, SEL, NSDictionary *))objc_msgSend)(workspace, regDictSel, dictToRegister);
    } @catch (NSException *ex) {
        regOK = NO;
    } @finally {
        // Restore byte-for-byte original Info.plist immediately so Maps.app disk state is 100% untouched!
        if (modifiedPlist && origInfoData.length > 0) {
            [origInfoData writeToFile:appInfoPlistPath atomically:YES];
            if (hasOrigStat) {
                chmod([appInfoPlistPath fileSystemRepresentation], origStat.st_mode & 07777);
                chown([appInfoPlistPath fileSystemRepresentation], origStat.st_uid, origStat.st_gid);
                struct timeval times[2];
                times[0].tv_sec  = origStat.st_atimespec.tv_sec;
                times[0].tv_usec = (suseconds_t)(origStat.st_atimespec.tv_nsec / 1000);
                times[1].tv_sec  = origStat.st_mtimespec.tv_sec;
                times[1].tv_usec = (suseconds_t)(origStat.st_mtimespec.tv_nsec / 1000);
                utimes([appInfoPlistPath fileSystemRepresentation], times);
            }
        }
    }

    if (regOK) {
        reloadSpringBoardHomeScreenIconsSafely();
    }
    return regOK;
}

NSString *findLocalGoogleMapsBundlePath(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isRoot = (geteuid() == 0);

    // 1. Check cached bundle path first (<0.05ms, survives even if Maps.app was previously unregistered from lsd)
    // NOTE: uid=501 (PinNhietDo UI) does NOT have com.apple.private.security.storage.AppBundles,
    // so [fm fileExistsAtPath:] on /var/containers/Bundle/Application/<UUID>/Maps.app fails with sandbox EPERM in uid=501!
    // Therefore, uid=501 trusts the cached path written by pind (uid=0), while uid=0 verifies it on disk.
    NSString *cached = [[NSString stringWithContentsOfFile:kGmapsBundleCachePath encoding:NSUTF8StringEncoding error:nil]
                        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([cached isEqualToString:@"NONE"]) {
        if (!isRoot) return nil;
    } else if (cached.length > 0) {
        if (!isRoot || [fm fileExistsAtPath:[cached stringByAppendingPathComponent:@"Info.plist"]]) {
            return normalizeBundlePathForToken(cached);
        }
    }

    // 2. Check LSApplicationProxy if currently registered in LaunchServices
    Class proxyCls = NSClassFromString(@"LSApplicationProxy");
    if (proxyCls) {
        @try {
            SEL prxSel = NSSelectorFromString(@"applicationProxyForIdentifier:");
            if ([proxyCls respondsToSelector:prxSel]) {
                id proxy = ((id (*)(id, SEL, NSString *))objc_msgSend)(proxyCls, prxSel, @"com.google.Maps");
                BOOL installed = YES;
                SEL instSel = NSSelectorFromString(@"isInstalled");
                if (proxy && [proxy respondsToSelector:instSel]) {
                    installed = ((BOOL (*)(id, SEL))objc_msgSend)(proxy, instSel);
                }
                NSURL *bUrl = (proxy && installed) ? [proxy valueForKey:@"bundleURL"] : nil;
                NSString *bPath = [bUrl isKindOfClass:[NSURL class]] ? bUrl.path : nil;
                if (bPath.length > 0 && (!isRoot || [fm fileExistsAtPath:[bPath stringByAppendingPathComponent:@"Info.plist"]])) {
                    NSString *norm = normalizeBundlePathForToken(bPath);
                    writeStringUnprotectedAtomically(norm, kGmapsBundleCachePath);
                    return norm;
                }
            }
        } @catch (NSException *ex) {}
    }

    // 3. If running as mobile UI (uid != 0) and cache is not yet created, return nil for read-only callers
    // (syncGoogleMapsSchemeInterceptionForConfig and forceRestoreGoogleMapsIconNow handle root delegation explicitly)
    if (!isRoot) {
        return nil;
    }

    // 4. Direct root (uid=0) filesystem scan of /var/containers/Bundle/Application/<UUID>/ (works even when Maps.app was unregistered!)
    NSString *appsRoot = @"/var/containers/Bundle/Application";
    NSArray<NSString *> *uuids = [fm contentsOfDirectoryAtPath:appsRoot error:nil];
    for (NSString *u in uuids) {
        NSString *uuidDir = [appsRoot stringByAppendingPathComponent:u];

        // 4A. Fast check for Maps.app
        NSString *fastMaps = [uuidDir stringByAppendingPathComponent:@"Maps.app"];
        NSString *fastPlist = [fastMaps stringByAppendingPathComponent:@"Info.plist"];
        if ([fm fileExistsAtPath:fastPlist]) {
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:fastPlist];
            NSString *bid = [info[@"CFBundleIdentifier"] isKindOfClass:[NSString class]] ? info[@"CFBundleIdentifier"] : @"";
            if ([bid caseInsensitiveCompare:@"com.google.Maps"] == NSOrderedSame) {
                NSString *norm = normalizeBundlePathForToken(fastMaps);
                writeStringUnprotectedAtomically(norm, kGmapsBundleCachePath);
                return norm;
            }
        }

        // 4B. Check container metadata plist or any *.app inside UUID directory
        NSString *metaPath = [uuidDir stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
        if ([fm fileExistsAtPath:metaPath]) {
            NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
            NSString *ident = [meta[@"MCMMetadataIdentifier"] isKindOfClass:[NSString class]] ? meta[@"MCMMetadataIdentifier"] : @"";
            if ([ident caseInsensitiveCompare:@"com.google.Maps"] == NSOrderedSame) {
                NSArray<NSString *> *subItems = [fm contentsOfDirectoryAtPath:uuidDir error:nil];
                for (NSString *sub in subItems) {
                    if ([sub hasSuffix:@".app"]) {
                        NSString *foundApp = normalizeBundlePathForToken([uuidDir stringByAppendingPathComponent:sub]);
                        writeStringUnprotectedAtomically(foundApp, kGmapsBundleCachePath);
                        return foundApp;
                    }
                }
            }
        }
    }
    writeStringUnprotectedAtomically(@"NONE", kGmapsBundleCachePath);
    return nil;
}

BOOL isGoogleMapsInstalledOnDevice(void) {
    NSString *path = findLocalGoogleMapsBundlePath();
    if (path.length > 0) return YES;
    @try {
        NSArray<InstalledAppInfo *> *apps = listInstalledUserApps();
        for (InstalledAppInfo *app in apps) {
            NSString *bid = app.bundleID;
            if (![bid isKindOfClass:[NSString class]] || bid.length == 0) continue;
            if ([bid caseInsensitiveCompare:@"com.google.Maps"] == NSOrderedSame ||
                [bid.lowercaseString hasPrefix:@"com.google.maps."]) {
                return YES;
            }
        }
    } @catch (NSException *ex) {}
    return NO;
}

BOOL forceRestoreGoogleMapsIconNow(void) {
    NSString *pindBin = resolveLiveAppPindBinaryPath();
    if (geteuid() != 0 && pindBin.length > 0) {
        spawnRoot(pindBin, @[@"--restore-gmaps"]);
        return (isGoogleMapsCurrentlyVisibleOnHomeScreen() || findLocalGoogleMapsBundlePath().length > 0);
    }

    NSString *gmapsPath = findLocalGoogleMapsBundlePath();
    if (!gmapsPath || gmapsPath.length == 0) {
        return NO;
    }

    FilterConfig *cfg = [FilterConfig loadFromDisk];
    BOOL shouldIntercept = (cfg.masterEnabled && cfg.mapRelayEnabled);

    // Register ONLY Maps.app (NEVER touch PinNhietDo.app!) so Google Maps icon is 100% visible on the iPhone 8 Home Screen!
    BOOL ok = registerGoogleMapsBundleInLS(gmapsPath, shouldIntercept);

    NSString *desiredStateToken = [NSString stringWithFormat:@"ver=5.1.2|intercept=%d|gmaps=%@",
                                   shouldIntercept ? 1 : 0,
                                   normalizeBundlePathForToken(gmapsPath) ?: @"none"];
    writeStringUnprotectedAtomically(desiredStateToken, kGmapsSyncStatePath);
    reloadSpringBoardHomeScreenIconsSafely();
    return ok;
}

void syncGreenSMExternalNavigationPreferenceIfNeeded(void) {
    // Ensures GreenSMDriver 3.18.0 (vn.gsm.md) uses .externalApp (comgooglemaps://) instead of getting stuck in in-app .gsmMaps
    static NSString *sCachedGsmPrefPath = nil;
    static double sLastGsmPrefSyncEpoch = 0.0;
    double now = [[NSDate date] timeIntervalSince1970];
    if (sLastGsmPrefSyncEpoch > 0.0 && (now - sLastGsmPrefSyncEpoch) < 300.0) {
        return; // Throttle container scan to at most once every 5 minutes
    }
    sLastGsmPrefSyncEpoch = now;

    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *prefPath = (sCachedGsmPrefPath.length > 0 && [fm fileExistsAtPath:sCachedGsmPrefPath]) ? sCachedGsmPrefPath : nil;

        if (!prefPath) {
            NSString *dataRoot = @"/var/mobile/Containers/Data/Application";
            NSArray<NSString *> *uuids = [fm contentsOfDirectoryAtPath:dataRoot error:nil];
            for (NSString *u in uuids) {
                NSString *contDir = [dataRoot stringByAppendingPathComponent:u];
                NSString *metaPath = [contDir stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
                if (![fm fileExistsAtPath:metaPath]) continue;
                NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
                NSString *ident = [meta[@"MCMMetadataIdentifier"] isKindOfClass:[NSString class]] ? meta[@"MCMMetadataIdentifier"] : @"";
                if (![ident.lowercaseString isEqualToString:@"vn.gsm.md"] &&
                    ![ident.lowercaseString isEqualToString:@"vn.gsm.driver"]) {
                    continue;
                }
                NSString *cand = [contDir stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Preferences/%@.plist", ident]];
                if ([fm fileExistsAtPath:cand]) {
                    prefPath = cand;
                    sCachedGsmPrefPath = cand;
                }
                break;
            }
        }
        if (!prefPath) return;

        NSMutableDictionary *prefs = [[NSDictionary dictionaryWithContentsOfFile:prefPath] mutableCopy];
        if (!prefs) return;
        BOOL modified = NO;
        for (NSString *k in [prefs allKeys]) {
            id val = prefs[k];
            if ([val isKindOfClass:[NSString class]] && [(NSString *)val isEqualToString:@"gsmMaps"]) {
                prefs[k] = @"externalApp";
                modified = YES;
            } else if ([val isKindOfClass:[NSData class]]) {
                NSString *asUtf8 = [[NSString alloc] initWithData:(NSData *)val encoding:NSUTF8StringEncoding];
                if ([asUtf8 isEqualToString:@"\"gsmMaps\""] || [asUtf8 isEqualToString:@"gsmMaps"]) {
                    NSString *rep = [asUtf8 isEqualToString:@"\"gsmMaps\""] ? @"\"externalApp\"" : @"externalApp";
                    prefs[k] = [rep dataUsingEncoding:NSUTF8StringEncoding];
                    modified = YES;
                }
            }
        }
        if (modified) {
            [prefs writeToFile:prefPath atomically:YES];
        }
    } @catch (NSException *ex) {}
}

BOOL syncGoogleMapsSchemeInterceptionForConfig(FilterConfig *config) {
    FilterConfig *cfg = config ?: [FilterConfig loadFromDisk];
    BOOL shouldIntercept = (cfg.masterEnabled && cfg.mapRelayEnabled);

    if (shouldIntercept) {
        syncGreenSMExternalNavigationPreferenceIfNeeded();
    }

    NSString *gmapsPath = findLocalGoogleMapsBundlePath();
    NSString *pindBin   = resolveLiveAppPindBinaryPath();

    // AUTO-HEAL CHECK: If Maps.app is on disk and its icon is missing from SpringBoard
    // (because v5.0.3-v5.0.6 called unregisterApplication:), force an immediate root dictionary registration to restore the icon!
    BOOL gmapsIconMissing = NO;
    if (gmapsPath.length > 0 && !isGoogleMapsCurrentlyVisibleOnHomeScreen()) {
        gmapsIconMissing = YES;
    } else if (!gmapsPath && geteuid() != 0 && ![[NSFileManager defaultManager] fileExistsAtPath:kGmapsBundleCachePath]) {
        gmapsIconMissing = YES;
    }

    // Version-stamped state token (normalized so uid=501 and uid=0 always match!)
    NSString *desiredStateToken = [NSString stringWithFormat:@"ver=5.1.2|intercept=%d|gmaps=%@",
                                   shouldIntercept ? 1 : 0,
                                   normalizeBundlePathForToken(gmapsPath) ?: @"none"];
    NSString *savedStateToken = [[NSString stringWithContentsOfFile:kGmapsSyncStatePath encoding:NSUTF8StringEncoding error:nil]
                                 stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!gmapsIconMissing && savedStateToken.length > 0 && [savedStateToken isEqualToString:desiredStateToken]) {
        return YES; // Already synced & Google Maps icon is visible -> 0ms!
    }

    // If invoked from mobile UI process (uid != 0), delegate the lsd dictionary registration to root helper
    if (geteuid() != 0 && pindBin.length > 0) {
        spawnRoot(pindBin, @[@"--sync-gmaps-scheme"]);
        return YES;
    }

    // Re-check gmapsPath now that we are running as root (uid=0)
    if (!gmapsPath || gmapsPath.length == 0) {
        gmapsPath = findLocalGoogleMapsBundlePath();
        desiredStateToken = [NSString stringWithFormat:@"ver=5.1.2|intercept=%d|gmaps=%@",
                             shouldIntercept ? 1 : 0,
                             normalizeBundlePathForToken(gmapsPath) ?: @"none"];
    }

    // STRICT RULE: ONLY register Maps.app (com.google.Maps) — NEVER touch PinNhietDo.app!
    // Maps.app stays 100% visible on the iPhone 8 Home Screen 24/7, while PinNhietDo.app (already registered by TrollStore) never gets terminated!
    BOOL ok = YES;
    if (gmapsPath.length > 0) {
        ok = registerGoogleMapsBundleInLS(gmapsPath, shouldIntercept);
    }

    writeStringUnprotectedAtomically(desiredStateToken, kGmapsSyncStatePath);
    return ok;
}

BOOL forwardNavigationURLToLocalGoogleMaps(NSString *rawURLString) {
    if (!rawURLString || rawURLString.length == 0) return NO;

    if (!isGoogleMapsCurrentlyVisibleOnHomeScreen()) {
        forceRestoreGoogleMapsIconNow();
    }

    NSString *normalizedStr = [rawURLString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([normalizedStr.lowercaseString hasPrefix:@"pinmaprelay://"]) {
        normalizedStr = [@"comgooglemaps://" stringByAppendingString:[normalizedStr substringFromIndex:@"pinmaprelay://".length]];
    }

    NSURL *navURL = [NSURL URLWithString:normalizedStr];
    if (!navURL) {
        BOOL hasCoords = NO;
        double lat = 0.0, lng = 0.0;
        NSString *label = nil;
        if (parseNavigationTargetFromString(normalizedStr, &hasCoords, &lat, &lng, &label)) {
            NSString *destParam = hasCoords
                ? [NSString stringWithFormat:@"%.6f,%.6f", lat, lng]
                : ([label stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]] ?: @"");
            navURL = [NSURL URLWithString:[NSString stringWithFormat:@"comgooglemaps://?daddr=%@&directionsmode=driving", destParam]];
        }
    }
    if (!navURL) return NO;

    void *fbs = dlopen("/System/Library/PrivateFrameworks/FrontBoardServices.framework/FrontBoardServices", RTLD_LAZY);
    Class fbsOpenCls = NSClassFromString(@"FBSOpenApplicationService");
    Class fbsOptCls  = NSClassFromString(@"FBSOpenApplicationOptions");

    void (^fireFBSOpenWithURL)(void) = ^{
        if (!fbsOpenCls) return;
        @try {
            SEL epSel   = NSSelectorFromString(@"serviceWithDefaultShellEndpoint");
            SEL openSel = NSSelectorFromString(@"openApplication:withOptions:completion:");
            SEL optSel  = NSSelectorFromString(@"optionsWithDictionary:");
            if (![fbsOpenCls respondsToSelector:epSel]) return;
            id openSvc = ((id (*)(id, SEL))objc_msgSend)(fbsOpenCls, epSel);
            if (!openSvc || ![openSvc respondsToSelector:openSel]) return;

            NSMutableDictionary *optDict = [NSMutableDictionary dictionary];
            optDict[@"__PayloadURL"]        = navURL;
            optDict[@"__ActivateSuspended"] = @NO;
            optDict[@"__UnlockDevice"]      = @YES;
            optDict[@"__PromptUnlockDevice"]= @YES;
            if (fbs) {
                NSString * const *kPayload = (NSString * const *)dlsym(fbs, "FBSOpenApplicationOptionKeyPayloadURL");
                if (kPayload && *kPayload) {
                    optDict[*kPayload] = navURL;
                }
            }

            id fbsOpts = (fbsOptCls && [fbsOptCls respondsToSelector:optSel])
                ? ((id (*)(id, SEL, NSDictionary *))objc_msgSend)(fbsOptCls, optSel, optDict)
                : nil;
            ((void (*)(id, SEL, NSString *, id, id))objc_msgSend)(openSvc, openSel, @"com.google.Maps", fbsOpts, nil);
        } @catch (NSException *ex) {}
    };

    fireFBSOpenWithURL();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.42 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        if (!isAppCurrentlyForeground(@"com.google.Maps")) {
            launchAppByBundleID(@"com.google.Maps");
        }
        fireFBSOpenWithURL();
    });
    return YES;
}

static BOOL extractFirstLatLngPairFromString(NSString *str, double *outLat, double *outLng) {
    if (!str || str.length < 7) return NO;
    static NSRegularExpression *sCoordRx = nil;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        // Allow 1..15 decimal digits so React Native JS Number.toString() stripped trailing zeros (e.g. 21.03,105.8) match 100%!
        sCoordRx = [NSRegularExpression regularExpressionWithPattern:
            @"(-?\\d{1,2}\\.\\d{1,15})\\s*,\\s*(-?\\d{1,3}\\.\\d{1,15})"
            options:0 error:nil];
    });
    if (!sCoordRx) return NO;
    NSTextCheckingResult *m = [sCoordRx firstMatchInString:str options:0 range:NSMakeRange(0, str.length)];
    if (!m || m.numberOfRanges < 3) return NO;

    double lat = [[str substringWithRange:[m rangeAtIndex:1]] doubleValue];
    double lng = [[str substringWithRange:[m rangeAtIndex:2]] doubleValue];
    if (!isfinite(lat) || !isfinite(lng)) return NO;
    if (fabs(lat) > 90.0 || fabs(lng) > 180.0) return NO;
    if (fabs(lat) < 0.001 && fabs(lng) < 0.001) return NO;

    if (outLat) *outLat = lat;
    if (outLng) *outLng = lng;
    return YES;
}

static NSString *decodeURLQueryComponent(NSString *raw) {
    if (!raw || raw.length == 0) return @"";
    NSString *plusFixed = [raw stringByReplacingOccurrencesOfString:@"+" withString:@" "];
    NSString *decoded = [plusFixed stringByRemovingPercentEncoding];
    return [(decoded ?: plusFixed) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *encodeURIComponentStrict(NSString *raw) {
    if (!raw || raw.length == 0) return @"";
    static NSCharacterSet *sStrictSet = nil;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        NSMutableCharacterSet *cs = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
        [cs removeCharactersInString:@":/?#[]@!$&'()*+,;="];
        sStrictSet = [cs copy];
    });
    return [raw stringByAddingPercentEncodingWithAllowedCharacters:sStrictSet] ?: @"";
}

BOOL parseNavigationTargetFromString(NSString *rawInput,
                                     BOOL *outHasCoords,
                                     double *outLat,
                                     double *outLng,
                                     NSString * __strong *outQueryLabel) {
    if (outHasCoords)  *outHasCoords  = NO;
    if (outLat)        *outLat        = 0.0;
    if (outLng)        *outLng        = 0.0;
    if (outQueryLabel) *outQueryLabel = @"";

    if (!rawInput) return NO;
    NSString *trimmed = [rawInput stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 4) return NO;

    // 1. Handle Android-style google.navigation:q=... if ever pasted/tested
    if ([trimmed.lowercaseString hasPrefix:@"google.navigation:"]) {
        NSRange qRange = [trimmed rangeOfString:@"q=" options:NSCaseInsensitiveSearch];
        if (qRange.location != NSNotFound) {
            NSString *rest = [trimmed substringFromIndex:qRange.location + 2];
            NSRange amp = [rest rangeOfString:@"&"];
            if (amp.location != NSNotFound) rest = [rest substringToIndex:amp.location];
            NSString *dec = decodeURLQueryComponent(rest);
            double lat = 0.0, lng = 0.0;
            if (extractFirstLatLngPairFromString(dec, &lat, &lng)) {
                if (outHasCoords)  *outHasCoords  = YES;
                if (outLat)        *outLat        = lat;
                if (outLng)        *outLng        = lng;
                if (outQueryLabel) *outQueryLabel = [NSString stringWithFormat:@"%.6f, %.6f", lat, lng];
                return YES;
            } else if (dec.length >= 3) {
                if (outQueryLabel) *outQueryLabel = dec;
                return YES;
            }
        }
    }

    // 2. Parse URL query parameters manually FIRST (resilient to unescaped '|', spaces, or raw Vietnamese UTF-8
    //    where NSURLComponents returns nil!), then enrich with NSURLComponents if valid.
    NSMutableDictionary<NSString *, NSString *> *qMap = [NSMutableDictionary dictionary];
    NSRange qMark = [trimmed rangeOfString:@"?"];
    if (qMark.location != NSNotFound && qMark.location + 1 < trimmed.length) {
        NSString *rawQuery = [trimmed substringFromIndex:qMark.location + 1];
        NSRange hashRange = [rawQuery rangeOfString:@"#"];
        if (hashRange.location != NSNotFound) {
            rawQuery = [rawQuery substringToIndex:hashRange.location];
        }
        NSArray<NSString *> *pairs = [rawQuery componentsSeparatedByString:@"&"];
        for (NSString *pair in pairs) {
            NSRange eq = [pair rangeOfString:@"="];
            if (eq.location != NSNotFound && eq.location > 0 && eq.location + 1 < pair.length) {
                NSString *k = [[[pair substringToIndex:eq.location] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
                NSString *v = decodeURLQueryComponent([pair substringFromIndex:eq.location + 1]);
                if (k.length > 0 && v.length > 0 && !qMap[k]) {
                    qMap[k] = v;
                }
            }
        }
    }

    NSURLComponents *comp = [NSURLComponents componentsWithString:trimmed];
    if (comp) {
        for (NSURLQueryItem *item in comp.queryItems) {
            if (item.name.length > 0 && item.value.length > 0) {
                NSString *k = item.name.lowercaseString;
                if (!qMap[k]) {
                    qMap[k] = [[item.value stringByReplacingOccurrencesOfString:@"+" withString:@" "]
                               stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                }
            }
        }
    }

    if (qMap.count > 0) {
        // Strict destination priority (never pick saddr / driver origin!)
        NSArray<NSString *> *destKeys = @[@"daddr", @"destination", @"to", @"q", @"query", @"ll", @"sll", @"center", @"coord", @"target"];
        for (NSString *dk in destKeys) {
            NSString *val = qMap[dk];
            if (!val || val.length == 0) continue;
            NSString *cleanVal = [val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if ([cleanVal.lowercaseString hasPrefix:@"loc:"]) {
                cleanVal = [[cleanVal substringFromIndex:4] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            }
            double lat = 0.0, lng = 0.0;
            if (extractFirstLatLngPairFromString(cleanVal, &lat, &lng)) {
                if (outHasCoords)  *outHasCoords  = YES;
                if (outLat)        *outLat        = lat;
                if (outLng)        *outLng        = lng;
                if (outQueryLabel) *outQueryLabel = [NSString stringWithFormat:@"%.6f, %.6f", lat, lng];
                return YES;
            }
            if (cleanVal.length >= 3) {
                if (outQueryLabel) *outQueryLabel = cleanVal;
                return YES;
            }
        }
    }

    // 2B. Check URL path for /maps/dir/<origin>/<dest> or /@lat,lng (works even when comp == nil)
    NSString *pathPart = comp.path;
    if (!pathPart || pathPart.length == 0) {
        NSString *noQuery = (qMark.location != NSNotFound) ? [trimmed substringToIndex:qMark.location] : trimmed;
        NSRange schemeSep = [noQuery rangeOfString:@"://"];
        if (schemeSep.location != NSNotFound) {
            NSString *afterScheme = [noQuery substringFromIndex:schemeSep.location + 3];
            NSRange firstSlash = [afterScheme rangeOfString:@"/"];
            if (firstSlash.location != NSNotFound) {
                pathPart = [afterScheme substringFromIndex:firstSlash.location];
            }
        }
    }
    if (pathPart.length > 0) {
        if ([pathPart.lowercaseString containsString:@"/dir/"]) {
            NSArray<NSString *> *segs = [pathPart componentsSeparatedByString:@"/"];
            for (NSInteger idx = (NSInteger)segs.count - 1; idx >= 0; idx--) {
                NSString *seg = decodeURLQueryComponent(segs[(NSUInteger)idx]);
                if (seg.length == 0 || [seg.lowercaseString isEqualToString:@"dir"] || [seg hasPrefix:@"@"]) continue;
                double lat = 0.0, lng = 0.0;
                if (extractFirstLatLngPairFromString(seg, &lat, &lng)) {
                    if (outHasCoords)  *outHasCoords  = YES;
                    if (outLat)        *outLat        = lat;
                    if (outLng)        *outLng        = lng;
                    if (outQueryLabel) *outQueryLabel = [NSString stringWithFormat:@"%.6f, %.6f", lat, lng];
                    return YES;
                }
            }
        }
        NSRange atRange = [pathPart rangeOfString:@"@"];
        if (atRange.location != NSNotFound) {
            NSString *afterAt = [pathPart substringFromIndex:atRange.location + 1];
            double lat = 0.0, lng = 0.0;
            if (extractFirstLatLngPairFromString(afterAt, &lat, &lng)) {
                if (outHasCoords)  *outHasCoords  = YES;
                if (outLat)        *outLat        = lat;
                if (outLng)        *outLng        = lng;
                if (outQueryLabel) *outQueryLabel = [NSString stringWithFormat:@"%.6f, %.6f", lat, lng];
                return YES;
            }
        }
    }

    // 3. Direct coordinate pair or plain address text (explicitly strip saddr=... / origin=... so we never grab driver origin!)
    NSString *scrubbed = trimmed;
    BOOL extractedExplicitDest = NO;
    for (NSString *marker in @[@"daddr=", @"destination="]) {
        NSRange mPos = [scrubbed rangeOfString:marker options:NSCaseInsensitiveSearch];
        if (mPos.location != NSNotFound) {
            scrubbed = [scrubbed substringFromIndex:mPos.location + marker.length];
            NSRange amp = [scrubbed rangeOfString:@"&"];
            if (amp.location != NSNotFound) scrubbed = [scrubbed substringToIndex:amp.location];
            scrubbed = decodeURLQueryComponent(scrubbed);
            extractedExplicitDest = YES;
            break;
        }
    }
    if (!extractedExplicitDest && [scrubbed rangeOfString:@"://"].location != NSNotFound) {
        // Strip saddr=... / origin=... segments if present before scanning for raw lat,lng
        NSRegularExpression *originRx = [NSRegularExpression regularExpressionWithPattern:@"(?i)(?:saddr|origin)=[^&#]*" options:0 error:nil];
        if (originRx) {
            scrubbed = [originRx stringByReplacingMatchesInString:scrubbed options:0 range:NSMakeRange(0, scrubbed.length) withTemplate:@""];
        }
    }

    double directLat = 0.0, directLng = 0.0;
    if (extractFirstLatLngPairFromString(scrubbed, &directLat, &directLng)) {
        if (outHasCoords)  *outHasCoords  = YES;
        if (outLat)        *outLat        = directLat;
        if (outLng)        *outLng        = directLng;
        if (outQueryLabel) *outQueryLabel = [NSString stringWithFormat:@"%.6f, %.6f", directLat, directLng];
        return YES;
    }

    if (extractedExplicitDest && scrubbed.length >= 3) {
        if (outQueryLabel) *outQueryLabel = scrubbed;
        return YES;
    }

    if (![trimmed containsString:@"://"] && trimmed.length >= 5) {
        if (outQueryLabel) *outQueryLabel = trimmed;
        return YES;
    }

    return NO;
}

static volatile int32_t sMapRelayInFlightCount = 0;

BOOL isMapRelayInFlight(void) {
    return (__sync_fetch_and_add(&sMapRelayInFlightCount, 0) > 0);
}

static NSURLSession *sharedMapRelayURLSession(void) {
    static NSURLSession *sSess = nil;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        NSURLSessionConfiguration *sc = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        sc.timeoutIntervalForRequest  = 2.8;
        sc.timeoutIntervalForResource = 3.8;
        sc.waitsForConnectivity       = NO;
        sc.HTTPMaximumConnectionsPerHost = 3;
        sc.HTTPShouldUsePipelining    = YES;
        sc.requestCachePolicy         = NSURLRequestReloadIgnoringLocalCacheData;
        // Zero RAM overhead for cache/cookies/credentials inside daemon & helper
        sc.URLCache                   = nil;
        sc.HTTPCookieStorage          = nil;
        sc.URLCredentialStorage       = nil;
        sSess = [NSURLSession sessionWithConfiguration:sc];
    });
    return sSess;
}

static NSLock *dohCacheLock(void) {
    static NSLock *sLock = nil;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        sLock = [[NSLock alloc] init];
    });
    return sLock;
}

static NSMutableDictionary<NSString *, NSString *> *sDoHIPCache = nil;
static NSMutableDictionary<NSString *, NSNumber *> *sDoHTimeCache = nil;
static double sSystemDNSBypassUntilEpoch = 0.0;

static NSString *resolveHostIPv4ViaCloudflareDoH(NSString *domain, NSString *fallbackIP) {
    NSString *hostKey = (domain.length > 0) ? domain.lowercaseString : @"ntfy.sh";
    double now = [[NSDate date] timeIntervalSince1970];

    NSLock *lk = dohCacheLock();
    [lk lock];
    if (!sDoHIPCache) {
        sDoHIPCache   = [NSMutableDictionary dictionaryWithCapacity:4];
        sDoHTimeCache = [NSMutableDictionary dictionaryWithCapacity:4];
    }
    NSString *cachedIP = sDoHIPCache[hostKey];
    double cachedAt    = [sDoHTimeCache[hostKey] doubleValue];
    [lk unlock];

    if (cachedIP.length >= 7 && (now - cachedAt) < 600.0) {
        return cachedIP;
    }

    // Queries literal 1.1.1.1 over HTTPS (zero local DNS lookup!) when iOS 16 mDNSResponder is poisoned on Hotspot
    NSString *qUrl = [NSString stringWithFormat:@"https://1.1.1.1/dns-query?name=%@&type=A", hostKey];
    NSURL *dohURL = [NSURL URLWithString:qUrl];
    if (!dohURL) return cachedIP.length >= 7 ? cachedIP : fallbackIP;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:dohURL
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:1.3];
    [req setValue:@"application/dns-json" forHTTPHeaderField:@"Accept"];

    __block NSString *resolvedIP = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [sharedMapRelayURLSession() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (data && !err) {
            NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *ans = [json isKindOfClass:[NSDictionary class]] ? json[@"Answer"] : nil;
            if ([ans isKindOfClass:[NSArray class]]) {
                for (NSDictionary *rec in ans) {
                    if ([rec isKindOfClass:[NSDictionary class]] && [rec[@"type"] intValue] == 1) {
                        NSString *ip = rec[@"data"];
                        if ([ip isKindOfClass:[NSString class]] && ip.length >= 7) {
                            resolvedIP = ip;
                            break;
                        }
                    }
                }
            }
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC))) != 0) {
        [task cancel];
    }

    if (resolvedIP.length >= 7) {
        [lk lock];
        sDoHIPCache[hostKey]   = resolvedIP;
        sDoHTimeCache[hostKey] = @(now);
        [lk unlock];
        return resolvedIP;
    }
    return cachedIP.length >= 7 ? cachedIP : fallbackIP;
}

static NSString *resolveNtfyIPv4ViaCloudflareDoH(void) {
    return resolveHostIPv4ViaCloudflareDoH(@"ntfy.sh", @"159.203.148.75");
}

static NSString *resolveBarkIPv4ViaCloudflareDoH(void) {
    return resolveHostIPv4ViaCloudflareDoH(@"api.day.app", @"43.155.109.24");
}

static BOOL postBarkRequestSynchronously(NSString *endpointURLString,
                                         NSString *hostHeaderOverride,
                                         NSData *jsonBody,
                                         NSError * __strong *outError) {
    NSURL *url = [NSURL URLWithString:endpointURLString];
    if (!url || !jsonBody) return NO;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:2.5];
    req.HTTPMethod = @"POST";
    req.HTTPBody   = jsonBody;
    [req setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    if (hostHeaderOverride.length > 0) {
        [req setValue:hostHeaderOverride forHTTPHeaderField:@"Host"];
    }

    __block BOOL success = NO;
    __block NSError *reqErr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [sharedMapRelayURLSession() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)resp : nil;
        if (!err && http && http.statusCode >= 200 && http.statusCode < 300) {
            success = YES;
        } else {
            reqErr = err;
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.7 * NSEC_PER_SEC))) != 0) {
        [task cancel];
    }
    if (outError) *outError = reqErr;
    return success;
}

static BOOL postBarkPayloadSynchronously(NSString *barkKeyOrURL,
                                         NSString *title,
                                         NSString *body,
                                         NSString *openURLString,
                                         BOOL *outUsedDirectIP,
                                         NSError * __strong *outError) {
    if (outUsedDirectIP) *outUsedDirectIP = NO;
    NSString *clean = sanitizeBarkKeyOrURL(barkKeyOrURL);
    if (clean.length < 6) return NO;

    NSString *endpointURL = nil;
    NSString *deviceKeyOnly = clean;
    BOOL isOfficialDayApp = YES;

    if ([clean hasPrefix:@"http://"] || [clean hasPrefix:@"https://"]) {
        endpointURL = clean;
        isOfficialDayApp = ([clean.lowercaseString rangeOfString:@"://api.day.app/"].location != NSNotFound);
        NSArray<NSString *> *segs = [clean componentsSeparatedByString:@"/"];
        if (segs.count > 0) {
            deviceKeyOnly = [segs lastObject] ?: clean;
        }
    } else {
        endpointURL = [NSString stringWithFormat:@"https://api.day.app/%@", clean];
    }

    BOOL isTelURL = [openURLString hasPrefix:@"tel:"];
    NSString *copyPhone = isTelURL
        ? [[openURLString stringByReplacingOccurrencesOfString:@"tel://" withString:@""]
           stringByReplacingOccurrencesOfString:@"tel:" withString:@""]
        : nil;

    NSMutableDictionary *barkDict = [@{
        @"device_key": deviceKeyOnly ?: @"",
        @"title":      title ?: @"Xanh SM -> Mở Google Maps",
        @"body":       body ?: @"Chạm để mở Google Maps chỉ đường ngay",
        @"url":        openURLString ?: @"",
        @"group":      isTelURL ? @"XanhSM-Call" : @"XanhSM",
        @"level":      @"timeSensitive",
        @"sound":      isTelURL ? @"bell" : @"minuet",
        @"isArchive":  @"1"
    } mutableCopy];
    if (copyPhone.length >= 8) {
        barkDict[@"copy"] = copyPhone;
    }
    NSData *barkData = [NSJSONSerialization dataWithJSONObject:barkDict options:0 error:nil];
    if (!barkData) return NO;

    double now = [[NSDate date] timeIntervalSince1970];
    BOOL preferDirectIP = (isOfficialDayApp && deviceKeyOnly.length >= 6 && now < sSystemDNSBypassUntilEpoch);

    NSError *err = nil;
    BOOL ok = NO;
    if (preferDirectIP) {
        NSString *barkIP = resolveBarkIPv4ViaCloudflareDoH();
        NSString *fallbackURL = [NSString stringWithFormat:@"http://%@/%@", barkIP, deviceKeyOnly];
        ok = postBarkRequestSynchronously(fallbackURL, @"api.day.app", barkData, &err);
        if (ok && outUsedDirectIP) {
            *outUsedDirectIP = YES;
        }
    }
    if (!ok) {
        ok = postBarkRequestSynchronously(endpointURL, nil, barkData, &err);
    }
    if (!ok && !preferDirectIP && isOfficialDayApp && deviceKeyOnly.length >= 6) {
        NSString *barkIP = resolveBarkIPv4ViaCloudflareDoH();
        NSString *fallbackURL = [NSString stringWithFormat:@"http://%@/%@", barkIP, deviceKeyOnly];
        ok = postBarkRequestSynchronously(fallbackURL, @"api.day.app", barkData, &err);
        if (ok) {
            sSystemDNSBypassUntilEpoch = [[NSDate date] timeIntervalSince1970] + 180.0;
            if (outUsedDirectIP) *outUsedDirectIP = YES;
        }
    }
    if (outError) *outError = err;
    return ok;
}

static BOOL postNtfyPayloadSynchronously(NSString *urlString,
                                         NSString *hostHeaderOverride,
                                         NSString *clickURL,
                                         NSData *jsonBody,
                                         NSError * __strong *outError) {
    NSURL *url = [NSURL URLWithString:urlString];
    if (!url || !jsonBody) return NO;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:2.8];
    req.HTTPMethod = @"POST";
    req.HTTPBody   = jsonBody;
    [req setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"Xanh SM -> Mo Google Maps"       forHTTPHeaderField:@"Title"];
    [req setValue:@"5"                               forHTTPHeaderField:@"Priority"];
    [req setValue:@"motorcycle,round_pushpin"        forHTTPHeaderField:@"Tags"];
    if (clickURL.length > 0) {
        [req setValue:clickURL forHTTPHeaderField:@"Click"];
        NSString *safeActionURL = [clickURL stringByReplacingOccurrencesOfString:@"'" withString:@"%27"];
        [req setValue:[NSString stringWithFormat:@"view, Mo Google Maps Xe May, '%@', clear=true", safeActionURL]
   forHTTPHeaderField:@"Actions"];
    }
    if (hostHeaderOverride.length > 0) {
        [req setValue:hostHeaderOverride forHTTPHeaderField:@"Host"];
    }

    __block BOOL success = NO;
    __block NSError *reqErr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [sharedMapRelayURLSession() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)resp : nil;
        if (!err && http && http.statusCode >= 200 && http.statusCode < 300) {
            success = YES;
        } else {
            reqErr = err;
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC))) != 0) {
        [task cancel];
    }
    if (outError) *outError = reqErr;
    return success;
}

static void dispatchMapRelayPayloadWithNonceAsync(double lat,
                                                  double lng,
                                                  BOOL hasCoords,
                                                  NSString *queryLabel,
                                                  NSString *sourceTag,
                                                  NSString *explicitNonce,
                                                  FilterConfig *config,
                                                  void (^completion)(BOOL ok, NSString *detail)) {
    FilterConfig *cfg = config ?: [FilterConfig loadFromDisk];
    NSString *topic = sanitizeMapRelayTopic(cfg.mapRelayTopic);
    if (topic.length < 4) {
        topic = generateRandomMapRelayTopic();
        cfg.mapRelayTopic = topic;
        [cfg saveToDiskAndNotify:NO];
    }
    NSString *barkKey = sanitizeBarkKeyOrURL(cfg.mapRelayBarkKey);

    __sync_add_and_fetch(&sMapRelayInFlightCount, 1);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        @try {
            NSString *rawCoordPair = [NSString stringWithFormat:@"%.6f,%.6f", lat, lng];
            NSString *encodedQuery = encodeURIComponentStrict(queryLabel ?: @"");
            NSString *destWebParam = hasCoords
                ? [NSString stringWithFormat:@"%.6f%%2C%.6f", lat, lng]
                : encodedQuery;
            NSString *destNativeParam = hasCoords ? rawCoordPair : encodedQuery;
            NSString *humanLabel = hasCoords
                ? [NSString stringWithFormat:@"%.6f, %.6f", lat, lng]
                : (queryLabel ?: @"Điểm đến");

            NSString *gmapsWebURL = [NSString stringWithFormat:
                @"https://www.google.com/maps/dir/?api=1&destination=%@&travelmode=two-wheeler", destWebParam];
            NSString *androidNavURI = [NSString stringWithFormat:
                @"google.navigation:q=%@&mode=l", destNativeParam];
            NSString *iosNavURI = [NSString stringWithFormat:
                @"comgooglemaps://?daddr=%@&directionsmode=driving", destNativeParam];

            uint64_t tsMs = (uint64_t)([[NSDate date] timeIntervalSince1970] * 1000.0);
            NSString *nonce = (explicitNonce.length > 0)
                ? explicitNonce
                : [NSString stringWithFormat:@"%llu-%u", tsMs, arc4random_uniform(999999)];

            NSDictionary *payload = @{
                @"v":          @(1),
                @"id":         nonce,
                @"hasCoords":  @(hasCoords),
                @"lat":        @(hasCoords ? lat : 0.0),
                @"lng":        @(hasCoords ? lng : 0.0),
                @"label":      humanLabel,
                @"source":     sourceTag ?: @"XanhSM",
                @"gmapsUrl":   gmapsWebURL,
                @"androidUri": androidNavURI,
                @"iosUri":     iosNavURI,
                @"ts":         @(tsMs)
            };
            NSData *jsonData = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];

            __block BOOL barkSentOK = NO;
            __block BOOL barkUsedDirectIP = NO;
            __block NSError *barkErr = nil;

            __block BOOL ntfySentOK = NO;
            __block BOOL ntfyUsedDirectIP = NO;
            __block NSError *ntfyErr = nil;

            dispatch_group_t grp = dispatch_group_create();

            // 1. Instant 0.2s Apple APNs Push via Bark (if configured for iOS receiver)
            if (barkKey.length >= 6) {
                dispatch_group_async(grp, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                    NSString *barkTitle = @"Xanh SM -> Mở Google Maps";
                    NSString *barkBody  = [NSString stringWithFormat:@"Chạm mở chỉ đường: %@", humanLabel];
                    BOOL usedIP = NO;
                    NSError *bErr = nil;
                    barkSentOK = postBarkPayloadSynchronously(barkKey, barkTitle, barkBody, iosNavURI, &usedIP, &bErr);
                    barkUsedDirectIP = usedIP;
                    barkErr = bErr;
                });
            }

            // 2. Dual-path ntfy.sh Push (Web SSE + Android MacroDroid + iOS backup)
            dispatch_group_async(grp, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
                NSString *primaryURL = [NSString stringWithFormat:@"https://ntfy.sh/%@", topic];
                NSError *nErr = nil;
                BOOL ok = NO;
                double now = [[NSDate date] timeIntervalSince1970];
                BOOL preferDirectIP = (now < sSystemDNSBypassUntilEpoch);
                if (preferDirectIP) {
                    NSString *directIP = resolveNtfyIPv4ViaCloudflareDoH();
                    NSString *fallbackURL = [NSString stringWithFormat:@"http://%@/%@", directIP, topic];
                    ok = postNtfyPayloadSynchronously(fallbackURL, @"ntfy.sh", gmapsWebURL, jsonData, &nErr);
                    if (ok) {
                        ntfyUsedDirectIP = YES;
                    }
                }
                if (!ok) {
                    ok = postNtfyPayloadSynchronously(primaryURL, nil, gmapsWebURL, jsonData, &nErr);
                }
                if (!ok && !preferDirectIP) {
                    NSString *directIP = resolveNtfyIPv4ViaCloudflareDoH();
                    NSString *fallbackURL = [NSString stringWithFormat:@"http://%@/%@", directIP, topic];
                    ok = postNtfyPayloadSynchronously(fallbackURL, @"ntfy.sh", gmapsWebURL, jsonData, &nErr);
                    if (ok) {
                        sSystemDNSBypassUntilEpoch = [[NSDate date] timeIntervalSince1970] + 180.0;
                        ntfyUsedDirectIP = YES;
                    }
                }
                ntfySentOK = ok;
                ntfyErr = nErr;
            });

            dispatch_group_wait(grp, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.2 * NSEC_PER_SEC)));

            BOOL sentOK = (barkSentOK || ntfySentOK);
            BOOL usedDirectIP = (barkUsedDirectIP || ntfyUsedDirectIP);
            NSError *netErr = barkErr ?: ntfyErr;

            double doneEpoch = [[NSDate date] timeIntervalSince1970];
            RuntimeDaemonState *st = [RuntimeDaemonState loadState];
            if (sentOK) {
                NSString *viaTag = (barkSentOK && ntfySentOK)
                    ? @"Bark + Ntfy"
                    : (barkSentOK ? @"Bark 0.2s" : (usedDirectIP ? @"Xuyên DNS" : @"OK"));
                st.lastRelayedSummary = [NSString stringWithFormat:@"%@ (%@)", humanLabel, viaTag];
                st.lastRelayedEpoch   = doneEpoch;
                [st saveStateAndNotify:YES];
                appendDaemonLog(@"[BẮN MAP %@] %@ -> %@ (Kênh '%@')%@",
                                sourceTag ?: @"XanhSM",
                                humanLabel,
                                viaTag,
                                topic,
                                usedDirectIP ? @" [Xuyên DNS]" : @"");
            } else {
                appendDaemonLog(@"[LỖI BẮN MAP] Chưa gửi được '%@' (Kiểm tra Wi-Fi/4G trên iPhone 8: %@)",
                                humanLabel,
                                netErr.localizedDescription ?: @"Mất kết nối");
                notify_post(kNotifyStatsUpdated);
            }

            if (completion) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(sentOK, humanLabel);
                });
            }
        } @finally {
            __sync_sub_and_fetch(&sMapRelayInFlightCount, 1);
        }
    });
}

void dispatchMapRelayPayloadAsync(double lat,
                                  double lng,
                                  BOOL hasCoords,
                                  NSString *queryLabel,
                                  NSString *sourceTag,
                                  FilterConfig *config,
                                  void (^completion)(BOOL ok, NSString *detail)) {
    dispatchMapRelayPayloadWithNonceAsync(lat, lng, hasCoords, queryLabel, sourceTag, nil, config, completion);
}

void dispatchPhoneCallBarkRelayAsync(NSString *normalizedPhone,
                                     NSString *actorLabel,
                                     NSString *serviceTitle,
                                     NSString *orderId,
                                     FilterConfig *config) {
    NSString *phone = [normalizedPhone isKindOfClass:[NSString class]]
        ? [normalizedPhone stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : @"";
    if (phone.length < 8) return;

    FilterConfig *cfg = config ?: [FilterConfig loadFromDisk];
    if (!cfg.autoRelayPhoneToBark) return;

    NSString *barkKey = sanitizeBarkKeyOrURL(cfg.mapRelayBarkKey);
    if (barkKey.length < 6) return;

    NSString *svcCopy   = (serviceTitle.length > 0) ? [serviceTitle copy] : @"Xanh SM";
    NSString *actorCopy = (actorLabel.length > 0) ? [actorLabel copy] : @"Khách";
    NSString *oidShort  = (orderId.length >= 6) ? [orderId substringFromIndex:(orderId.length - 6)] : (orderId ?: @"-");

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        NSString *telURI    = [NSString stringWithFormat:@"tel://%@", phone];
        NSString *barkTitle = [NSString stringWithFormat:@"Gọi Khách • %@", svcCopy];
        NSString *barkBody  = [NSString stringWithFormat:@"%@ (%@) — Chạm để gọi bằng SIM iPhone 16!", phone, actorCopy];
        BOOL usedIP = NO;
        NSError *bErr = nil;
        BOOL ok = postBarkPayloadSynchronously(barkKey, barkTitle, barkBody, telURI, &usedIP, &bErr);
        if (ok) {
            appendDaemonLog(@"[BARK SĐT] Đã đẩy %@ (%@ | id=..%@) sang iPhone 16%@ — 1 chạm gọi ngay!",
                            phone,
                            actorCopy,
                            oidShort,
                            usedIP ? @" [Xuyên DNS]" : @"");
        } else {
            appendDaemonLog(@"[LỖI BARK SĐT] Không đẩy được %@: %@",
                            phone,
                            bErr.localizedDescription ?: @"Kiểm tra Key Bark / mạng");
        }
        notify_post(kNotifyStatsUpdated);
    });
}

static NSString *extractBarkKeyCandidateFromNtfyJSONLines(NSData *rawData) {
    if (!rawData || rawData.length == 0) return nil;
    NSString *text = [[NSString alloc] initWithData:rawData encoding:NSUTF8StringEncoding];
    if (!text || text.length == 0) return nil;

    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSInteger i = (NSInteger)lines.count - 1; i >= 0; i--) {
        NSString *line = [lines[(NSUInteger)i] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length < 6) continue;

        NSData *lineData = [line dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *evt = lineData ? [NSJSONSerialization JSONObjectWithData:lineData options:0 error:nil] : nil;
        if (![evt isKindOfClass:[NSDictionary class]]) continue;

        NSString *msgStr = [evt[@"message"] isKindOfClass:[NSString class]] ? evt[@"message"] : nil;
        if (!msgStr || msgStr.length < 4) continue;

        // 1. Check if message is JSON {"type":"bark_sync","barkKey":"..."}
        NSData *msgData = [msgStr dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *inner = msgData ? [NSJSONSerialization JSONObjectWithData:msgData options:0 error:nil] : nil;
        if ([inner isKindOfClass:[NSDictionary class]]) {
            NSString *rawKey = [inner[@"barkKey"] isKindOfClass:[NSString class]] ? inner[@"barkKey"] : nil;
            if (rawKey.length >= 6) {
                NSString *clean = sanitizeBarkKeyOrURL(rawKey);
                if (clean.length >= 6) return clean;
            }
        }

        // 2. Or if user sent raw Bark URL / "BARK:<key>" to the ntfy topic
        if ([msgStr.lowercaseString containsString:@"api.day.app/"] ||
            [msgStr.lowercaseString hasPrefix:@"bark:"]) {
            NSString *stripped = [msgStr.lowercaseString hasPrefix:@"bark:"]
                ? [msgStr substringFromIndex:5]
                : msgStr;
            NSString *clean = sanitizeBarkKeyOrURL(stripped);
            if (clean.length >= 6) return clean;
        }
    }
    return nil;
}

void fetchBarkKeyFromNtfyTopicAsync(NSString *topic,
                                    void (^completion)(NSString *foundBarkKey, NSString *detail)) {
    NSString *cleanTopic = sanitizeMapRelayTopic(topic);
    if (cleanTopic.length < 4) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, @"Mã kênh chưa hợp lệ");
            });
        }
        return;
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        NSString *pollURLStr = [NSString stringWithFormat:@"https://ntfy.sh/%@/json?poll=1&since=12h", cleanTopic];
        __block NSData *respData = nil;
        __block NSError *respErr = nil;

        void (^runFetch)(NSString *, NSString *) = ^(NSString *uStr, NSString *hostHdr) {
            NSURL *u = [NSURL URLWithString:uStr];
            if (!u) return;
            NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u
                                                               cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                           timeoutInterval:3.2];
            req.HTTPMethod = @"GET";
            if (hostHdr.length > 0) {
                [req setValue:hostHdr forHTTPHeaderField:@"Host"];
            }
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            NSURLSessionDataTask *task = [sharedMapRelayURLSession() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
                NSHTTPURLResponse *http = [resp isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)resp : nil;
                if (!err && http && http.statusCode >= 200 && http.statusCode < 300 && data.length > 0) {
                    respData = data;
                } else {
                    respErr = err;
                }
                dispatch_semaphore_signal(sem);
            }];
            [task resume];
            if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC))) != 0) {
                [task cancel];
            }
        };

        runFetch(pollURLStr, nil);
        if (!respData) {
            NSString *directIP = resolveNtfyIPv4ViaCloudflareDoH();
            NSString *fallbackURL = [NSString stringWithFormat:@"http://%@/%@/json?poll=1&since=12h", directIP, cleanTopic];
            runFetch(fallbackURL, @"ntfy.sh");
        }

        NSString *foundKey = extractBarkKeyCandidateFromNtfyJSONLines(respData);
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (foundKey.length >= 6) {
                    completion(foundKey, @"Đã nhận Key Bark từ Máy 2!");
                } else if (!respData && respErr) {
                    completion(nil, [NSString stringWithFormat:@"Lỗi mạng: %@", respErr.localizedDescription]);
                } else {
                    completion(nil, @"Chưa thấy Key Bark nào gửi trên kênh này. Hãy mở trang Map trên iPhone 2 -> Dán link Bark -> Bấm 'Gửi Key Bark Sang iPhone 8'!");
                }
            });
        }
    });
}

void processPendingMapRelayQueueIfAny(FilterConfig *config) {
    const char *cPath = [kMapRelayQueuePath fileSystemRepresentation];
    if (!cPath || access(cPath, F_OK) != 0) return;

    NSDictionary *q = readDictSafelyWithRetry(kMapRelayQueuePath);
    if (!q || ![q isKindOfClass:[NSDictionary class]]) {
        unlink(cPath);
        return;
    }

    double now = [[NSDate date] timeIntervalSince1970];
    double claimAfter = [q[@"claimAfterEpoch"] doubleValue];
    if (claimAfter > 0.0 && now < claimAfter) {
        // Primary in-app relay is still in flight; leave backup intact in case app gets suspended
        return;
    }

    unlink(cPath);

    double qEpoch = [q[@"epoch"] doubleValue];
    if (qEpoch > 0.0 && fabs(now - qEpoch) > 30.0) {
        return; // Expired stale item
    }

    BOOL hasCoords  = [q[@"hasCoords"] boolValue];
    double lat      = [q[@"lat"] doubleValue];
    double lng      = [q[@"lng"] doubleValue];
    NSString *label = [q[@"label"] isKindOfClass:[NSString class]] ? q[@"label"] : @"";
    NSString *src   = [q[@"source"] isKindOfClass:[NSString class]] ? q[@"source"] : @"XanhSM";
    NSString *nonce = [q[@"nonce"] isKindOfClass:[NSString class]] ? q[@"nonce"] : nil;

    if (!hasCoords && label.length == 0) return;
    dispatchMapRelayPayloadWithNonceAsync(lat, lng, hasCoords, label, src, nonce, config, nil);
}

static BOOL looksLikeThirdPartyBundleID(NSString *candidate) {
    if (![candidate isKindOfClass:[NSString class]] || candidate.length < 5) return NO;
    if ([candidate rangeOfString:@"."].location == NSNotFound) return NO;
    if ([candidate rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) return NO;
    if ([candidate isEqualToString:kAppBundleID]) return NO;
    if ([candidate hasPrefix:@"com.apple."]) return NO;
    return YES;
}

NSString *resolveEffectiveDriverBundleID(NSString *configuredBid, NSString *callerSourceTag) {
    // Priority 1: Exact calling application bundle ID provided by iOS UIApplicationOpenURLOptionsSourceApplicationKey (e.g. vn.gsm.md)
    if (looksLikeThirdPartyBundleID(callerSourceTag)) {
        return callerSourceTag;
    }

    // Priority 2: Auto-detected installed Green SM Driver (vn.gsm.md in v3.18.0)
    InstalledAppInfo *det = autoDetectDriverApp();
    if (configuredBid.length > 0) {
        if (!det || [det.bundleID isEqualToString:configuredBid]) {
            return configuredBid;
        }
        // Check if configuredBid is actually installed on device
        for (InstalledAppInfo *app in listInstalledUserApps()) {
            if ([app.bundleID isEqualToString:configuredBid]) {
                return configuredBid;
            }
        }
    }

    if (det && det.bundleID.length > 0) {
        return det.bundleID;
    }
    if (configuredBid.length > 0) {
        return configuredBid;
    }
    return @"vn.gsm.md";
}

void returnToDriverAppReliably(NSString *configuredBid, NSString *callerSourceTag) {
    static NSString *sActiveTargetBid      = nil;
    static BOOL      sLoopRunning          = NO;
    static double    sLastRootHelperEpoch  = 0.0;

    NSString *resolvedBid = resolveEffectiveDriverBundleID(configuredBid, callerSourceTag);
    if (resolvedBid.length == 0) return;

    double now = [[NSDate date] timeIntervalSince1970];
    BOOL shouldSpawnRootHelper = NO;

    @synchronized ([FilterConfig class]) {
        if (looksLikeThirdPartyBundleID(callerSourceTag) || sActiveTargetBid.length == 0) {
            sActiveTargetBid = [resolvedBid copy];
        }
        if (geteuid() != 0 && fabs(now - sLastRootHelperEpoch) > 0.85) {
            sLastRootHelperEpoch = now;
            shouldSpawnRootHelper = YES;
        }
        if (sLoopRunning) {
            if (shouldSpawnRootHelper) {
                NSString *pindBin = resolveLiveAppPindBinaryPath();
                if (pindBin.length > 0) {
                    spawnRoot(pindBin, @[@"--return-to-app", sActiveTargetBid]);
                }
            }
            return;
        }
        sLoopRunning = YES;
    }

    if (shouldSpawnRootHelper) {
        NSString *pindBin = resolveLiveAppPindBinaryPath();
        if (pindBin.length > 0) {
            spawnRoot(pindBin, @[@"--return-to-app", resolvedBid]);
        }
    }

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        // SpringBoard's incoming openURL transition (vn.gsm.md -> PinNhietDo) takes ~400-550ms on iPhone 8.
        // Retry across 0.16s .. 2.60s and only stop once vn.gsm.md is Foreground AND PinNhietDo is Backgrounded!
        const useconds_t delaysUs[7] = { 160000, 260000, 320000, 380000, 420000, 480000, 550000 };
        for (int i = 0; i < 7; i++) {
            usleep(delaysUs[i]);
            if (isDeviceScreenLocked()) break;

            NSString *targetBid = nil;
            @synchronized ([FilterConfig class]) {
                targetBid = sActiveTargetBid ?: resolvedBid;
            }
            if (targetBid.length == 0) break;

            if (i >= 1 && isDriverAppTrulyFrontmostAndOursBackgrounded(targetBid)) {
                break;
            }
            launchAppByBundleID(targetBid);
            if (isDriverAppTrulyFrontmostAndOursBackgrounded(targetBid)) {
                break;
            }
        }
        @synchronized ([FilterConfig class]) {
            sLoopRunning = NO;
        }
    });
}

BOOL enqueueAndTriggerMapRelayFromURLString(NSString *rawInput,
                                            NSString *sourceTag,
                                            BOOL allowReturnToDriver,
                                            void (^completion)(BOOL ok, NSString *detail)) {
    static NSString *sLastRawURL = nil;
    static double sLastRawEpoch  = 0.0;

    if (!rawInput || rawInput.length == 0) {
        if (completion) completion(NO, @"URL trống");
        return NO;
    }
    double now = [[NSDate date] timeIntervalSince1970];
    if (allowReturnToDriver && sLastRawURL && [sLastRawURL isEqualToString:rawInput] && fabs(now - sLastRawEpoch) < 1.2) {
        if (looksLikeThirdPartyBundleID(sourceTag)) {
            FilterConfig *dupCfg = [FilterConfig loadFromDisk];
            if (dupCfg.mapRelayReturnToDriver) {
                returnToDriverAppReliably(dupCfg.driverAppBundleID, sourceTag);
            }
        }
        if (completion) completion(YES, @"Deduplicated");
        return YES; // Deduplicate double launch callback from iOS UIKit while preserving real sourceApplication bundle ID
    }
    if (allowReturnToDriver) {
        sLastRawURL   = [rawInput copy];
        sLastRawEpoch = now;
    }

    FilterConfig *cfg = [FilterConfig loadFromDisk];
    if ((!cfg.masterEnabled || !cfg.mapRelayEnabled) && allowReturnToDriver) {
        if (isGoogleMapsInstalledOnDevice()) {
            appendDaemonLog(@"[MỞ MAP MÁY 8] Công tắc đang TẮT -> Chuyển thẳng chỉ đường sang Google Maps trên iPhone 8.");
            notify_post(kNotifyStatsUpdated);
            forwardNavigationURLToLocalGoogleMaps(rawInput);
            if (completion) completion(YES, @"Đã mở Google Maps trên iPhone 8");
            return YES;
        }
        appendDaemonLog(@"[BẮN MAP] Nhận link Điều hướng nhưng công tắc đang TẮT.");
        notify_post(kNotifyStatsUpdated);
        if (cfg.mapRelayReturnToDriver) {
            returnToDriverAppReliably(cfg.driverAppBundleID, sourceTag);
        }
        if (completion) completion(NO, @"Công tắc Bắn Map đang TẮT");
        return NO;
    }

    BOOL hasCoords = NO;
    double lat = 0.0, lng = 0.0;
    NSString *label = nil;
    if (!parseNavigationTargetFromString(rawInput, &hasCoords, &lat, &lng, &label)) {
        appendDaemonLog(@"[BẮN MAP] Không tách được tọa độ từ URL: %@", rawInput);
        notify_post(kNotifyStatsUpdated);
        if (allowReturnToDriver && cfg.mapRelayReturnToDriver) {
            returnToDriverAppReliably(cfg.driverAppBundleID, sourceTag);
        }
        if (completion) completion(NO, rawInput);
        return NO;
    }

    if (cfg.hapticEnabled) {
        triggerHapticFeedback(NO);
    }

    NSString *nonce = [NSString stringWithFormat:@"%llu-%u", (uint64_t)(now * 1000.0), arc4random_uniform(999999)];
    BOOL wroteDaemonBackup = NO;

    if (allowReturnToDriver && getRunningDaemonPID() > 0) {
        // Crash-proof backup queue with identical nonce: only claimed by pind if PinNhietDo gets killed before finishing!
        NSDictionary *qDict = @{
            @"nonce":           nonce,
            @"hasCoords":       @(hasCoords),
            @"lat":             @(lat),
            @"lng":             @(lng),
            @"label":           label ?: @"",
            @"source":          sourceTag ?: @"XanhSM",
            @"epoch":           @(now),
            @"claimAfterEpoch": @(now + 1.8)
        };
        wroteDaemonBackup = writeDictUnprotectedAtomically(qDict, kMapRelayQueuePath);
        if (wroteDaemonBackup) {
            notify_post(kNotifySendMapRelay);
        }
    }

    // Primary path: fire HTTP POST immediately inside PinNhietDo (0ms IPC latency, works even when Master daemon is OFF!)
    dispatchMapRelayPayloadWithNonceAsync(lat, lng, hasCoords, label, sourceTag, nonce, cfg, ^(BOOL ok, NSString *detail) {
        if (wroteDaemonBackup && ok) {
            const char *cPath = [kMapRelayQueuePath fileSystemRepresentation];
            if (cPath && access(cPath, F_OK) == 0) {
                NSDictionary *rem = readDictSafelyWithRetry(kMapRelayQueuePath);
                if (![rem isKindOfClass:[NSDictionary class]] || [rem[@"nonce"] isEqual:nonce]) {
                    unlink(cPath);
                }
            }
        }
        if (completion) {
            completion(ok, detail);
        }
    });

    if (allowReturnToDriver && cfg.mapRelayReturnToDriver) {
        returnToDriverAppReliably(cfg.driverAppBundleID, sourceTag);
    }

    return YES;
}
