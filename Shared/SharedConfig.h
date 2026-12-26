#ifndef SharedConfig_h
#define SharedConfig_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

#ifdef MAP_RELAY_STANDALONE
#define kAppBundleID            @"com.vn.utility.maprelay"
#define kAppBundleFolderName    @"BanMapXanh.app"
#define kCurrentDaemonVersion   @"5.6.9"
#define kConfigPlistPath        @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.plist"
#define kRuntimeStatePath       @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.state.plist"
#define kMapRelayQueuePath      @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.maprelay.plist"
#define kGmapsBundleCachePath   @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.gmaps_bundle.txt"
#define kGmapsSyncStatePath     @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.gmaps_state.txt"
#define kGmapsInfoBackupPath    @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.gmaps_info_backup.plist"
#define kDaemonLogPath          @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.log"
#define kDailyLogsDirPath       @"/var/mobile/Library/Preferences/MapRelayLogs"
#define kDaemonPidPath          @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.pid"
#define kWatchdogPidPath        @"/var/mobile/Library/Preferences/com.vn.utility.maprelay.watchdog.pid"

#define kNotifyReloadConfig     "com.vn.utility.maprelay.reload"
#define kNotifyStopDaemon       "com.vn.utility.maprelay.stop"
#define kNotifyStatsUpdated     "com.vn.utility.maprelay.stats"
#define kNotifySkipPause        "com.vn.utility.maprelay.skippause"
#define kNotifyResetCounters    "com.vn.utility.maprelay.resetcnt"
#define kNotifyDiagCapture      "com.vn.utility.maprelay.diag"
#define kNotifySendMapRelay     "com.vn.utility.maprelay.maprelay"
#define kNotifySyncARStats      "com.vn.utility.maprelay.syncar"
#else
#define kAppBundleID            @"com.vn.utility.batterycheck"
#define kAppBundleFolderName    @"PinNhietDo.app"
#define kCurrentDaemonVersion   @"5.6.9"
#define kConfigPlistPath        @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.plist"
#define kRuntimeStatePath       @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.state.plist"
#define kMapRelayQueuePath      @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.maprelay.plist"
#define kGmapsBundleCachePath   @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.gmaps_bundle.txt"
#define kGmapsSyncStatePath     @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.gmaps_state.txt"
#define kGmapsInfoBackupPath    @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.gmaps_info_backup.plist"
#define kDaemonLogPath          @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.log"
#define kDailyLogsDirPath       @"/var/mobile/Library/Preferences/PinNhietDoLogs"
#define kDaemonPidPath          @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.pid"
#define kWatchdogPidPath        @"/var/mobile/Library/Preferences/com.vn.utility.batterycheck.watchdog.pid"

#define kNotifyReloadConfig     "com.vn.utility.batterycheck.reload"
#define kNotifyStopDaemon       "com.vn.utility.batterycheck.stop"
#define kNotifyStatsUpdated     "com.vn.utility.batterycheck.stats"
#define kNotifySkipPause        "com.vn.utility.batterycheck.skippause"
#define kNotifyResetCounters    "com.vn.utility.batterycheck.resetcnt"
#define kNotifyDiagCapture      "com.vn.utility.batterycheck.diag"
#define kNotifySendMapRelay     "com.vn.utility.batterycheck.maprelay"
#define kNotifySyncARStats      "com.vn.utility.batterycheck.syncar"
#endif

#define kMapRelayViewerBaseURL  @"https://lewe2k6.github.io/vfauto/map.html"

// Native iPhone 8 logical screen points
#define kDefaultScreenW         375.0
#define kDefaultScreenH         667.0

