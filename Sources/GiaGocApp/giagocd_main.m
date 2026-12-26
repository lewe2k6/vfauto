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

static BOOL isTerminalHistoricalOrderStatus(NSString *statusRaw) {
    if (!statusRaw || statusRaw.length == 0) return NO;
    NSString *up = [statusRaw.uppercaseString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (up.length == 0) return NO;
    return ([up containsString:@"COMPLET"] ||
            [up containsString:@"CANCEL"] ||
            [up containsString:@"FINISH"] ||
            [up containsString:@"REJECT"] ||
            [up containsString:@"EXPIR"] ||
            [up containsString:@"TIMEOUT"] ||
            [up containsString:@"FAIL"] ||
            [up isEqualToString:@"DONE"] ||
            [up isEqualToString:@"CLOSED"]);
}

// ---------------------------------------------------------------------------
// ULTRA-LITE WORKER FOR iPHONE 6S (~4 MB RAM, <0.1% UNLOCKED / 0.00% LOCKED CPU)
// Hybrid kqueue EVFILT_VNODE (<1ms) + 450ms O(1) stat fallback -> 100% ALL Orders
// (Manual Popup + Tự Động Nhận Chuyến / Auto-Accept + Chained / Re-dispatched!)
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

    GSMOrderPayloadSniffer *sniffer = [GSMOrderPayloadSniffer sharedSniffer];
    FilterConfig *(^buildSnifferConfig)(void) = ^FilterConfig *{
        FilterConfig *fc = [[FilterConfig alloc] init];
        fc.masterEnabled     = cfg.masterEnabled;
        fc.driverAppBundleID = cfg.driverAppBundleID ?: @"vn.gsm.md";
        return fc;
    };

    // Baseline warmup: silently mark old historical orders (>12s) in Cache.db-wal as handled
    // so daemon boot never pops stale past trips, while capturing container connection health!
    FilterConfig *bootFc = buildSnifferConfig();
    NSArray<GSMSniffedOrder *> *bootLiveOrders = [sniffer warmupMarkExistingDiskOrdersWithConfig:bootFc staleOlderThanSec:12.0];
    state.daemonBinaryPath     = currentExecPath();
    state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
    state.containerStatus      = [sniffer resolvedContainerSummaryWithConfig:bootFc];
    state.statusText           = @"Đang canh FULL đơn 24/7 (kể cả Tự động nhận)";
    [state saveStateAndNotify:YES];

    // Configure overlay for iPhone 6s / iPhone 8 (375x667 @2x)
    FarePopupOverlayHUD *hud = [FarePopupOverlayHUD sharedHUD];
    [hud configureWithLogicalScreenSize:CGSizeMake(375.0, 667.0) scale:2.0];

    NSMutableSet<NSString *> *seenOrderIds = [NSMutableSet setWithCapacity:96];
    NSMutableArray<NSString *> *seenLRU    = [NSMutableArray arrayWithCapacity:96];
    NSLock *orderLock = [[NSLock alloc] init];

    __block BOOL popupShowingFlag = NO;
    __block uint64_t popupGen = 0;
    __block BOOL lastLocked = isGiaGocScreenLocked();

    void (^refreshPillBlock)(void) = ^{
        BOOL locked = isGiaGocScreenLocked();
        if (locked || !cfg.masterEnabled || !cfg.statusPillEnabled) {
            [hud updatePillWithText:@"" dotRed:0 dotGreen:0 dotBlue:0 enabled:NO];
            return;
        }
        BOOL isPop = NO;
        NSInteger cnt = 0;
        [orderLock lock];
        isPop = popupShowingFlag;
        cnt = state.seenCountToday;
        [orderLock unlock];
        if (isPop) {
            [hud updatePillWithText:@"ĐƠN MỚI!" dotRed:1.0 dotGreen:0.65 dotBlue:0.15 enabled:YES];
        } else {
            NSString *pTxt = (cnt > 0)
                ? [NSString stringWithFormat:@"SOI • %ld", (long)cnt]
                : @"SOI GIÁ";
            [hud updatePillWithText:pTxt dotRed:0.16 dotGreen:0.88 dotBlue:0.58 enabled:YES];
        }
    };

    // Unified handler for EVERY detected order (Manual Popup, Auto-Accept / Tự động nhận chuyến, Chained, Re-dispatched!)
    void (^handleDetectedOrder)(GSMSniffedOrder *) = ^(GSMSniffedOrder *ord) {
        if (!ord || ord.orderId.length != 26) return;

        // Ignore completed/cancelled orders loaded when driver browses Trip History tab
        if (isTerminalHistoricalOrderStatus(ord.orderStatus)) {
            [sniffer markOrderHandled:ord.orderId];
            return;
        }

        NSInteger origFare = (ord.originalFareVND > 0)
            ? ord.originalFareVND
            : (ord.totalFeeVND > 0 ? ord.totalFeeVND : (ord.totalPayVND > 0 ? ord.totalPayVND : ord.baseFeeVND));
        if (origFare < 5000) return;

        // Mark handled in sniffer IMMEDIATELY so subsequent lower-ULID re-dispatched or auto-accepted
        // orders are NEVER shadowed behind this order in candidates[]!
        [sniffer markOrderHandled:ord.orderId];

        NSInteger payFare  = (ord.totalPayVND > 0) ? ord.totalPayVND : origFare;
        NSInteger discount = (ord.discountVND > 0) ? ord.discountVND : ((origFare > payFare) ? (origFare - payFare) : 0);

        NSString *svcTitle = ord.serviceDisplayName.length > 0
            ? ord.serviceDisplayName
            : (ord.isGreenFood ? @"Green Food" : (ord.isPassengerBike ? @"Green Bike" : @"Green Express"));
        if (ord.isShopeeExpress2H && ![svcTitle.lowercaseString containsString:@"shopee"]) {
            svcTitle = [NSString stringWithFormat:@"%@ [SHOPEE]", svcTitle];
        }
        if (ord.isAutoAccept && ![svcTitle containsString:@"TỰ NHẬN"]) {
            svcTitle = [NSString stringWithFormat:@"%@ [TỰ NHẬN]", svcTitle];
        }

        NSMutableArray<NSString *> *kmParts = [NSMutableArray arrayWithCapacity:2];
        if (ord.pickupDistanceKm > 0.05) {
            [kmParts addObject:[NSString stringWithFormat:@"Đón %.1fkm", ord.pickupDistanceKm]];
        }
        if (ord.serverDistanceKm > 0.05) {
            [kmParts addObject:[NSString stringWithFormat:@"Giao %.1fkm", ord.serverDistanceKm]];
        }
        NSString *routeMeta = [kmParts componentsJoinedByString:@" → "];

        NSString *detailLine = @"";
        if (ord.pickupName.length > 0 && ord.dropoffName.length > 0) {
            detailLine = [NSString stringWithFormat:@"%@ → %@", ord.pickupName, ord.dropoffName];
        } else if (ord.pickupShortAddress.length > 0) {
            detailLine = ord.pickupShortAddress;
        } else if (ord.pickupName.length > 0) {
            detailLine = ord.pickupName;
        }

        static NSDateFormatter *sTF = nil;
        static dispatch_once_t tfOnce;
        dispatch_once(&tfOnce, ^{
            sTF = [[NSDateFormatter alloc] init];
            sTF.dateFormat = @"HH:mm:ss";
        });

        BOOL alreadySeen = NO;
        double now = [[NSDate date] timeIntervalSince1970];

        [orderLock lock];
        @try {
            sTF.timeZone = [NSTimeZone systemTimeZone] ?: [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
            NSDictionary *histRec = @{
                @"ts": @(now),
                @"timeStr": [sTF stringFromDate:[NSDate dateWithTimeIntervalSince1970:now]] ?: @"",
                @"orderId": ord.orderId,
                @"service": svcTitle,
                @"origFare": @(origFare),
                @"payFare": @(payFare),
                @"discount": @(discount),
                @"pickupKm": @(round(ord.pickupDistanceKm * 10.0) / 10.0),
                @"deliveryKm": @(round(ord.serverDistanceKm * 10.0) / 10.0),
                @"detail": detailLine,
                @"isShopee2H": @(ord.isShopeeExpress2H),
                @"isFood": @(ord.isGreenFood)
            };

            alreadySeen = [seenOrderIds containsObject:ord.orderId];
            if (!alreadySeen && ord.subOrderIds.count > 0) {
                for (NSString *sid in ord.subOrderIds) {
                    if ([seenOrderIds containsObject:sid]) {
                        alreadySeen = YES;
                        break;
                    }
                }
            }
            if (!alreadySeen) {
                if (seenLRU.count >= 96) {
                    NSString *old = seenLRU.firstObject;
                    if (old) [seenOrderIds removeObject:old];
                    [seenLRU removeObjectAtIndex:0];
                }
                [seenOrderIds addObject:ord.orderId];
                [seenLRU addObject:ord.orderId];
                for (NSString *sid in ord.subOrderIds) {
                    if (sid.length == 26) {
                        [seenOrderIds addObject:sid];
                    }
                }
            }

            // Always update history ring (silently enriches if FSCache arrives after CacheWAL!)
            appendGiaGocHistoryRecord(histRec);

            if (!alreadySeen) {
                NSString *curYMD = LocalCalendarDateYMDForEpoch(now, nil);
                if (![state.trackingDateYMD isEqualToString:curYMD]) {
                    state.seenCountToday = 0;
                    state.trackingDateYMD = curYMD;
                }
                state.seenCountToday += 1;
                state.workerHeartbeatEpoch = now;
                [state saveStateAndNotify:YES];
            }
        } @finally {
            [orderLock unlock];
        }

        if (alreadySeen) {
            notify_post(kGiaGocNotifyStats);
            return;
        }

        if (!isGiaGocScreenLocked() && cfg.masterEnabled && cfg.farePopupEnabled) {
            double dur = fmax(1.5, fmin(6.0, cfg.popupDurationSec));
            uint64_t myGen = __sync_add_and_fetch(&popupGen, 1);
            [orderLock lock];
            popupShowingFlag = YES;
            [orderLock unlock];
            refreshPillBlock();
            [hud showFarePopupWithOrigFare:origFare
                                   payFare:payFare
                                  discount:discount
                              serviceTitle:svcTitle
                                 routeMeta:routeMeta
                                detailLine:detailLine
                                isShopee2H:ord.isShopeeExpress2H
                                    isFood:ord.isGreenFood
                                  position:cfg.popupPosition
                               durationSec:dur];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((dur + 0.15) * NSEC_PER_SEC)), nQ, ^{
                if (__sync_fetch_and_add(&popupGen, 0) == myGen) {
                    [orderLock lock];
                    popupShowingFlag = NO;
                    [orderLock unlock];
                    refreshPillBlock();
                }
            });
        } else {
            refreshPillBlock();
        }
    };

    refreshPillBlock();

    // If a live order arrived right during daemon startup (<12s ago), show it immediately!
    for (GSMSniffedOrder *liveOrd in bootLiveOrders) {
        handleDetectedOrder(liveOrd);
    }

    // Layer A: 0%-CPU Kernel kqueue EVFILT_VNODE monitor (<1ms wakeup when CacheWAL / FSCache / Prefs writes)
    [sniffer startRealtimeKernelMonitorWithConfigProvider:buildSnifferConfig
                                             eventHandler:^(NSString *ambushULID, GSMSniffedOrder *preSniffedOrder) {
        (void)ambushULID;
        @autoreleasepool {
            if (preSniffedOrder) {
                handleDetectedOrder(preSniffedOrder);
            } else {
                // Phase 1 ULID landed in Preferences before JSON hit CacheWAL -> quick retry peek
                GSMSniffedOrder *peeked = [sniffer peekFreshUnverifiedOrderWithConfig:buildSnifferConfig() maxAgeSec:45.0];
                if (peeked) handleDetectedOrder(peeked);
            }
        }
    }];

    // Layer B: Lightweight O(1) stat-only fallback loop (450ms when unlocked -> <0.1% CPU; 1.5s when locked -> 0.00% CPU)
    // Catches iOS APFS SQLite WAL mmap writes that skip EVFILT_VNODE NOTE_WRITE + Auto-Accepted orders!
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
                uint64_t myGen = __sync_add_and_fetch(&popupGen, 1);
                [orderLock lock];
                popupShowingFlag = YES;
                [orderLock unlock];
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
                    if (__sync_fetch_and_add(&popupGen, 0) == myGen) {
                        [orderLock lock];
                        popupShowingFlag = NO;
                        [orderLock unlock];
                        refreshPillBlock();
                    }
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

            if (!curLocked && cfg.masterEnabled) {
                FilterConfig *pollFc = buildSnifferConfig();
                for (int drain = 0; drain < 3; drain++) {
                    GSMSniffedOrder *found = [sniffer peekFreshUnverifiedOrderWithConfig:pollFc maxAgeSec:45.0];
                    if (!found) break;
                    handleDetectedOrder(found);
                }
            }

            double now = [[NSDate date] timeIntervalSince1970];
            if ((now - lastHbSave) >= 12.0) {
                NSString *curYMD = LocalCalendarDateYMDForEpoch(now, nil);
                NSString *newCont = [sniffer resolvedContainerSummaryWithConfig:buildSnifferConfig()];
                [orderLock lock];
                if (![state.trackingDateYMD isEqualToString:curYMD]) {
                    state.seenCountToday = 0;
                    state.trackingDateYMD = curYMD;
                }
                BOOL contChanged = (newCont.length > 0 && ![newCont isEqualToString:state.containerStatus]);
                if (newCont.length > 0) state.containerStatus = newCont;
                state.workerHeartbeatEpoch = now;
                [state saveStateAndNotify:contChanged];
                [orderLock unlock];
                lastHbSave = now;
            }
        }
        usleep(lastLocked ? 1500000 : 450000);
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
