#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <notify.h>
#import <signal.h>
#import <spawn.h>
#import <dlfcn.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import <unistd.h>
#import <mach-o/dyld.h>
#import "GiaGocConfig.h"
#import "FarePopupOverlayHUD.h"
#import "GSMOrderPayloadSniffer.h"

extern char **environ;

typedef struct {
    int32_t priority;
    uint64_t user_data;
} gg_jetsam_priority_t;

typedef struct {
    int32_t memlimit_active;
    uint32_t memlimit_active_attr;
    int32_t memlimit_inactive;
    uint32_t memlimit_inactive_attr;
} gg_jetsam_memlimit_t;

typedef int (*gg_memorystatus_control_f)(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t buffersize);
typedef int (*gg_setjetsam_ext_f)(posix_spawnattr_t *attr, short flags, int priority, int memlimit_active, int memlimit_inactive);

static void elevateGiaGocJetsam(pid_t pid, int priority) {
    static gg_memorystatus_control_f fnMemCtl = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fnMemCtl = (gg_memorystatus_control_f)dlsym(RTLD_DEFAULT, "memorystatus_control");
    });
    if (!fnMemCtl || pid <= 1) return;
    gg_jetsam_priority_t p = { priority, 0 };
    fnMemCtl(2, pid, 1, &p, sizeof(p));
    fnMemCtl(2, pid, 0, &p, sizeof(p));
    gg_jetsam_memlimit_t lim = { -1, 0, -1, 0 };
    fnMemCtl(14, pid, 0, &lim, sizeof(lim));
}

static NSString *currentExecPath(void) {
    uint32_t sz = 0;
    _NSGetExecutablePath(NULL, &sz);
    if (sz == 0) return @"";
    char *buf = (char *)malloc(sz + 1);
    if (!buf) return @"";
    NSString *res = @"";
    if (_NSGetExecutablePath(buf, &sz) == 0) {
        char realBuf[PATH_MAX];
        if (realpath(buf, realBuf)) {
            res = [NSString stringWithUTF8String:realBuf] ?: @"";
        } else {
            res = [NSString stringWithUTF8String:buf] ?: @"";
        }
    }
    free(buf);
    return res;
}

static void writePidFile(NSString *path, pid_t pid) {
    NSString *s = [NSString stringWithFormat:@"%d\n", (int)pid];
    [s writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    chmod([path fileSystemRepresentation], 0666);
    [[NSFileManager defaultManager] setAttributes:@{NSFileProtectionKey: NSFileProtectionNone}
                                     ofItemAtPath:path error:nil];
}

static void killPidFromFile(NSString *path) {
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (s.length > 0) {
        pid_t p = (pid_t)[s integerValue];
        if (p > 1 && p != getpid()) {
            kill(p, SIGTERM);
            usleep(120000);
            kill(p, SIGKILL);
        }
    }
    unlink([path fileSystemRepresentation]);
}

static volatile sig_atomic_t gShouldExit = 0;
static volatile sig_atomic_t gReloadCfg  = 0;
static volatile sig_atomic_t gTestPopup  = 0;

static void handleTermSig(int sig) {
    (void)sig;
    gShouldExit = 1;
}

static pid_t spawnChildWithArg(NSString *execPath, const char *argStr, int jetsamPrio) {
    if (execPath.length == 0) return -1;
    const char *cExec = [execPath fileSystemRepresentation];
    char *argv[3] = { (char *)cExec, (char *)argStr, NULL };
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    static gg_setjetsam_ext_f fnSetJ = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fnSetJ = (gg_setjetsam_ext_f)dlsym(RTLD_DEFAULT, "posix_spawnattr_setjetsam_ext");
    });
    if (fnSetJ) {
        fnSetJ(&attr, 0x1, jetsamPrio, -1, -1);
    }
    pid_t child = -1;
    int rc = posix_spawn(&child, cExec, NULL, &attr, argv, environ);
    posix_spawnattr_destroy(&attr);
    if (rc == 0 && child > 1) {
        elevateGiaGocJetsam(child, jetsamPrio);
        return child;
    }
    return -1;
}