#define kDefaultFoodMallKeywords @"vincom, vincommall, aeon, aeonmall, lotte mall, lottemall, lotte center, lotte centre, lotte dao tan, lotte mart, lottemart, royal city, times city, park hill, big c, bigc, go! thang long, go mall, tops market, top market, topmarket, mega market, the garden, indochina, iph, the loop, keangnam, landmark 72, tasco mall, tascomall, savico, artemis, discovery complex, trang tien plaza, ho guom plaza, mac plaza, machinco, mipec, the zei, tnr tower, sun plaza, cho dong xuan, rox center, ha noi centre, ebest, trung tam thuong mai, tttm, tang ham, ham b1, ham b2, ham b3, gian hang, kiosk, food court, goods court, tang l1, tang l2, tang l3, tang l4, tang l5, 72a nguyen trai, 458 minh khai, 191 ba trieu, 54a nguyen chi thanh, 119 tran duy hung, 222 tran duy hung, 272 vo chi cong, 54 lieu giai, 29 lieu giai, 241 xuan thuy, 27 co linh, 302 cau giay, 236 pham van dong"

#define kDefaultFoodChainKeywords @"phe la, katinat, ca phe muoi chu long, phuc long, koi the, the alley, gong cha, chagee, starbucks, lotteria, kfc, jollibee, mcdonald, popeyes, texas chicken, burger king, pizza 4p, pizza hut, domino, al fresco, the pizza company, pizza home, don chicken, com tho anh nguyen, com suon cay himc, com suon dao duy tu, bami king, kaoya, yu tang, haidilao, dookki, manwah, gogi house, kichi kichi, marukame"

#define kDefaultExpressBlockedNotes @"tx den nha thuoc long chau"
#define kKnownShopeePartnerUUID     @"db40d73e-1a81-430b-81d0-8d9593ca9109"

typedef NS_ENUM(NSInteger, CoordMode) {
    CoordModeAutoOCRWithOffset = 0,
    CoordModeFixedManual       = 1
};

typedef NS_ENUM(NSInteger, ARRecoveryTier) {
    ARRecoveryTierNormal       = 0, // Safe AR (>= exitPct): apply full Bike & Food filters normally
    ARRecoveryTierSoftBike     = 1, // Tier 1 Recovery (critPct < AR <= enterPct, filterBike ON): relax short Passenger Bike first (<= maxBikeKm)
    ARRecoveryTierSoftAllClean = 2  // Tier 2 Critical Recovery (AR <= critPct, or filterBike OFF): relax Bike + clean Food (ALWAYS keep Tier 1 Hard Rejects: TTTM/Chain/>8k/LongChau!)
};

@interface InstalledAppInfo : NSObject
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *executableName;
@end

@interface RuntimeDaemonState : NSObject
@property (nonatomic, assign) NSInteger statAcceptedCount;
@property (nonatomic, assign) NSInteger statRejectedCount;
@property (nonatomic, assign) double pauseEndEpoch;        // 0 if not pausing
@property (nonatomic, assign) double workerHeartbeatEpoch; // Updated continuously by --worker
@property (nonatomic, copy)   NSString *phaseDescription;
@property (nonatomic, copy)   NSString *daemonVersion;
@property (nonatomic, copy)   NSString *daemonBinaryPath;  // Tracks active TrollStore UUID bundle path
@property (nonatomic, copy)   NSString *lastRelayedSummary;// Latest coordinates/address beamed to peer phone
@property (nonatomic, assign) double lastRelayedEpoch;

// Acceptance-Rate (AR > 50%) Guard live state (persisted across worker restarts & synced with GSM 3.20.0)
@property (nonatomic, assign) BOOL arRecoveryActive;         // Hysteresis latch (enters <= arEnterPct, exits >= arExitPct)
@property (nonatomic, assign) ARRecoveryTier arRecoveryTier; // 0=Normal, 1=SoftBike, 2=SoftAllClean
@property (nonatomic, assign) double arEffectivePct;         // Effective AR % (-1.0 when 0/0 and no server sync)
@property (nonatomic, assign) double arServerPct;            // Passive server acceptance_rate from GSM 3.20.0 Statistics/DriverIndex (-1.0 if none)
@property (nonatomic, assign) double arServerSyncEpoch;      // Wall-clock epoch when arServerPct was last observed
@property (nonatomic, copy)   NSString *arServerRank;        // DriverIndexRank ("excellent"/"good"/"standard"/"improve"/"risk")
@property (nonatomic, copy)   NSString *arTrackingDateYMD;   // Local YYYY-MM-DD (systemTimeZone) for 00:00 daily auto-reset
@property (nonatomic, assign) BOOL arUnlockNotifiedToday;    // YES once daily 3-order Auto-Accept unlock alert fired

