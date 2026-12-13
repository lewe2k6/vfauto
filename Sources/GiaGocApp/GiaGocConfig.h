#ifndef GiaGocConfig_h
#define GiaGocConfig_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "SharedConfig.h"

#define kGiaGocBundleID         @"com.vn.utility.giagoc"
#define kGiaGocAppFolderName    @"GiaGocLive.app"
#define kGiaGocVersion          @"1.1.0"

#define kGiaGocConfigPath       @"/var/mobile/Library/Preferences/com.vn.utility.giagoc.plist"
#define kGiaGocStatePath        @"/var/mobile/Library/Preferences/com.vn.utility.giagoc.state.plist"
#define kGiaGocHistoryPath      @"/var/mobile/Library/Preferences/com.vn.utility.giagoc.hist.jsonl"
#define kGiaGocWorkerPidPath    @"/var/mobile/Library/Preferences/com.vn.utility.giagoc.pid"
#define kGiaGocWatchdogPidPath  @"/var/mobile/Library/Preferences/com.vn.utility.giagoc.watchdog.pid"

#define kGiaGocNotifyReload     "com.vn.utility.giagoc.reload"
#define kGiaGocNotifyStop       "com.vn.utility.giagoc.stop"
#define kGiaGocNotifyStats      "com.vn.utility.giagoc.stats"
#define kGiaGocNotifyTestPopup  "com.vn.utility.giagoc.testpopup"

typedef NS_ENUM(NSInteger, GiaGocPopupPosition) {
    GiaGocPopupPositionTop    = 0, // y = 108pt (clear of top [X] at y=52pt)
    GiaGocPopupPositionMiddle = 1, // y = 260pt (center screen)
    GiaGocPopupPositionBottom = 2  // y = 495pt (just above bottom Accept at y=640pt)
};

@interface GiaGocConfig : NSObject
@property (nonatomic, assign) BOOL masterEnabled;
@property (nonatomic, assign) BOOL statusPillEnabled;      // Default YES (Status bar pill x=215..307pt)
@property (nonatomic, assign) BOOL farePopupEnabled;       // Default YES (Big 3s Original Fare popup)
@property (nonatomic, assign) double popupDurationSec;     // Default 3.0s (clamped 1.5..6.0s)
@property (nonatomic, assign) GiaGocPopupPosition popupPosition; // Default Top (y=108pt)
@property (nonatomic, copy)   NSString *driverAppBundleID; // Default "vn.gsm.md"

+ (instancetype)loadFromDisk;
- (void)saveToDiskAndNotify:(BOOL)sendNotify;
@end

@interface GiaGocRuntimeState : NSObject
@property (nonatomic, assign) NSInteger seenCountToday;
@property (nonatomic, copy)   NSString *trackingDateYMD;
@property (nonatomic, assign) double workerHeartbeatEpoch;
@property (nonatomic, copy)   NSString *daemonBinaryPath;
@property (nonatomic, copy)   NSString *statusText;
@property (nonatomic, copy)   NSString *containerStatus;

+ (instancetype)loadState;
- (void)saveStateAndNotify:(BOOL)sendNotify;
@end

int spawnRootGiaGoc(NSString *path, NSArray<NSString *> *args);
NSString *resolveLiveGiaGocDaemonPath(void);
pid_t getRunningGiaGocWorkerPID(void);
pid_t getRunningGiaGocWatchdogPID(void);
BOOL startGiaGocDaemonIfNeeded(void);
void stopGiaGocDaemon(void);
BOOL isGiaGocScreenLocked(void);
void appendGiaGocHistoryRecord(NSDictionary *rec);
NSArray<NSDictionary *> *loadGiaGocHistoryRecords(void);
void clearGiaGocHistoryRecords(void);
NSString *formatGiaGocVND(NSInteger vnd);

#endif /* GiaGocConfig_h */