// ---------------------------------------------------------------------------
// 24/7 WATCHDOG SUPERVISOR (~1.2 MB RAM, 0.00% CPU, auto-respawns worker in 1s)
// ---------------------------------------------------------------------------
static int runWatchdogLoop(void) {
    setsid();
    signal(SIGTERM, handleTermSig);
    signal(SIGINT,  handleTermSig);
    signal(SIGPIPE, SIG_IGN);
    elevateGiaGocJetsam(getpid(), 180);

    // Ensure only one watchdog lives
    pid_t prevWd = getRunningGiaGocWatchdogPID();
    if (prevWd > 1 && prevWd != getpid()) {
        kill(prevWd, SIGTERM);
        usleep(150000);
    }
    writePidFile(kGiaGocWatchdogPidPath, getpid());

    int stopTok = 0;
    notify_register_dispatch(kGiaGocNotifyStop, &stopTok, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(int t) {
        (void)t;
        gShouldExit = 1;
    });

    NSString *execPath = currentExecPath();
    pid_t workerPid = 0;

    while (!gShouldExit) {
        @autoreleasepool {
            GiaGocConfig *cfg = [GiaGocConfig loadFromDisk];
            if (!cfg.masterEnabled) {
                if (workerPid > 1) {
                    kill(workerPid, SIGTERM);
                    waitpid(workerPid, NULL, 0);
                    workerPid = 0;
                }
                break;
            }

            if (workerPid > 1) {
                int st = 0;
                pid_t w = waitpid(workerPid, &st, WNOHANG);
                if (w == workerPid) {
                    workerPid = 0;
                } else {
                    // Heartbeat freeze guard (> 45s stale -> restart worker cleanly)
                    GiaGocRuntimeState *rt = [GiaGocRuntimeState loadState];
                    double now = [[NSDate date] timeIntervalSince1970];
                    if (rt.workerHeartbeatEpoch > 0.0 && (now - rt.workerHeartbeatEpoch) > 45.0) {
                        kill(workerPid, SIGKILL);
                        waitpid(workerPid, NULL, 0);
                        workerPid = 0;
                    }
                }
            }

            if (workerPid <= 1 && !gShouldExit) {
                workerPid = spawnChildWithArg(execPath, "--worker", 180);
            }
        }
        sleep(2); // Ultra-light 0.00% CPU supervisor check
    }

    if (workerPid > 1) {
        kill(workerPid, SIGTERM);
        usleep(200000);
        kill(workerPid, SIGKILL);
        waitpid(workerPid, NULL, 0);
    }
    unlink([kGiaGocWorkerPidPath fileSystemRepresentation]);
    unlink([kGiaGocWatchdogPidPath fileSystemRepresentation]);
    return 0;
}