+ (instancetype)loadState;
- (void)saveStateAndNotify:(BOOL)sendNotify;
@end

@interface FilterConfig : NSObject

// 1. Master, Price Filter & Smart-Cool Toggles
@property (nonatomic, assign) BOOL masterEnabled;
@property (nonatomic, assign) BOOL autoAcceptBike;             // Auto-accept Bike, Express, Express 2H, etc.
@property (nonatomic, assign) BOOL filterBikeEnabled;          // Default NO ("Không chở người": filter Passenger Bike by minBikePriceVND; never affects Express delivery)
@property (nonatomic, assign) BOOL rejectAllBike;              // Default NO (Hard-reject [X] 100% Passenger Bike at any price when filterBikeEnabled == YES)
@property (nonatomic, assign) NSInteger minBikePriceVND;       // Default 50000 (Accept Passenger Bike if fare >= minBikePriceVND, reject [X] if < minBikePriceVND)
@property (nonatomic, assign) BOOL expressBlockLongChau;       // Default YES (Hard-reject [X] Express orders whose address_note matches expressBlockedNoteKeywords)
@property (nonatomic, copy)   NSString *expressBlockedNoteKeywords; // Default "tx den nha thuoc long chau" (ONLY checks note fields, NEVER pickup/dropoff name)
@property (nonatomic, assign) BOOL expressRejectCloserDropoff; // Default YES (Soft-reject [X] Express when deliveryDistKm < pickupDistKm)
@property (nonatomic, assign) NSInteger expressCloserExemptFareVND; // Default 50000 (0 = no exemption; Express with fare >= this still accepts)
@property (nonatomic, assign) BOOL expressCloserApplyToGroup;  // Default NO (Keep multi-stop Express 2H / Shopee Combo protected unless enabled)

// 1B. Dual Express 2H Filters (Normal Customer Express 2H vs Shopee Seller/Buyer Express 2H)
@property (nonatomic, assign) BOOL filterExpress2HNormalEnabled;      // Default NO (Filter Express 2H booked by normal customers)
@property (nonatomic, assign) BOOL rejectAllExpress2HNormal;          // Default NO (Hard-block 100% normal Express 2H; AR Guard never auto-accepts, 50% cliff -> HOLD)
@property (nonatomic, assign) NSInteger minExpress2HNormalPriceVND;   // Default 35000 (Accept normal Express 2H if original fare >= minExpress2HNormalPriceVND)
@property (nonatomic, assign) BOOL filterExpress2HShopeeEnabled;      // Default NO (Filter Express 2H where sender="Shopee seller" / receiver="Shopee buyer" / Shopee UUID)
@property (nonatomic, assign) BOOL rejectAllExpress2HShopee;          // Default NO (Hard-block 100% Shopee Express 2H; AR Guard never auto-accepts, 50% cliff -> HOLD)
@property (nonatomic, assign) NSInteger minExpress2HShopeePriceVND;   // Default 35000 (Accept Shopee Express 2H if original fare >= minExpress2HShopeePriceVND)
@property (nonatomic, assign) BOOL express2HShopeeNightAutoBlock;     // Default NO (Auto-activate 100% hard-block on Shopee Express 2H during closed-shop night window)
@property (nonatomic, assign) NSInteger express2HShopeeNightStartMin; // Default 1200 (20:00 local VN time; 0..1439)
@property (nonatomic, assign) NSInteger express2HShopeeNightEndMin;   // Default 480  (08:00 local VN time; 0..1439, wraps overnight when start > end)
@property (nonatomic, assign) BOOL rejectAllFood;
@property (nonatomic, assign) NSInteger minFoodPriceVND;       // Default 25000
@property (nonatomic, assign) BOOL foodBlockMallAndBasement;   // Default YES (Hard-reject [X] TTTM / Basement / Booth on Pickup)
@property (nonatomic, assign) BOOL foodBlockCrowdedChains;     // Default YES (Hard-reject [X] crowded long-queue chains on Pickup)
@property (nonatomic, assign) NSInteger foodMaxMerchantOrders; // Default 8000 (0 = disabled; Hard-reject if Hanoi DB order_count >= threshold)
@property (nonatomic, copy)   NSString *foodMallKeywords;      // Editable CSV keywords for TTTM / Basement
@property (nonatomic, copy)   NSString *foodChainKeywords;     // Editable CSV keywords for long-queue chains
@property (nonatomic, assign) BOOL foodAcceptLongDistance;     // Default YES ("Một trong hai": clean shop accepts if Price >= min OR Distance > threshold)
@property (nonatomic, assign) double minFoodDistanceKm;        // Default 3.0 km (Pickup -> Dropoff motorbike road distance)