// ---------------------------------------------------------------------------
// ULTRA-LITE WORKER FOR iPHONE 6S (~3.5-4.5 MB RAM, 0.00% IDLE CPU)
// Pure kqueue EVFILT_VNODE + Status Pill + 3s Static Original-Fare Popup
// ---------------------------------------------------------------------------
static int runWorkerLoop(void) {
    setsid();
    signal(SIGTERM, handleTermSig);
    signal(SIGINT,  handleTermSig);
    signal(SIGPIPE, SIG_IGN);
    elevateGiaGocJetsam(getpid(), 180);

    writePidFile(kGiaGocWorkerPidPath, getpid());

    int relTok = 0, stopTok = 0, testTok = 0;
    dispatch_queue_t nQ = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    notify_register_dispatch(kGiaGocNotifyReload, &relTok, nQ, ^(int t) { (void)t; gReloadCfg = 1; });
    notify_register_dispatch(kGiaGocNotifyStop, &stopTok, nQ, ^(int t) { (void)t; gShouldExit = 1; });
    notify_register_dispatch(kGiaGocNotifyTestPopup, &testTok, nQ, ^(int t) { (void)t; gTestPopup = 1; });

    __block GiaGocConfig *cfg = [GiaGocConfig loadFromDisk];
    GiaGocRuntimeState *state = [GiaGocRuntimeState loadState];
    NSString *todayYMD = LocalCalendarDateYMDForEpoch(0.0, nil);
    if (![state.trackingDateYMD isEqualToString:todayYMD]) {
        state.seenCountToday = 0;
        state.trackingDateYMD = todayYMD;
    }
    state.daemonBinaryPath = currentExecPath();
    state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
    state.statusText = @"Đang canh đơn 24/7 (0% CPU)";
    [state saveStateAndNotify:YES];

    // Configure overlay for iPhone 6s / iPhone 8 (375x667 @2x)
    FarePopupOverlayHUD *hud = [FarePopupOverlayHUD sharedHUD];
    [hud configureWithLogicalScreenSize:CGSizeMake(375.0, 667.0) scale:2.0];

    NSMutableSet<NSString *> *seenOrderIds = [NSMutableSet setWithCapacity:64];
    NSMutableArray<NSString *> *seenLRU    = [NSMutableArray arrayWithCapacity:64];
    NSLock *orderLock = [[NSLock alloc] init];

    __block BOOL popupShowingFlag = NO;
    __block BOOL lastLocked = isGiaGocScreenLocked();

    void (^refreshPillBlock)(void) = ^{
        BOOL locked = isGiaGocScreenLocked();
        if (locked || !cfg.masterEnabled || !cfg.statusPillEnabled) {
            [hud updatePillWithText:@"" dotRed:0 dotGreen:0 dotBlue:0 enabled:NO];
            return;
        }
        if (popupShowingFlag) {
            [hud updatePillWithText:@"ĐƠN MỚI!" dotRed:1.0 dotGreen:0.65 dotBlue:0.15 enabled:YES];
        } else {
            NSString *pTxt = (state.seenCountToday > 0)
                ? [NSString stringWithFormat:@"SOI • %ld", (long)state.seenCountToday]
                : @"SOI GIÁ";
            [hud updatePillWithText:pTxt dotRed:0.16 dotGreen:0.88 dotBlue:0.58 enabled:YES];
        }
    };

    refreshPillBlock();

    // Start 0%-CPU Kernel kqueue EVFILT_VNODE monitor from GSMOrderPayloadSniffer (-DGIAGOC_ULTRA_LITE=1)
    GSMOrderPayloadSniffer *sniffer = [GSMOrderPayloadSniffer sharedSniffer];
    [sniffer startRealtimeKernelMonitorWithConfigProvider:^FilterConfig *{
        FilterConfig *fc = [[FilterConfig alloc] init];
        fc.driverAppBundleID = cfg.driverAppBundleID ?: @"vn.gsm.md";
        return fc;
    } eventHandler:^(NSString *ambushULID, GSMSniffedOrder *preSniffedOrder) {
        @autoreleasepool {
            if (!preSniffedOrder || preSniffedOrder.orderId.length != 26) return;
            NSInteger origFare = (preSniffedOrder.originalFareVND > 0)
                ? preSniffedOrder.originalFareVND
                : (preSniffedOrder.totalFeeVND > 0 ? preSniffedOrder.totalFeeVND : preSniffedOrder.totalPayVND);
            if (origFare < 5000) return;

            NSInteger payFare  = (preSniffedOrder.totalPayVND > 0) ? preSniffedOrder.totalPayVND : origFare;
            NSInteger discount = (preSniffedOrder.discountVND > 0) ? preSniffedOrder.discountVND : ((origFare > payFare) ? (origFare - payFare) : 0);

            NSString *svcTitle = preSniffedOrder.serviceDisplayName.length > 0
                ? preSniffedOrder.serviceDisplayName
                : (preSniffedOrder.isGreenFood ? @"Green Food" : (preSniffedOrder.isPassengerBike ? @"Green Bike" : @"Green Express"));
            if (preSniffedOrder.isShopeeExpress2H && ![svcTitle.lowercaseString containsString:@"shopee"]) {
                svcTitle = [NSString stringWithFormat:@"%@ [SHOPEE]", svcTitle];
            }

            NSMutableArray<NSString *> *kmParts = [NSMutableArray arrayWithCapacity:2];
            if (preSniffedOrder.pickupDistanceKm > 0.05) {
                [kmParts addObject:[NSString stringWithFormat:@"Đón %.1fkm", preSniffedOrder.pickupDistanceKm]];
            }
            if (preSniffedOrder.serverDistanceKm > 0.05) {
                [kmParts addObject:[NSString stringWithFormat:@"Giao %.1fkm", preSniffedOrder.serverDistanceKm]];
            }
            NSString *routeMeta = [kmParts componentsJoinedByString:@" → "];

            NSString *detailLine = @"";
            if (preSniffedOrder.pickupName.length > 0 && preSniffedOrder.dropoffName.length > 0) {
                detailLine = [NSString stringWithFormat:@"%@ → %@", preSniffedOrder.pickupName, preSniffedOrder.dropoffName];
            } else if (preSniffedOrder.pickupShortAddress.length > 0) {
                detailLine = preSniffedOrder.pickupShortAddress;
            } else if (preSniffedOrder.pickupName.length > 0) {
                detailLine = preSniffedOrder.pickupName;
            }

            static NSDateFormatter *sTF = nil;
            static dispatch_once_t tfOnce;
            dispatch_once(&tfOnce, ^{
                sTF = [[NSDateFormatter alloc] init];
                sTF.dateFormat = @"HH:mm:ss";
            });
            sTF.timeZone = [NSTimeZone systemTimeZone] ?: [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
            double now = [[NSDate date] timeIntervalSince1970];

            NSDictionary *histRec = @{
                @"ts": @(now),
                @"timeStr": [sTF stringFromDate:[NSDate dateWithTimeIntervalSince1970:now]] ?: @"",
                @"orderId": preSniffedOrder.orderId,
                @"service": svcTitle,
                @"origFare": @(origFare),
                @"payFare": @(payFare),
                @"discount": @(discount),
                @"pickupKm": @(round(preSniffedOrder.pickupDistanceKm * 10.0) / 10.0),
                @"deliveryKm": @(round(preSniffedOrder.serverDistanceKm * 10.0) / 10.0),
                @"detail": detailLine,
                @"isShopee2H": @(preSniffedOrder.isShopeeExpress2H),
                @"isFood": @(preSniffedOrder.isGreenFood)
            };

            [orderLock lock];
            BOOL alreadySeen = [seenOrderIds containsObject:preSniffedOrder.orderId];
            if (!alreadySeen) {
                if (seenLRU.count >= 64) {
                    NSString *old = seenLRU.firstObject;
                    if (old) [seenOrderIds removeObject:old];
                    [seenLRU removeObjectAtIndex:0];
                }
                [seenOrderIds addObject:preSniffedOrder.orderId];
                [seenLRU addObject:preSniffedOrder.orderId];
            }
            [orderLock unlock];

            // Always update history ring (silently enriches if FSCache arrives after CacheWAL!)
            appendGiaGocHistoryRecord(histRec);

            if (alreadySeen) {
                notify_post(kGiaGocNotifyStats);
                return;
            }

            // Brand-new order -> increment counter + fire 1-shot 3s Original Fare Popup!
            NSString *curYMD = LocalCalendarDateYMDForEpoch(now, nil);
            if (![state.trackingDateYMD isEqualToString:curYMD]) {
                state.seenCountToday = 0;
                state.trackingDateYMD = curYMD;
            }
            state.seenCountToday += 1;
            state.workerHeartbeatEpoch = now;
            [state saveStateAndNotify:YES];

            if (!isGiaGocScreenLocked() && cfg.masterEnabled && cfg.farePopupEnabled) {
                double dur = fmax(1.5, fmin(6.0, cfg.popupDurationSec));
                popupShowingFlag = YES;
                refreshPillBlock();
                [hud showFarePopupWithOrigFare:origFare
                                       payFare:payFare
                                      discount:discount
                                  serviceTitle:svcTitle
                                     routeMeta:routeMeta
                                    detailLine:detailLine
                                    isShopee2H:preSniffedOrder.isShopeeExpress2H
                                        isFood:preSniffedOrder.isGreenFood
                                      position:cfg.popupPosition
                                   durationSec:dur];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((dur + 0.15) * NSEC_PER_SEC)), nQ, ^{
                    popupShowingFlag = NO;
                    refreshPillBlock();
                });
            } else {
                refreshPillBlock();
            }
        }
    }];

    // Idle heartbeat & screen-unlock recovery loop (sleeps 1.5s per tick -> ~0.00% CPU on iPhone 6s A9!)
    double lastHbSave = [[NSDate date] timeIntervalSince1970];
    while (!gShouldExit) {
        @autoreleasepool {
            if (gReloadCfg) {
                gReloadCfg = 0;
                cfg = [GiaGocConfig loadFromDisk];
                if (!cfg.masterEnabled) {
                    gShouldExit = 1;
                    break;
                }
                refreshPillBlock();
            }
            if (gTestPopup) {
                gTestPopup = 0;
                double dur = fmax(1.5, fmin(6.0, cfg.popupDurationSec));
                popupShowingFlag = YES;
                refreshPillBlock();
                [hud showFarePopupWithOrigFare:48000
                                       payFare:33000
                                      discount:15000
                                  serviceTitle:@"Green Express 2H [SHOPEE]"
                                     routeMeta:@"Đón 1.2km → Giao 4.2km"
                                    detailLine:@"Shopee seller → Shopee buyer"
                                    isShopee2H:YES
                                        isFood:NO
                                      position:cfg.popupPosition
                                   durationSec:dur];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((dur + 0.15) * NSEC_PER_SEC)), nQ, ^{
                    popupShowingFlag = NO;
                    refreshPillBlock();
                });
            }

            BOOL curLocked = isGiaGocScreenLocked();
            if (curLocked != lastLocked) {
                lastLocked = curLocked;
                if (curLocked) {
                    [hud hideAllImmediately];
                } else {
                    [hud invalidateAndResetContext];
                    usleep(180000);
                    refreshPillBlock();
                }
            }

            double now = [[NSDate date] timeIntervalSince1970];
            if ((now - lastHbSave) >= 12.0) {
                NSString *curYMD = LocalCalendarDateYMDForEpoch(now, nil);
                if (![state.trackingDateYMD isEqualToString:curYMD]) {
                    state.seenCountToday = 0;
                    state.trackingDateYMD = curYMD;
                }
                state.workerHeartbeatEpoch = now;
                [state saveStateAndNotify:NO];
                lastHbSave = now;
            }
        }
        usleep(1500000); // 1.5s sleep -> 0.00% CPU!
    }

    [sniffer stopRealtimeKernelMonitor];
    [hud hideAllImmediately];
    state.statusText = @"Đã tắt";
    state.workerHeartbeatEpoch = 0.0;
    [state saveStateAndNotify:YES];
    unlink([kGiaGocWorkerPidPath fileSystemRepresentation]);
    return 0;
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        if (argc >= 2 && strcmp(argv[1], "--kill-all") == 0) {
            killPidFromFile(kGiaGocWatchdogPidPath);
            killPidFromFile(kGiaGocWorkerPidPath);
            return 0;
        }
        if (argc >= 2 && strcmp(argv[1], "--launch") == 0) {
            NSString *execPath = currentExecPath();
            pid_t wd = getRunningGiaGocWatchdogPID();
            if (wd <= 1) {
                spawnChildWithArg(execPath, "--watchdog", 180);
            }
            return 0;
        }
        if (argc >= 2 && strcmp(argv[1], "--watchdog") == 0) {
            return runWatchdogLoop();
        }
        if (argc >= 2 && strcmp(argv[1], "--worker") == 0) {
            return runWorkerLoop();
        }
        return runWatchdogLoop();
    }
}