// 1C. Acceptance-Rate Guard (>50% AR Protection — Smart Auto-Recovery Type A + Anti-Streak Offline)
@property (nonatomic, assign) BOOL arGuardEnabled;             // Default YES (Auto-relax soft filters to protect AR > 50%, always keep Tier 1 Hard Rejects)
@property (nonatomic, assign) NSInteger arEnterPct;            // Default 55% (Enter Recovery when AR <= arEnterPct)
@property (nonatomic, assign) NSInteger arExitPct;             // Default 60% (Exit Recovery only when AR >= arExitPct — Hysteresis)
@property (nonatomic, assign) NSInteger arCriticalPct;         // Default 52% (Tier 2 Critical: also relax clean Food shops when <= arCriticalPct)
@property (nonatomic, assign) double arRecoveryMaxBikeKm;      // Default 6.0 km (0 = any km; Tier 1 Recovery only relaxes short Bike <= 6.0 km)
@property (nonatomic, assign) BOOL arAntiStreakOfflineEnabled; // Default YES (Auto-offline brief cooldown on >=2 consecutive [X] in 3m or [X] near floor)
@property (nonatomic, assign) NSInteger arAntiStreakPauseSec;  // Default 90s (Cooldown duration to break spam-reject streaks)
@property (nonatomic, assign) BOOL arHardFloor50Protect;       // Default YES (Never auto-tap [X] if nextAR = acc/(acc+rej+1) < 50% — protects Auto-Accept unlock!)
@property (nonatomic, assign) BOOL arAutoResetDaily;           // Default YES (Auto-reset local AR counter at 00:00 local VN time each day, independent of AR Guard)

@property (nonatomic, assign) BOOL smartCoolMode;              // Default YES (0% OCR/GPU when outside driver app / locked)
@property (nonatomic, assign) BOOL statusPillHUDEnabled;       // Default YES (Read-only 0%-touch status pill at x=215..307, y=2..18pt)
@property (nonatomic, assign) NSInteger tapVerifyRetries;      // Default 2 (closed-loop tap retries if popup remains)
@property (nonatomic, assign) BOOL hapticEnabled;
@property (nonatomic, assign) BOOL dryRunMode;

// 2. 2-Minute Pause & Kill/Relaunch Cycle After Rejecting Food
@property (nonatomic, assign) BOOL pauseAfterRejectFood;       // Default YES
@property (nonatomic, assign) NSInteger pauseDurationSec;      // Default 120 (2 mins)
@property (nonatomic, assign) BOOL autoKillAndRelaunchApp;     // Default NO (user can toggle ON)
@property (nonatomic, assign) NSInteger relaunchLeadSec;       // Default 15s before pause ends
@property (nonatomic, copy)   NSString *driverAppBundleID;     // Auto-detected or user-picked
@property (nonatomic, copy)   NSString *driverAppExecName;
@property (nonatomic, copy)   NSString *driverAppDisplayName;

// 3. Navigation Relay Bridge (iPhone 8 -> Second Phone via ntfy + Bark APNs + /map.html)
@property (nonatomic, assign) BOOL mapRelayEnabled;            // Default YES
@property (nonatomic, copy)   NSString *mapRelayTopic;         // Unique secret channel code (e.g. vf-map-8a92k1)
@property (nonatomic, copy)   NSString *mapRelayBarkKey;       // Optional Bark device key / URL for 0.2s instant iOS APNs push
@property (nonatomic, assign) BOOL mapRelayReturnToDriver;     // Default YES (bounce right back to Xanh SM)
@property (nonatomic, assign) BOOL autoRelayPhoneToBark;       // Default YES (push extracted customer phone tel:// to Bark iPhone 16)

// 3B. Full Daily Logging & Rate-Limit-Safe Telegram Sync (v5.6.4)
@property (nonatomic, assign) BOOL telegramLogEnabled;         // Default NO
@property (nonatomic, copy)   NSString *telegramBotToken;      // Bot token from @BotFather
@property (nonatomic, copy)   NSString *telegramChatId;        // Personal DM (>0) or Group/Channel (<0) chat_id
@property (nonatomic, assign) NSInteger telegramLogMode;       // 0 = Order Cards Only, 1 = Full (Order Cards + Batched System Log)
@property (nonatomic, assign) BOOL telegramAutoSendDailyFile;  // Default YES (send summary + .log/.jsonl via sendDocument at 00:00 reset)

// 4. Coordinate Settings (4 Core Buttons: Close X, Accept, Offline Power, Online Start)
@property (nonatomic, assign) CoordMode coordMode;

// Mode 0: Auto OCR Anchor + Offset
@property (nonatomic, assign) double closeXRatio;              // Measured 0.903 (339pt / 375pt)
@property (nonatomic, assign) double closeOffsetX;
@property (nonatomic, assign) double closeOffsetY;
@property (nonatomic, assign) double acceptOffsetX;
@property (nonatomic, assign) double acceptOffsetY;
@property (nonatomic, assign) double onlineOffsetX;
@property (nonatomic, assign) double onlineOffsetY;

// Mode 1: Fixed Manual Coordinates (Measured from real iPhone 8 screenshots)
@property (nonatomic, assign) double manualCloseX;             // Default 339.0
@property (nonatomic, assign) double manualCloseY;             // Default 52.0
@property (nonatomic, assign) double manualAcceptX;            // Default 187.0
@property (nonatomic, assign) double manualAcceptY;            // Default 640.0
@property (nonatomic, assign) double manualOfflineX;           // Default 40.0  (Teal power [Power])
@property (nonatomic, assign) double manualOfflineY;           // Default 455.0
@property (nonatomic, assign) double manualOnlineX;            // Default 187.0 ('Mở nhận chuyến')
@property (nonatomic, assign) double manualOnlineY;            // Default 307.0

// 5. Timing & Humanizer (ms)
@property (nonatomic, assign) NSInteger scanIntervalMs;        // Default 350
@property (nonatomic, assign) NSInteger acceptDelayMinMs;      // Default 180
@property (nonatomic, assign) NSInteger acceptDelayMaxMs;      // Default 420
@property (nonatomic, assign) NSInteger rejectDelayMinMs;      // Default 400
@property (nonatomic, assign) NSInteger rejectDelayMaxMs;      // Default 850
@property (nonatomic, assign) double jitterRadiusPt;           // Default 5.0
@property (nonatomic, assign) NSInteger holdMinMs;             // Default 45
@property (nonatomic, assign) NSInteger holdMaxMs;             // Default 85
@property (nonatomic, assign) NSInteger cooldownMs;            // Default 2500

+ (instancetype)loadFromDisk;
- (void)saveToDiskAndNotify:(BOOL)sendNotify;

@end

// Text normalization helper: lowercase + strip Vietnamese accents + đ->d
static inline NSString *NormalizeVNText(NSString *input) {
    if (!input || input.length == 0) return @"";
    NSMutableString *mutableStr = [input.lowercaseString mutableCopy];
    [mutableStr replaceOccurrencesOfString:@"đ" withString:@"d" options:0 range:NSMakeRange(0, mutableStr.length)];
    CFStringTransform((__bridge CFMutableStringRef)mutableStr, NULL, kCFStringTransformStripCombiningMarks, false);
    return [mutableStr copy];
}

// Local calendar YYYY-MM-DD using NSCalendar + systemTimeZone (immune to root daemon UTC localtime_r drift!)
static inline NSString *LocalCalendarDateYMDForEpoch(double epochSec, NSTimeZone *tzOverride) {
    double useEpoch = (epochSec > 0.0) ? epochSec : [[NSDate date] timeIntervalSince1970];
    NSTimeZone *tz = tzOverride;
    if (!tz) {
        static double sLastTZResetEpoch = 0.0;
        if (fabs(useEpoch - sLastTZResetEpoch) >= 60.0) {
            [NSTimeZone resetSystemTimeZone];
            sLastTZResetEpoch = useEpoch;
        }
        tz = [NSTimeZone systemTimeZone];
    }
    NSCalendar *cal = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    if (!cal) return @"";
    cal.timeZone = tz ?: [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
    NSDate *dt = [NSDate dateWithTimeIntervalSince1970:useEpoch];
    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:dt];
    if (c.year < 2000 || c.month < 1 || c.month > 12 || c.day < 1 || c.day > 31) return @"";
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld", (long)c.year, (long)c.month, (long)c.day];
}

// Local minutes-of-day window check (0..1439, supports overnight wrap e.g. 20:00 -> 08:00 in VN systemTimeZone)
static inline BOOL IsLocalTimeWithinNightWindow(double epochSec,
                                                NSInteger startMin,
                                                NSInteger endMin,
                                                NSTimeZone *tzOverride) {
    double useEpoch = (epochSec > 0.0) ? epochSec : [[NSDate date] timeIntervalSince1970];
    NSTimeZone *tz = tzOverride;
    if (!tz) {
        static double sLastNightTZResetEpoch = 0.0;
        if (fabs(useEpoch - sLastNightTZResetEpoch) >= 60.0) {
            [NSTimeZone resetSystemTimeZone];
            sLastNightTZResetEpoch = useEpoch;
        }
        tz = [NSTimeZone systemTimeZone];
    }
    NSCalendar *cal = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    if (!cal) return NO;
    cal.timeZone = tz ?: [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
    NSDate *dt = [NSDate dateWithTimeIntervalSince1970:useEpoch];
    NSDateComponents *c = [cal components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:dt];
    if (c.hour < 0 || c.hour > 23 || c.minute < 0 || c.minute > 59) return NO;
    NSInteger curMin = c.hour * 60 + c.minute;
    NSInteger s = ((startMin % 1440) + 1440) % 1440;
    NSInteger e = ((endMin % 1440) + 1440) % 1440;
    if (s == e) return YES;
    if (s < e) {
        return (curMin >= s && curMin < e);
    }
    return (curMin >= s || curMin < e);
}

static inline NSString *FormatMinutesOfDayHHMM(NSInteger mins) {
    NSInteger m = ((mins % 1440) + 1440) % 1440;
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)(m / 60), (long)(m % 60)];
}

// Shared 00:00 daily rollover helper (used by pind worker, SecretConfigViewController UI, and verification suite).
// Runs whenever cfg.arAutoResetDaily == YES (100% independent of cfg.arGuardEnabled!).
// Returns YES strictly when a midnight day rollover reset occurred.
static inline BOOL ApplyDailyMidnightResetToState(RuntimeDaemonState *st,
                                                  FilterConfig *cfg,
                                                  double nowEpoch,
                                                  NSTimeZone *tzOverride,
                                                  NSString * __strong *outPrevSummary) {
    if (outPrevSummary) *outPrevSummary = nil;
    if (!st || !cfg) return NO;

    double useEpoch = (nowEpoch > 0.0) ? nowEpoch : [[NSDate date] timeIntervalSince1970];
    NSString *todayYMD = LocalCalendarDateYMDForEpoch(useEpoch, tzOverride);
    if (todayYMD.length != 10) return NO;

    BOOL shouldRollover = NO;
    NSString *prevDateLabel = @"";

    if (st.arTrackingDateYMD.length == 10) {
        if (![st.arTrackingDateYMD isEqualToString:todayYMD]) {
            shouldRollover = YES;
            prevDateLabel = st.arTrackingDateYMD;
        }
    } else {
        // Legacy state migration: if arTrackingDateYMD was never stamped yet, check workerHeartbeatEpoch!
        if ((st.statAcceptedCount > 0 || st.statRejectedCount > 0 || st.arServerPct >= 0.0) &&
            st.workerHeartbeatEpoch > 0.0) {
            NSString *hbYMD = LocalCalendarDateYMDForEpoch(st.workerHeartbeatEpoch, tzOverride);
            if (hbYMD.length == 10 && ![hbYMD isEqualToString:todayYMD]) {
                shouldRollover = YES;
                prevDateLabel = hbYMD;
            }
        }
    }

    if (cfg.arAutoResetDaily && shouldRollover) {
        NSInteger prevAcc = MAX(0, st.statAcceptedCount);
        NSInteger prevRej = MAX(0, st.statRejectedCount);
        NSInteger prevTot = prevAcc + prevRej;
        if (outPrevSummary) {
            if (prevTot > 0) {
                double prevPct = 100.0 * (double)prevAcc / (double)prevTot;
                *outPrevSummary = [NSString stringWithFormat:@"[00:00 RESET] Tổng kết %@: Nhận %ld / Hủy %ld (%.1f%%) -> Sang ngày mới %@ (0/0)!",
                                   prevDateLabel, (long)prevAcc, (long)prevRej, prevPct, todayYMD];
            } else {
                *outPrevSummary = [NSString stringWithFormat:@"[00:00 RESET] Sang ngày mới %@ -> Đã đưa bộ đếm về 0/0!", todayYMD];
            }
        }
        st.statAcceptedCount     = 0;
        st.statRejectedCount     = 0;
        st.arRecoveryActive      = NO;
        st.arRecoveryTier        = ARRecoveryTierNormal;
        st.arEffectivePct        = -1.0;
        st.arServerPct           = -1.0;
        st.arServerSyncEpoch     = 0.0;
        st.arServerRank          = @"";
        st.arUnlockNotifiedToday = NO;
        st.arTrackingDateYMD     = todayYMD;
        return YES;
    }

    if (st.arTrackingDateYMD.length == 0 && !shouldRollover) {
        st.arTrackingDateYMD = todayYMD;
    }
    return NO;
}

// Daemon, App Lifecycle, Map Relay & System Helpers (implemented in TSUtil.m)
int spawnRoot(NSString *path, NSArray<NSString *> *args);
NSString *resolveLiveAppPindBinaryPath(void);
pid_t getRunningDaemonPID(void);
pid_t getRunningWatchdogPID(void);
BOOL startFilterDaemonIfNeeded(void);
BOOL forceRestartFilterDaemon(void);
void stopFilterDaemon(void);
BOOL readMasterEnabledSafely(BOOL defaultIfUnreadable);
BOOL writeStringUnprotectedAtomically(NSString *str, NSString *path);
void upgradeSharedFilesProtectionNone(void);

NSArray<InstalledAppInfo *> *listInstalledUserApps(void);
InstalledAppInfo *autoDetectDriverApp(void);
NSString *findLocalGoogleMapsBundlePath(void);
BOOL isGoogleMapsInstalledOnDevice(void);
BOOL syncGoogleMapsSchemeInterceptionForConfig(FilterConfig *config);
BOOL forceRestoreGoogleMapsIconNow(void);
BOOL forwardNavigationURLToLocalGoogleMaps(NSString *rawURLString);
void syncGreenSMExternalNavigationPreferenceIfNeeded(void);
BOOL bundleIDMatchesDriverApp(NSString *bid, FilterConfig *config);
BOOL isDriverAppTrulyFrontmostAndOursBackgrounded(NSString *targetBid);
NSString *resolveEffectiveDriverBundleID(NSString *configuredBid, NSString *callerSourceTag);
void returnToDriverAppReliably(NSString *configuredBid, NSString *callerSourceTag);
BOOL killAppByBundleIDAndExec(NSString *bundleID, NSString *execName);
BOOL launchAppByBundleID(NSString *bundleID);

NSString *generateRandomMapRelayTopic(void);
NSString *sanitizeMapRelayTopic(NSString *rawTopic);
NSString *sanitizeBarkKeyOrURL(NSString *rawInput);
void fetchBarkKeyFromNtfyTopicAsync(NSString *topic, void (^completion)(NSString *foundBarkKey, NSString *detail));
NSString *buildMapRelayViewerURLString(NSString *topic);
BOOL parseNavigationTargetFromString(NSString *rawInput,
                                     BOOL *outHasCoords,
                                     double *outLat,
                                     double *outLng,
                                     NSString * __strong *outQueryLabel);
void dispatchMapRelayPayloadAsync(double lat,
                                  double lng,
                                  BOOL hasCoords,
                                  NSString *queryLabel,
                                  NSString *sourceTag,
                                  FilterConfig *config,
                                  void (^completion)(BOOL ok, NSString *detail));
void dispatchPhoneCallBarkRelayAsync(NSString *normalizedPhone,
                                     NSString *actorLabel,
                                     NSString *serviceTitle,
                                     NSString *orderId,
                                     FilterConfig *config);
BOOL enqueueAndTriggerMapRelayFromURLString(NSString *rawInput,
                                            NSString *sourceTag,
                                            BOOL allowReturnToDriver,
                                            void (^completion)(BOOL ok, NSString *detail));
void processPendingMapRelayQueueIfAny(FilterConfig *config);
BOOL isMapRelayInFlight(void);

NSString *currentFrontmostAppBundleIDForConfig(FilterConfig *config);
BOOL isDriverAppCurrentlyForeground(FilterConfig *config);
void resetFrontmostAppMonitors(void);
BOOL isDeviceScreenLocked(void);
BOOL isLowRAMDevice(void);
uint64_t currentProcessFootprintMB(void);

typedef void (^DaemonLogLineSinkBlock)(NSString *formattedLine);
void setDaemonLogLineSink(DaemonLogLineSinkBlock sink);
void appendDaemonLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
NSString *readDaemonLogs(void);
void clearDaemonLogs(void);
NSString *dailyFullLogFilePathForDateYMD(NSString *dateYMD);
NSString *dailyOrderJSONLFilePathForDateYMD(NSString *dateYMD);
NSArray<NSString *> *listAvailableDailyLogDateYMDs(void);
void pruneOldDailyLogsKeepingDays(NSInteger keepDays);
void appendStructuredOrderLogRecord(NSDictionary *recordDict);
NSArray<NSDictionary *> *loadStructuredOrderLogsForDateYMD(NSString *dateYMD);
NSArray<NSString *> *loadRawFullLogLinesForDateYMD(NSString *dateYMD);
void clearDailyLogsForDateYMD(NSString *dateYMD);
void triggerHapticFeedback(BOOL isAccept);

#endif /* SharedConfig_h */
