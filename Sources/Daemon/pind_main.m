#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <fcntl.h>
#import <limits.h>
#import <notify.h>
#import <signal.h>
#import <spawn.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/select.h>
#import <sys/wait.h>
#import <unistd.h>
#import <stdlib.h>
#import <malloc/malloc.h>
#import <math.h>
#import <string.h>
#import "SharedConfig.h"
#import "ScreenTouchEngine.h"
#import "OrderScanner.h"
#import "HanoiFoodFilterEngine.h"
#import "GSMOrderPayloadSniffer.h"
#import "StealthStatusPillHUD.h"
#import "TelegramLogRelay.h"

#ifndef POSIX_SPAWN_CLOEXEC_DEFAULT
#define POSIX_SPAWN_CLOEXEC_DEFAULT 0x4000
#endif

extern char **environ;

typedef struct {
    int32_t priority;
    uint64_t user_data;
} jetsam_priority_props_t;

typedef struct {
    int32_t memlimit_active;
    uint32_t memlimit_active_attr;
    int32_t memlimit_inactive;
    uint32_t memlimit_inactive_attr;
} jetsam_memlimit_props_t;

typedef int (*memorystatus_control_f)(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t buffersize);
typedef int (*posix_spawnattr_setjetsam_ext_f)(posix_spawnattr_t *attr, short flags, int priority, int memlimit_active, int memlimit_inactive);

#define MEMSTAT_CMD_SET_PRIORITY_PROPS   2
#define MEMSTAT_CMD_SET_HIGH_WATER_MARK  5
#define MEMSTAT_CMD_SET_MEMLIMIT_PROPS   7
#define MEMSTAT_CMD_SET_IS_MANAGED_V1    15
#define MEMSTAT_CMD_SET_IS_MANAGED_V2    16
#define MEMSTAT_CMD_SET_IS_FREEZABLE_V1  17
#define MEMSTAT_CMD_SET_IS_FREEZABLE_V2  18
#define MEMSTAT_FLAG_SET_PRIORITY_ASSERT 0x1
#define POSIX_SPAWN_JETSAM_SET_FLAG      0x0001
// XNU bsd/sys/kern_memorystatus.h (iOS 15/16 uses 0..210 scale: BACKGROUND=30, FOREGROUND=100, HOME=160, IMPORTANT=180, CRITICAL=190!)
// NEVER use 18/19 (legacy iOS 7 scale) — on iOS 15/16, 18/19 sits BELOW BACKGROUND (30) and gets killed FIRST on lock screen!
#define JETSAM_PRIO_CRITICAL             190
#define JETSAM_PRIO_IMPORTANT            170
#define JETSAM_PRIO_WORKER_SAFE          170

#define kExitCodeProactiveRAMTrim        42

static void configureSpawnAttrJetsam(posix_spawnattr_t *attr, int priority) {
    if (!attr) return;
    static posix_spawnattr_setjetsam_ext_f sFnSetJetsam = NULL;
    static dispatch_once_t onceTok;
    dispatch_once(&onceTok, ^{
        sFnSetJetsam = (posix_spawnattr_setjetsam_ext_f)dlsym(RTLD_DEFAULT, "posix_spawnattr_setjetsam_ext");
    });
    if (sFnSetJetsam) {
        sFnSetJetsam(attr, POSIX_SPAWN_JETSAM_SET_FLAG, priority, -1, -1);
    }
}

static void applyJetsamBandAndUnlimitedNonFatalMemlimitToPid(pid_t targetPid, int32_t priority) {
    memorystatus_control_f fnMemCtl = (memorystatus_control_f)dlsym(RTLD_DEFAULT, "memorystatus_control");
    if (!fnMemCtl) return;

    uid_t savedEuid = geteuid();
    BOOL elevated = NO;
    if (savedEuid != 0 && getuid() == 0) {
        if (seteuid(0) == 0) {
            elevated = YES;
        }
    }

    // XNU kern_memorystatus.c requires flags = MEMORYSTATUS_SET_PRIORITY_ASSERTION (0x1) for command 2; also call flags = 0 as fallback.
    jetsam_priority_props_t prioProps = { priority, 0 };
    fnMemCtl(MEMSTAT_CMD_SET_PRIORITY_PROPS, targetPid, MEMSTAT_FLAG_SET_PRIORITY_ASSERT, &prioProps, sizeof(prioProps));
    fnMemCtl(MEMSTAT_CMD_SET_PRIORITY_PROPS, targetPid, 0, &prioProps, sizeof(prioProps));

    // Set non-fatal unlimited (-1) active/inactive memory limits (NEVER call command 6 SET_TASK_LIMIT which is fatal under Camera ISP spikes!)
    jetsam_memlimit_props_t limProps = { -1, 0, -1, 0 };
    fnMemCtl(MEMSTAT_CMD_SET_MEMLIMIT_PROPS,  targetPid, 0, &limProps, sizeof(limProps));
    fnMemCtl(MEMSTAT_CMD_SET_HIGH_WATER_MARK, targetPid, (uint32_t)-1, NULL, 0);

    // Unmanage from RunningBoard / AppSwitcher Jetsam freezing across iOS 15 & iOS 16 command numbers
    fnMemCtl(MEMSTAT_CMD_SET_IS_MANAGED_V1,   targetPid, 0, NULL, 0);
    fnMemCtl(MEMSTAT_CMD_SET_IS_MANAGED_V2,   targetPid, 0, NULL, 0);
    fnMemCtl(MEMSTAT_CMD_SET_IS_FREEZABLE_V1, targetPid, 0, NULL, 0);
    fnMemCtl(MEMSTAT_CMD_SET_IS_FREEZABLE_V2, targetPid, 0, NULL, 0);

    if (elevated) {
        seteuid(savedEuid);
    }
}

static void ignoreBenignDaemonSignals(void) {
    signal(SIGHUP,  SIG_IGN);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGXCPU, SIG_IGN);
    signal(SIGXFSZ, SIG_IGN);
}

static pid_t readRawPidValueFromFile(NSString *path) {
    if (!path) return 0;
    NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingUncached error:nil];
    if (!d || d.length == 0) return 0;
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    return s ? (pid_t)[s intValue] : 0;
}

static void unlinkPidFileIfOwnedByMe(NSString *path) {
    pid_t owner = readRawPidValueFromFile(path);
    if (owner == getpid()) {
        unlink([path fileSystemRepresentation]);
    }
}

static void applyWatchdogJetsamToPid(pid_t targetPid) {
    applyJetsamBandAndUnlimitedNonFatalMemlimitToPid(targetPid, JETSAM_PRIO_CRITICAL);
}

static void applyWorkerJetsamToPid(pid_t targetPid) {
    applyJetsamBandAndUnlimitedNonFatalMemlimitToPid(targetPid, JETSAM_PRIO_IMPORTANT);
}

static void ensureSharedFilesPermissions(void) {
    upgradeSharedFilesProtectionNone();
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
    for (NSString *p in paths) {
        const char *cPath = [p fileSystemRepresentation];
        if (cPath && access(cPath, F_OK) == 0) {
            if (geteuid() == 0) {
                chown(cPath, 501, 501);
            }
            chmod(cPath, 0666);
        }
    }
}

#pragma mark - Watchdog Supervisor (~0.8 MB RAM, Zero Vision/GPU Footprint)

static volatile BOOL gWatchdogExit = NO;

static void handleWatchdogSignal(int sig) {
    gWatchdogExit = YES;
}

static void killAllOtherPindProcesses(void) {
    pid_t me = getpid();
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0) {
        pid_t oldWd = getRunningWatchdogPID();
        if (oldWd > 1 && oldWd != me) { kill(oldWd, SIGTERM); usleep(80000); kill(oldWd, SIGKILL); }
        pid_t oldWk = getRunningDaemonPID();
        if (oldWk > 1 && oldWk != me) { kill(oldWk, SIGTERM); usleep(80000); kill(oldWk, SIGKILL); }
        return;
    }

    size_t allocLen = len + sizeof(struct kinfo_proc) * 16;
    struct kinfo_proc *procs = (struct kinfo_proc *)malloc(allocLen);
    if (!procs) return;

    if (sysctl(mib, 4, procs, &allocLen, NULL, 0) == 0) {
        size_t count = allocLen / sizeof(struct kinfo_proc);
        BOOL killedAny = NO;
        for (size_t i = 0; i < count; i++) {
            pid_t p = procs[i].kp_proc.p_pid;
            if (p > 1 && p != me && strncmp(procs[i].kp_proc.p_comm, "pind", 4) == 0) {
                kill(p, SIGTERM);
                killedAny = YES;
            }
        }
        if (killedAny) {
            usleep(90000);
            for (size_t i = 0; i < count; i++) {
                pid_t p = procs[i].kp_proc.p_pid;
                if (p > 1 && p != me && strncmp(procs[i].kp_proc.p_comm, "pind", 4) == 0) {
                    if (kill(p, 0) == 0) {
                        kill(p, SIGKILL);
                    }
                }
            }
        }
    }
    free(procs);
}

static int runStopMain(void) {
    killAllOtherPindProcesses();
    unlink([kWatchdogPidPath fileSystemRepresentation]);
    unlink([kDaemonPidPath fileSystemRepresentation]);
    @autoreleasepool {
        if (!readMasterEnabledSafely(NO)) {
            FilterConfig *cfg = [FilterConfig loadFromDisk];
            cfg.masterEnabled = NO;
            syncGoogleMapsSchemeInterceptionForConfig(cfg);
            ensureSharedFilesPermissions();
        }
    }
    return 0;
}

static int runSyncGmapsSchemeMain(void) {
    @autoreleasepool {
        ensureSharedFilesPermissions();
        FilterConfig *cfg = [FilterConfig loadFromDisk];
        syncGoogleMapsSchemeInterceptionForConfig(cfg);
        ensureSharedFilesPermissions();
    }
    return 0;
}

static int runReturnToAppMain(const char *rawBid) {
    @autoreleasepool {
        ignoreBenignDaemonSignals();
        NSString *argBid = (rawBid && rawBid[0] != '\0') ? [NSString stringWithUTF8String:rawBid] : nil;
        FilterConfig *cfg = [FilterConfig loadFromDisk];
        NSString *targetBid = resolveEffectiveDriverBundleID(cfg.driverAppBundleID, argBid);
        if (targetBid.length == 0) return 1;

        const useconds_t delaysUs[6] = { 240000, 320000, 380000, 450000, 520000, 600000 };
        for (int i = 0; i < 6; i++) {
            usleep(delaysUs[i]);
            if (isDeviceScreenLocked()) break;
            if (i >= 1 && isDriverAppTrulyFrontmostAndOursBackgrounded(targetBid)) {
                break;
            }
            launchAppByBundleID(targetBid);
            if (isDriverAppTrulyFrontmostAndOursBackgrounded(targetBid)) {
                break;
            }
        }
    }
    return 0;
}

static int runKillPidMain(pid_t targetPid) {
    if (targetPid <= 50 || targetPid == getpid()) return 1;
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, (int)targetPid };
    struct kinfo_proc info;
    size_t len = sizeof(info);
    memset(&info, 0, sizeof(info));
    if (sysctl(mib, 4, &info, &len, NULL, 0) == 0 && len > 0) {
        const char *comm = info.kp_proc.p_comm;
        if (strncmp(comm, "SpringBoard", 11) == 0 ||
            strncmp(comm, "backboardd", 10) == 0 ||
            strncmp(comm, "launchd", 7) == 0) {
            return 1;
        }
    }
    kill(targetPid, SIGTERM);
    usleep(60000);
    kill(targetPid, SIGKILL);
    return 0;
}

static int runDaemonizeMain(const char *execPath) {
    ignoreBenignDaemonSignals();
    setsid();
    for (int fd = 3; fd < 128; fd++) {
        close(fd);
    }

    char resolvedPath[PATH_MAX];
    const char *finalPath = execPath;
    if (execPath && realpath(execPath, resolvedPath) != NULL) {
        finalPath = resolvedPath;
    }

    @autoreleasepool {
        NSString *execStr = [NSString stringWithUTF8String:finalPath];
        int res = spawnRoot(execStr, @[@"--watchdog"]);
        if (res <= 0) {
            posix_spawn_file_actions_t fa;
            posix_spawn_file_actions_init(&fa);
            posix_spawn_file_actions_addopen(&fa, STDIN_FILENO,  "/dev/null", O_RDONLY, 0);
            posix_spawn_file_actions_addopen(&fa, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
            posix_spawn_file_actions_addopen(&fa, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

            posix_spawnattr_t attr;
            posix_spawnattr_init(&attr);
            posix_spawnattr_setpgroup(&attr, 0);
            configureSpawnAttrJetsam(&attr, JETSAM_PRIO_CRITICAL);
            posix_spawnattr_setflags(&attr, (short)(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT));

            char *cArgv[3] = { (char *)finalPath, "--watchdog", NULL };
            pid_t wdPid = 0;
            if (posix_spawn(&wdPid, finalPath, &fa, &attr, cArgv, environ) != 0) {
                posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
                posix_spawn(&wdPid, finalPath, &fa, &attr, cArgv, environ);
            }
            posix_spawn_file_actions_destroy(&fa);
            posix_spawnattr_destroy(&attr);
        }
    }

    // Exit immediately so launchd (PID 1) adopts Watchdog cleanly outside UI App Switcher coalition!
    _exit(0);
    return 0;
}

static BOOL isMasterConfirmedDisabledTwice(void) {
    if (readMasterEnabledSafely(YES)) {
        return NO;
    }
    usleep(250000);
    return !readMasterEnabledSafely(YES);
}

static int runWatchdogMain(const char *execPath) {
    pid_t me = getpid();
    char resolvedExec[PATH_MAX];
    const char *workerExecPath = execPath;
    if (execPath && realpath(execPath, resolvedExec) != NULL) {
        workerExecPath = resolvedExec;
    }

    @autoreleasepool {
        ignoreBenignDaemonSignals();
        signal(SIGTERM, handleWatchdogSignal);
        signal(SIGINT,  handleWatchdogSignal);
        setsid();

        // Terminate any previous watchdog or worker instance cleanly while uid=0
        killAllOtherPindProcesses();

        // Watchdog (~0.8 MB) keeps band 18; Worker runs at band 12 below iOS network daemons
        applyWatchdogJetsamToPid(me);
        ensureSharedFilesPermissions();

        NSString *wdPidStr = [NSString stringWithFormat:@"%d", me];
        NSString *myExecStr = workerExecPath ? [NSString stringWithUTF8String:workerExecPath] : @"";
        writeStringUnprotectedAtomically(wdPidStr, kWatchdogPidPath);

        // Sync Google Maps scheme interception asynchronously on background queue so Watchdog spawns Worker immediately (0ms)!
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
            @autoreleasepool {
                FilterConfig *bootCfg = [FilterConfig loadFromDisk];
                if (!bootCfg.masterEnabled && readMasterEnabledSafely(YES)) {
                    bootCfg.masterEnabled = YES;
                }
                syncGoogleMapsSchemeInterceptionForConfig(bootCfg);
                ensureSharedFilesPermissions();
            }
        });

        dispatch_queue_t wdQ = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
        int stopTok = 0;
        notify_register_dispatch(kNotifyStopDaemon, &stopTok, wdQ, ^(int t) {
            gWatchdogExit = YES;
        });

        while (!gWatchdogExit) {
            @autoreleasepool {
                if (isMasterConfirmedDisabledTwice()) {
                    appendDaemonLog(@"[WATCHDOG] Công tắc tổng TẮT -> Dừng Lõi Ngầm an toàn.");
                    break;
                }

                // TROLLSTORE OVER-INSTALL / UNINSTALL SELF-MIGRATION:
                // If user updated/reinstalled .tipa via TrollStore (old UUID folder deleted -> ENOENT, or new UUID folder created),
                // automatically hand over supervision to the newly installed pind binary without requiring app reinstall!
                BOOL myBinaryMissing = (!workerExecPath || access(workerExecPath, X_OK) != 0);
                NSString *livePindPath = resolveLiveAppPindBinaryPath();
                BOOL newBundleInstalled = (livePindPath.length > 0 &&
                                           myExecStr.length > 0 &&
                                           ![livePindPath isEqualToString:myExecStr] &&
                                           access([livePindPath fileSystemRepresentation], X_OK) == 0);
                if (myBinaryMissing || newBundleInstalled) {
                    if (livePindPath.length > 0 && access([livePindPath fileSystemRepresentation], X_OK) == 0) {
                        appendDaemonLog(@"[WATCHDOG] Phát hiện bản cài mới qua TrollStore -> Tự chuyển sang Lõi mới ngay!");
                        unlinkPidFileIfOwnedByMe(kWatchdogPidPath);
                        chmod([livePindPath fileSystemRepresentation], 0755);
                        spawnRoot(livePindPath, @[@"--daemonize"]);
                    } else {
                        unlinkPidFileIfOwnedByMe(kWatchdogPidPath);
                        unlink([kDaemonPidPath fileSystemRepresentation]);
                    }
                    break;
                }

                if (readRawPidValueFromFile(kWatchdogPidPath) != me) {
                    writeStringUnprotectedAtomically(wdPidStr, kWatchdogPidPath);
                }

                posix_spawn_file_actions_t fa;
                posix_spawn_file_actions_init(&fa);
                posix_spawn_file_actions_addopen(&fa, STDIN_FILENO,  "/dev/null", O_RDONLY, 0);
                posix_spawn_file_actions_addopen(&fa, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
                posix_spawn_file_actions_addopen(&fa, STDERR_FILENO, "/dev/null", O_WRONLY, 0);

                posix_spawnattr_t attr;
                posix_spawnattr_init(&attr);
                configureSpawnAttrJetsam(&attr, JETSAM_PRIO_IMPORTANT);
                posix_spawnattr_setflags(&attr, (short)POSIX_SPAWN_CLOEXEC_DEFAULT);

                char *childArgv[3];
                childArgv[0] = (char *)workerExecPath;
                childArgv[1] = "--worker";
                childArgv[2] = NULL;

                pid_t workerPid = 0;
                int spRet = posix_spawn(&workerPid, workerExecPath, &fa, &attr, childArgv, environ);
                if (spRet != 0) {
                    spRet = posix_spawn(&workerPid, workerExecPath, &fa, NULL, childArgv, environ);
                }
                posix_spawn_file_actions_destroy(&fa);
                posix_spawnattr_destroy(&attr);

                if (spRet != 0 || workerPid <= 0) {
                    usleep(500000);
                    continue;
                }

                applyWorkerJetsamToPid(workerPid);

                int status = 0;
                int tickCount = 0;
                BOOL workerAlive = YES;
                BOOL migrateToNewBundle = NO;
                NSString *migrateTarget = nil;
                double lastLoopWallEpoch = [[NSDate date] timeIntervalSince1970];
                double wakeGraceUntilEpoch = lastLoopWallEpoch + 14.0;

                while (workerAlive && !gWatchdogExit) {
                    pid_t w = waitpid(workerPid, &status, WNOHANG);
                    if (w == workerPid || (w == -1)) {
                        workerAlive = NO;
                        break;
                    }

                    double nowWall = [[NSDate date] timeIntervalSince1970];
                    if (nowWall - lastLoopWallEpoch > 3.0) {
                        // Device just woke up from iOS deep sleep -> grant Worker 25s grace to refresh heartbeat
                        wakeGraceUntilEpoch = nowWall + 25.0;
                    }
                    lastLoopWallEpoch = nowWall;

                    tickCount++;
                    if (tickCount % 20 == 0) { // Every ~5s self-heal PID file, Jetsam band, TrollStore update, master switch & heartbeat
                        @autoreleasepool {
                            applyWatchdogJetsamToPid(me);
                            applyWorkerJetsamToPid(workerPid);
                            if (readRawPidValueFromFile(kWatchdogPidPath) != me) {
                                writeStringUnprotectedAtomically(wdPidStr, kWatchdogPidPath);
                            }
                            if (isMasterConfirmedDisabledTwice()) {
                                appendDaemonLog(@"[WATCHDOG] Công tắc tổng TẮT -> Dừng Lõi Ngầm an toàn.");
                                gWatchdogExit = YES;
                                break;
                            }
                            BOOL curBinGone = (!workerExecPath || access(workerExecPath, X_OK) != 0);
                            if (curBinGone || (tickCount % 240 == 0)) {
                                NSString *curLive = resolveLiveAppPindBinaryPath();
                                if (curBinGone || (curLive.length > 0 && myExecStr.length > 0 && ![curLive isEqualToString:myExecStr])) {
                                    migrateToNewBundle = YES;
                                    migrateTarget = curLive;
                                    gWatchdogExit = YES;
                                    break;
                                }
                            }
                            if (nowWall > wakeGraceUntilEpoch && !isDeviceScreenLocked()) {
                                RuntimeDaemonState *st = [RuntimeDaemonState loadState];
                                if (st.workerHeartbeatEpoch > 0.0 && (nowWall - st.workerHeartbeatEpoch) > 35.0) {
                                    appendDaemonLog(@"[WATCHDOG] Worker phản hồi chậm >35s -> Tự làm mới tiến trình tức thì!");
                                    kill(workerPid, SIGKILL);
                                }
                            }
                        }
                    }

                    usleep(250000);
                }

                if (gWatchdogExit) {
                    if (workerAlive && workerPid > 1) {
                        kill(workerPid, SIGTERM);
                        for (int k = 0; k < 8; k++) {
                            usleep(50000);
                            if (waitpid(workerPid, &status, WNOHANG) == workerPid) {
                                workerAlive = NO;
                                break;
                            }
                        }
                        if (workerAlive) {
                            kill(workerPid, SIGKILL);
                            waitpid(workerPid, &status, 0);
                        }
                    }
                    if (migrateToNewBundle && migrateTarget.length > 0 && access([migrateTarget fileSystemRepresentation], X_OK) == 0) {
                        appendDaemonLog(@"[WATCHDOG] Tự chuyển sang bản cài mới qua TrollStore ngay lập tức!");
                        unlinkPidFileIfOwnedByMe(kWatchdogPidPath);
                        chmod([migrateTarget fileSystemRepresentation], 0755);
                        spawnRoot(migrateTarget, @[@"--daemonize"]);
                    }
                    break;
                }

                // Worker exited while masterEnabled is still ON -> Auto-revive!
                BOOL wasCleanRAMTrim = (WIFEXITED(status) && WEXITSTATUS(status) == kExitCodeProactiveRAMTrim);
                if (wasCleanRAMTrim) {
                    usleep(80000);
                } else {
                    if (isMasterConfirmedDisabledTwice()) {
                        appendDaemonLog(@"[WATCHDOG] Công tắc tổng TẮT -> Dừng Lõi Ngầm an toàn.");
                        break;
                    }
                    int termSig  = WIFSIGNALED(status) ? WTERMSIG(status) : 0;
                    int exitCode = WIFEXITED(status)   ? WEXITSTATUS(status) : 0;
                    appendDaemonLog(@"[WATCHDOG] Worker đóng (sig:%d code:%d) -> Đã tự hồi sinh tức thì trong 0.12s!",
                                    termSig, exitCode);
                    notify_post(kNotifyStatsUpdated);
                    usleep(120000);
                }
            }
        }

        notify_cancel(stopTok);
        unlinkPidFileIfOwnedByMe(kWatchdogPidPath);
    }
    return 0;
}

#pragma mark - Worker Process (Mobile 501 Session: Screen Capture, Vision OCR & HID Touch)

static volatile BOOL gShouldExit           = NO;
static volatile BOOL gNeedsReload          = YES;
static volatile BOOL gSkipPauseRequested   = NO;
static volatile BOOL gResetCntRequested    = NO;
static volatile BOOL gSyncARStatsRequested = NO;
static volatile BOOL gDiagRequested        = NO;
static volatile BOOL gServerARUpdated      = NO;
static volatile double gAmbushUntilEpoch   = 0.0;
static int gWakeupPipe[2]                  = { -1, -1 };

static NSLock *gServerARLock               = nil;
static double gPendingServerARPct          = -1.0;
static NSString *gPendingServerARRank      = nil;
static NSString *gPendingServerARSource    = nil;
static double gPendingServerAREpoch        = 0.0;

static StealthPillMode activeScanningPillModeForState(RuntimeDaemonState *state, FilterConfig *config) {
    if (!state || !config || !config.arGuardEnabled || state.arRecoveryTier == ARRecoveryTierNormal) {
        return StealthPillModeScanning;
    }
    return (state.arRecoveryTier == ARRecoveryTierSoftAllClean)
        ? StealthPillModeARRecoveryCrit
        : StealthPillModeARRecoverySoft;
}

static BOOL checkAndNotify3OrderUnlock(RuntimeDaemonState *state,
                                       FilterConfig *config,
                                       BOOL inActiveTripSession) {
    if (!state || !config || state.arUnlockNotifiedToday) return NO;
    if (state.statAcceptedCount < 3) return NO;
    BOOL arAtLeast50 = (state.arEffectivePct >= 50.0) || (state.statAcceptedCount >= state.statRejectedCount);
    if (!arAtLeast50) return NO;

    state.arUnlockNotifiedToday = YES;
    double dispPct = (state.arEffectivePct >= 0.0)
        ? state.arEffectivePct
        : (100.0 * (double)state.statAcceptedCount / (double)MAX(1, state.statAcceptedCount + state.statRejectedCount));
    appendDaemonLog(@"[MỞ KHÓA AUTO] Đã đủ %ld đơn trong ngày (AR=%.1f%% >= 50%%) -> Vào 'Cài đặt chuyến' tắt 'Tự động nhận đơn' ngay để bot lọc toàn quyền!",
                    (long)state.statAcceptedCount, dispPct);
    if (config.hapticEnabled) {
        triggerHapticFeedback(YES);
    }
    if (!isDeviceScreenLocked() && config.masterEnabled && config.statusPillHUDEnabled) {
        [[StealthStatusPillHUD sharedHUD] showActionToastWithSummary:@"ĐỦ 3 ĐƠN • TẮT AUTO!"
                                                            isAccept:YES
                                                         durationSec:4.0];
        [[StealthStatusPillHUD sharedHUD] updateWithMode:(inActiveTripSession ? StealthPillModeActiveTrip : activeScanningPillModeForState(state, config))
                                           acceptedCount:state.statAcceptedCount
                                           rejectedCount:state.statRejectedCount
                                       pauseRemainingSec:0
                                       orderPopupVisible:NO
                                                 enabled:YES];
    }
    return YES;
}

static void recordStructuredOrderAndSyncTelegram(ScreenAnalysis *ana,
                                                 NSString *actionTag,
                                                 FilterConfig *config) {
    if (!ana) return;
    double now = [[NSDate date] timeIntervalSince1970];
    static NSDateFormatter *sOrdTimeFmt = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sOrdTimeFmt = [[NSDateFormatter alloc] init];
        sOrdTimeFmt.dateFormat = @"HH:mm:ss";
    });
    sOrdTimeFmt.timeZone = [NSTimeZone systemTimeZone] ?: [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
    NSString *timeStr = [sOrdTimeFmt stringFromDate:[NSDate dateWithTimeIntervalSince1970:now]] ?: @"";
    NSString *ymd     = LocalCalendarDateYMDForEpoch(now, nil);

    GSMSniffedOrder *sn = (ana.sniffedOrderId.length > 0)
        ? [[GSMOrderPayloadSniffer sharedSniffer] cachedOrderForId:ana.sniffedOrderId]
        : nil;

    NSString *svcName = ana.detectedServiceTitle.length > 0
        ? ana.detectedServiceTitle
        : (sn.serviceDisplayName.length > 0 ? sn.serviceDisplayName : (ana.isGreenFood ? @"Green Food" : (ana.isPassengerBike ? @"Green Bike" : @"Green Express")));
    if (ana.isShopeeExpress2H && ![svcName.lowercaseString containsString:@"shopee"]) {
        svcName = [NSString stringWithFormat:@"%@ [Shopee]", svcName];
    }

    NSInteger origFare = (ana.detectedPriceVND > 0) ? ana.detectedPriceVND : (sn ? sn.originalFareVND : 0);
    NSInteger payFare  = (sn && sn.totalPayVND > 0) ? sn.totalPayVND : origFare;
    NSInteger discount = (sn && sn.discountVND > 0) ? sn.discountVND : ((origFare > payFare && payFare > 0) ? (origFare - payFare) : 0);
    double pKm = (ana.detectedPickupDistanceKm > 0.05) ? ana.detectedPickupDistanceKm : (sn ? sn.pickupDistanceKm : 0.0);
    double dKm = (ana.estimatedDistanceKm > 0.05) ? ana.estimatedDistanceKm : (sn ? sn.serverDistanceKm : 0.0);

    NSString *pName = (sn && sn.pickupName.length > 0) ? sn.pickupName : @"";
    NSString *dName = (sn && sn.dropoffName.length > 0) ? sn.dropoffName : @"";
    NSString *pAddr = (sn && sn.pickupFullAddress.length > 0)
        ? sn.pickupFullAddress
        : ((sn && sn.pickupShortAddress.length > 0) ? sn.pickupShortAddress : (ana.pickupSubtitle.length > 0 ? ana.pickupSubtitle : (ana.pickupTitle ?: @"")));
    NSString *dAddr = (sn && sn.dropoffFullAddress.length > 0)
        ? sn.dropoffFullAddress
        : ((sn && sn.dropoffShortAddress.length > 0) ? sn.dropoffShortAddress : (ana.dropoffSubtitle.length > 0 ? ana.dropoffSubtitle : (ana.dropoffTitle ?: @"")));

    NSString *srcTag = @"OCR";
    if ([ana.orderReason containsString:@"SNIPE"]) {
        srcTag = @"SNIPE";
    } else if (ana.priceVerifiedByPayload || sn != nil) {
        srcTag = sn.sniffSourceTag.length > 0 ? sn.sniffSourceTag : @"JSON";
    }
    if ([srcTag isEqualToString:@"OCR"]) {
        pAddr = [TelegramLogRelay cleanOCRAddressText:pAddr];
        dAddr = [TelegramLogRelay cleanOCRAddressText:dAddr];
    }
    if (sn && sn.isAutoAccept && svcName.length > 0 && ![svcName containsString:@"TỰ NHẬN"]) {
        svcName = [NSString stringWithFormat:@"%@ [TỰ NHẬN]", svcName];
    }

    NSDictionary *rec = @{
        @"ts": @(now),
        @"dateYMD": ymd ?: @"",
        @"timeStr": timeStr,
        @"action": actionTag ?: @"INFO",
        @"source": srcTag,
        @"service": svcName ?: @"",
        @"serviceType": (sn && sn.serviceTypeRaw) ? sn.serviceTypeRaw : @"",
        @"orderId": ana.sniffedOrderId ?: (sn.orderId ?: @""),
        @"isFood": @(ana.isGreenFood),
        @"isBike": @(ana.isPassengerBike),
        @"isExp2H": @(ana.isExpress2H),
        @"isShopee2H": @(ana.isShopeeExpress2H),
        @"origFare": @(origFare),
        @"payFare": @(payFare),
        @"discount": @(discount),
        @"pickupKm": @(round(pKm * 10.0) / 10.0),
        @"deliveryKm": @(round(dKm * 10.0) / 10.0),
        @"pickupName": pName,
        @"pickupAddr": pAddr,
        @"dropoffName": dName,
        @"dropoffAddr": dAddr,
        @"customerPhone": (sn && sn.phoneProbeEvent && sn.phoneProbeEvent.primaryNormalizedPhone.length >= 8)
            ? sn.phoneProbeEvent.primaryNormalizedPhone
            : @"",
        @"notes": (sn && sn.allNotesCombined) ? sn.allNotesCombined : @"",
        @"partnerId": (sn && sn.partnerId) ? sn.partnerId : @"",
        @"partnerTripId": (sn && sn.partnerTripId) ? sn.partnerTripId : @"",
        @"reason": ana.orderReason ?: @"",
        @"ocrSummary": ana.ocrSampleSummary ?: @""
    };
    appendStructuredOrderLogRecord(rec);
    if (config && config.telegramLogEnabled) {
        [[TelegramLogRelay sharedRelay] enqueueOrderCardRecord:rec];
    }
}

static BOOL refreshARGuardState(RuntimeDaemonState *state,
                                FilterConfig *config,
                                OrderScanner *scanner,
                                double nowEpoch,
                                BOOL logTransitions,
                                BOOL *outDidMidnightReset) {
    if (outDidMidnightReset) *outDidMidnightReset = NO;
    if (!state || !config || !scanner) return NO;

    BOOL stateChanged = NO;
    NSString *prevDateYMD = state.arTrackingDateYMD ?: @"";
    NSString *midnightSummary = nil;
    BOOL didMidnightReset = ApplyDailyMidnightResetToState(state, config, nowEpoch, nil, &midnightSummary);
    if (didMidnightReset) {
        stateChanged = YES;
        if (outDidMidnightReset) *outDidMidnightReset = YES;
        if (logTransitions && midnightSummary.length > 0) {
            appendDaemonLog(@"%@", midnightSummary);
        }
        if (config.telegramLogEnabled && config.telegramAutoSendDailyFile && prevDateYMD.length == 10) {
            [[TelegramLogRelay sharedRelay] sendDailyLogsForDateYMD:prevDateYMD
                                                        summaryLine:(midnightSummary ?: @"")
                                                             config:config
                                                         completion:nil];
        }
    } else if (![prevDateYMD isEqualToString:(state.arTrackingDateYMD ?: @"")]) {
        stateChanged = YES;
    }

    ARRecoveryTier prevTier = state.arRecoveryTier;
    BOOL prevActive         = state.arRecoveryActive;
    double prevEffPct       = state.arEffectivePct;

    double serverAge = (state.arServerSyncEpoch > 0.0) ? fabs(nowEpoch - state.arServerSyncEpoch) : 999999.0;
    double newEffPct = -1.0;
    ARRecoveryTier newTier = ARRecoveryTierNormal;
    BOOL newActive = [OrderScanner computeARRecoveryWithAccepted:state.statAcceptedCount
                                                        rejected:state.statRejectedCount
                                                     serverARPct:state.arServerPct
                                                    serverAgeSec:serverAge
                                               wasRecoveryActive:state.arRecoveryActive
                                                          config:config
                                                 outEffectivePct:&newEffPct
                                                         outTier:&newTier];

    state.arRecoveryActive = newActive;
    state.arRecoveryTier   = newTier;
    state.arEffectivePct   = newEffPct;

    [scanner setActiveARRecoveryTier:newTier
                      effectiveARPct:newEffPct
                            accepted:state.statAcceptedCount
                            rejected:state.statRejectedCount];
    [StealthStatusPillHUD sharedHUD].currentAREffectivePct = newEffPct;

    if (newTier != prevTier || newActive != prevActive || fabs(newEffPct - prevEffPct) >= 0.05) {
        stateChanged = YES;
    }

    if (logTransitions && newTier != prevTier) {
        if (newTier == ARRecoveryTierSoftBike) {
            appendDaemonLog(@"[AR GUARD] Tỉ lệ nhận %.1f%% (%ld/%ld) -> BẬT CỨU AR BẬC 1 (Tự nới Bike <= %.1fkm để kéo nhanh lên >= %ld%%; vẫn khóa Food/TTTM/Chuỗi/Long Châu)",
                            newEffPct >= 0.0 ? newEffPct : 0.0,
                            (long)state.statAcceptedCount,
                            (long)state.statRejectedCount,
                            config.arRecoveryMaxBikeKm,
                            (long)config.arExitPct);
        } else if (newTier == ARRecoveryTierSoftAllClean) {
            appendDaemonLog(@"[AR GUARD] Tỉ lệ nhận %.1f%% (%ld/%ld) -> BẬT CỨU AR GẤP BẬC 2 (Tự nới Bike + Food quán sạch để giữ > 50%%; vẫn khóa cứng TTTM/Hầm/Chuỗi/>%ld đơn/Long Châu)",
                            newEffPct >= 0.0 ? newEffPct : 0.0,
                            (long)state.statAcceptedCount,
                            (long)state.statRejectedCount,
                            (long)config.foodMaxMerchantOrders);
        } else if (prevTier != ARRecoveryTierNormal) {
            appendDaemonLog(@"[AR GUARD] Tỉ lệ nhận đã kéo về %.1f%% (%ld/%ld >= %ld%%) -> THOÁT CỨU AR, bật lại bộ lọc chặt bình thường!",
                            newEffPct >= 0.0 ? newEffPct : 100.0,
                            (long)state.statAcceptedCount,
                            (long)state.statRejectedCount,
                            (long)config.arExitPct);
        }
    }

    return stateChanged;
}

static void initWakeupPipeIfNeeded(void) {
    if (gWakeupPipe[0] >= 0 && gWakeupPipe[1] >= 0) return;
    if (pipe(gWakeupPipe) == 0) {
        for (int i = 0; i < 2; i++) {
            int fl = fcntl(gWakeupPipe[i], F_GETFL, 0);
            if (fl >= 0) fcntl(gWakeupPipe[i], F_SETFL, fl | O_NONBLOCK);
            int fdfl = fcntl(gWakeupPipe[i], F_GETFD, 0);
            if (fdfl >= 0) fcntl(gWakeupPipe[i], F_SETFD, fdfl | FD_CLOEXEC);
        }
    }
}

static void triggerRealtimeOrderAmbushWakeup(double ambushDurationSec) {
    if (ambushDurationSec > 0.0) {
        double now = [[NSDate date] timeIntervalSince1970];
        double target = now + ambushDurationSec;
        if (target > gAmbushUntilEpoch) {
            gAmbushUntilEpoch = target;
        }
    }
    if (gWakeupPipe[1] >= 0) {
        const uint8_t b = 'W';
        ssize_t unused __attribute__((unused)) = write(gWakeupPipe[1], &b, 1);
    }
}

static BOOL waitInterruptibleMs(NSInteger ms) {
    if (ms <= 0 || gShouldExit) return NO;
    int rfd = gWakeupPipe[0];
    if (rfd < 0) {
        usleep((useconds_t)(ms * 1000));
        return NO;
    }
    fd_set rfds;
    FD_ZERO(&rfds);
    FD_SET(rfd, &rfds);
    struct timeval tv;
    tv.tv_sec  = (time_t)(ms / 1000);
    tv.tv_usec = (suseconds_t)((ms % 1000) * 1000);
    int rv = select(rfd + 1, &rfds, NULL, NULL, &tv);
    if (rv > 0 && FD_ISSET(rfd, &rfds)) {
        uint8_t drainBuf[64];
        while (read(rfd, drainBuf, sizeof(drainBuf)) > 0) {}
        return YES;
    }
    return NO;
}

static void handleWorkerSignal(int sig) {
    gShouldExit = YES;
    triggerRealtimeOrderAmbushWakeup(0.0);
}

static void prepareWorkerSession(void) {
    pid_t me = getpid();
    applyWorkerJetsamToPid(me);
    ensureSharedFilesPermissions();

    if (getgid() != 501) {
        setgid(501);
    }
    if (getuid() != 501) {
        setegid(501);
        seteuid(501);
    }
}

static BOOL isFrontmostAppAllowedForScan(NSString *frontBid, FilterConfig *config) {
    // Fail-open when frontBid is temporarily nil during app switcher transitions
    if (!frontBid || frontBid.length == 0) {
        return YES;
    }
    return bundleIDMatchesDriverApp(frontBid, config);
}

static NSString *buildPillToastSummaryForOrder(ScreenAnalysis *ana, BOOL isAccept, BOOL isDryRun) {
    NSString *verb = isDryRun
        ? (isAccept ? @"THỬ ĐỚP" : @"THỬ HỦY")
        : (isAccept ? (ana && ana.isARRecoveryOverride ? @"CỨU AR" : @"ĐỚP") : @"HỦY");
    NSString *priceStr = (ana && ana.detectedPriceVND >= 1000)
        ? [NSString stringWithFormat:@"%ldk", (long)(ana.detectedPriceVND / 1000)]
        : @"";

    if (ana && ana.isGreenFood) {
        NSString *reasonUpper = (ana.orderReason ?: @"").uppercaseString;
        if (!isAccept && ([reasonUpper containsString:@"TTTM"] || [reasonUpper containsString:@"HẦM"])) {
            return (priceStr.length > 0)
                ? [NSString stringWithFormat:@"%@ Food TTTM • %@", verb, priceStr]
                : [NSString stringWithFormat:@"%@ Food TTTM", verb];
        }
        if (!isAccept && [reasonUpper containsString:@"ĐÔNG"]) {
            return (priceStr.length > 0)
                ? [NSString stringWithFormat:@"%@ Food ĐÔNG • %@", verb, priceStr]
                : [NSString stringWithFormat:@"%@ Food ĐÔNG", verb];
        }
        if (ana.estimatedDistanceKm >= 0.1 && priceStr.length > 0) {
            return [NSString stringWithFormat:@"%@ Food %@ • %.1fkm", verb, priceStr, ana.estimatedDistanceKm];
        }
        if (priceStr.length > 0) {
            return [NSString stringWithFormat:@"%@ Food • %@", verb, priceStr];
        }
        return [NSString stringWithFormat:@"%@ Green Food", verb];
    }

    NSString *svcTitle = (ana.detectedServiceTitle ?: @"").lowercaseString;
    NSString *svcShort = @"Bike";
    if (ana && ana.isShopeeExpress2H) {
        svcShort = @"Shopee 2H";
    } else if (ana && ana.isExpress2H) {
        svcShort = @"Exp 2H";
    } else if ([svcTitle containsString:@"1h"] || [svcTitle containsString:@"1 h"]) {
        svcShort = @"Exp 1H";
    } else if ([svcTitle containsString:@"2h"] || [svcTitle containsString:@"2 h"]) {
        svcShort = @"Exp 2H";
    } else if ([svcTitle containsString:@"express"] || [svcTitle containsString:@"giao"]) {
        svcShort = @"Express";
    } else if ([svcTitle containsString:@"car"] || [svcTitle containsString:@"taxi"]) {
        svcShort = @"Car";
    }

    if (!isAccept) {
        NSString *reasonNorm = NormalizeVNText(ana.orderReason ?: @"");
        if (ana && ana.isPassengerBike) {
            return (priceStr.length > 0)
                ? [NSString stringWithFormat:@"%@ %@ • %@", verb, svcShort, priceStr]
                : [NSString stringWithFormat:@"%@ %@", verb, svcShort];
        }
        if ([reasonNorm containsString:@"long chau"]) {
            return (priceStr.length > 0)
                ? [NSString stringWithFormat:@"%@ %@ Long Châu • %@", verb, svcShort, priceStr]
                : [NSString stringWithFormat:@"%@ %@ Long Châu", verb, svcShort];
        }
        if ([reasonNorm containsString:@"gio toi chan 100%"]) {
            return (priceStr.length > 0)
                ? [NSString stringWithFormat:@"%@ %@ (Tối) • %@", verb, svcShort, priceStr]
                : [NSString stringWithFormat:@"%@ %@ (Tối)", verb, svcShort];
        }
        if ([reasonNorm containsString:@"huy sach 100%"]) {
            return (priceStr.length > 0)
                ? [NSString stringWithFormat:@"%@ %@ (100%%) • %@", verb, svcShort, priceStr]
                : [NSString stringWithFormat:@"%@ %@ (100%%)", verb, svcShort];
        }
        if ([reasonNorm containsString:@"loc express 2h"]) {
            return (priceStr.length > 0)
                ? [NSString stringWithFormat:@"%@ %@ • %@", verb, svcShort, priceStr]
                : [NSString stringWithFormat:@"%@ %@", verb, svcShort];
        }
        if ([reasonNorm containsString:@"giao "] && [reasonNorm containsString:@"< nhan"]) {
            if (ana && ana.detectedPickupDistanceKm > 0.05 && ana.estimatedDistanceKm > 0.05) {
                return [NSString stringWithFormat:@"%@ %@ • %.1f<%.1fkm", verb, svcShort, ana.estimatedDistanceKm, ana.detectedPickupDistanceKm];
            }
            return [NSString stringWithFormat:@"%@ %@ • Đón>Giao", verb, svcShort];
        }
        return (priceStr.length > 0)
            ? [NSString stringWithFormat:@"%@ %@ (Note) • %@", verb, svcShort, priceStr]
            : [NSString stringWithFormat:@"%@ %@ (Note)", verb, svcShort];
    }

    if (priceStr.length > 0) {
        return [NSString stringWithFormat:@"%@ %@ • %@", verb, svcShort, priceStr];
    }
    return [NSString stringWithFormat:@"%@ %@", verb, svcShort];
}

static BOOL extractFingerprintParts(NSString *fp, NSString **outType, NSInteger *outPrice, NSString **outPickupPrefix) {
    if (!fp || fp.length == 0) return NO;
    NSArray<NSString *> *parts = [fp componentsSeparatedByString:@"|"];
    if (parts.count < 3) return NO;
    if (outType) *outType = parts[0];
    if (outPrice) *outPrice = [parts[1] integerValue];
    if (outPickupPrefix) *outPickupPrefix = parts[2];
    return YES;
}

static BOOL isSameSpinningOrderOnWeak4G(ScreenAnalysis *ana,
                                        NSString *lastFingerprint,
                                        double lastHandledEpoch,
                                        BOOL lastWasAccept,
                                        double nowEpoch) {
    if (!ana || !ana.hasOrderPopup || !lastFingerprint || lastFingerprint.length == 0) return NO;
    // CRITICAL: For [Nhận chuyến], cap weak-4G spin window to 0.85s so if a tap ever dropped or GSM didn't ACK,
    // pind taps [Nhận chuyến] AGAIN within <1s before the 7s countdown expires!
    // For [X] Reject Food, cap weak-4G spin window to 1.65s so if a sudden banner/lag ever swallowed [X],
    // pind retries [X] after 1.65s well before the 7s popup timer expires!
    double maxSpinWindowSec = lastWasAccept ? 0.85 : 1.65;
    if (lastHandledEpoch <= 0.0 || (nowEpoch - lastHandledEpoch) > maxSpinWindowSec) return NO;

    NSString *lastType = nil, *lastPickup = nil;
    NSInteger lastPrice = 0;
    if (!extractFingerprintParts(lastFingerprint, &lastType, &lastPrice, &lastPickup)) return NO;

    NSString *curType = ana.isGreenFood ? @"FOOD" : @"RIDE";
    if (![curType isEqualToString:lastType]) {
        return NO; // Switched between Food and Bike/Express -> 100% brand-new order!
    }

    if (ana.detectedPriceVND > 0 && lastPrice > 0 && ana.detectedPriceVND != lastPrice) {
        return NO; // Different fare -> 100% brand-new order!
    }

    NSString *curFp = ana.orderFingerprint ?: @"";
    if ([curFp isEqualToString:lastFingerprint]) {
        return YES;
    }

    NSString *curTypeDummy = nil, *curPickup = nil;
    NSInteger curPriceDummy = 0;
    extractFingerprintParts(curFp, &curTypeDummy, &curPriceDummy, &curPickup);

    // If loading spinner temporarily covered pickup text while fare & service stayed identical -> still same spinning card!
    if ((!curPickup || curPickup.length == 0) && ana.detectedPriceVND > 0 && ana.detectedPriceVND == lastPrice) {
        return YES;
    }

    if (curPickup.length >= 8 && lastPickup.length >= 8) {
        NSUInteger cmpLen = MIN((NSUInteger)26, MIN(curPickup.length, lastPickup.length));
        NSUInteger sameChars = 0;
        for (NSUInteger i = 0; i < cmpLen; i++) {
            if ([curPickup characterAtIndex:i] == [lastPickup characterAtIndex:i]) {
                sameChars++;
            }
        }
        if (sameChars * 5 >= cmpLen * 4) { // >= 80% match across up to 26 chars (prevents "Số 12 Đường Láng" vs "Số 12 Đường Giải Phóng" collision while tolerating OCR wobble!)
            return YES;
        }
    }

    return NO;
}

static void runDiagnosticCapture4Sec(FilterConfig *config,
                                     ScreenTouchEngine *engine,
                                     OrderScanner *scanner,
                                     RuntimeDaemonState *state) {
    appendDaemonLog(@"[TEST 4s] Đếm ngược 4 giây -> Hãy mở sang Ảnh hoặc App Tài xế ngay!");
    notify_post(kNotifyStatsUpdated);

    for (int i = 0; i < 8 && !gShouldExit; i++) {
        usleep(500000);
    }
    if (gShouldExit) return;

    state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
    [state saveStateAndNotify:NO];

    CIImage *img = [engine captureScreenCIImage];
    if (!img || !engine.lastCaptureHadPixels) {
        triggerHapticFeedback(NO);
        appendDaemonLog(@"[TEST LỖI] Khung hình trả về ĐEN/RỖNG! Hãy cài lại qua TrollStore.");
        notify_post(kNotifyStatsUpdated);
        return;
    }

    [engine markCurrentFrameAnalyzed];
    ScreenAnalysis *ana = [scanner analyzeScreenImage:img
                                           screenSize:engine.logicalScreenSize
                                           yellowDotY:engine.lastOrderYellowDotY
                                     hasBottomTealBar:engine.lastFrameHasBottomTealButton
                                    hasTopWhiteHeader:engine.lastFrameHasOrderHeaderAtTop
                                   headerIconWarmFood:engine.lastFrameHeaderIconWarmFood
                                   headerIconCoolRide:engine.lastFrameHeaderIconCoolRide
                                  hasLobbyPowerButton:engine.lastFrameLikelyHasLobbyPowerButton
                                               config:config
                                      priceRetryCount:6];

    NSString *matched = @"Màn hình bình thường (không phải bảng đơn/chuyến)";
    if (ana.hasOrderPopup) {
        matched = [NSString stringWithFormat:@"BẢNG NỔ ĐƠN -> %@ tại (%.0f, %.0f)",
                   ana.orderReason ?: @"", ana.orderTargetPoint.x, ana.orderTargetPoint.y];
    } else if (ana.isAnyActiveTripScreen) {
        matched = @"ĐANG TRONG CHUYẾN XE (Chống tắt app khi từ chối Food nối chuyến)";
    } else if (ana.isPaymentConfirmScreen) {
        matched = @"MÀN THANH TOÁN ('Xác nhận hoàn thành')";
    } else if (ana.hasBlockingBottomSheet) {
        matched = @"BẢNG PHỤ CHE SẢNH ('0.0/8 lái xe liên tục') -> Tự vuốt/chạm đóng ngay!";
    } else if (ana.isLobbyOnline) {
        matched = @"SẢNH ĐANG TRỰC TUYẾN -> Nút tắt [Power] tại (40, 455)";
    } else if (ana.isLobbyOffline) {
        matched = [NSString stringWithFormat:@"SẢNH OFFLINE -> Nút [Mở nhận chuyến] tại (%.0f, %.0f)",
                   ana.onlineStartPoint.x, ana.onlineStartPoint.y];
    }

    NSString *detFront = currentFrontmostAppBundleIDForConfig(config) ?: @"auto";
    triggerHapticFeedback(YES);
    appendDaemonLog(@"[TEST OK] App:%@ | Đọc %ld cụm (Tiêu đề: '%@', Chấm vàng Y:%.0f): [%@]",
                    detFront,
                    (long)ana.ocrBlockCount,
                    ana.detectedServiceTitle ?: @"",
                    engine.lastOrderYellowDotY,
                    ana.ocrSampleSummary ?: @"");
    if (ana.hasOrderPopup && (ana.pickupTitle.length > 0 || ana.dropoffTitle.length > 0)) {
        appendDaemonLog(@"[ĐỊA CHỈ] Nhận: '%@' | Giao: '%@'",
                        ana.pickupTitle.length > 0 ? ana.pickupTitle : ana.pickupSubtitle,
                        ana.dropoffSubtitle.length > 0 ? ana.dropoffSubtitle : ana.dropoffTitle);
    }
    appendDaemonLog(@"[KẾT QUẢ NHẬN DIỆN] %@", matched);
    notify_post(kNotifyStatsUpdated);
}

static void dismissBlockingLobbySheet(ScreenTouchEngine *engine, FilterConfig *config) {
    CGFloat midX   = engine.logicalScreenSize.width * 0.5;
    CGFloat startY = engine.logicalScreenSize.height * 0.742; // ~495pt on iPhone 8 (handle bar of 0.0/8 sheet)
    CGFloat endY   = engine.logicalScreenSize.height * 0.985; // ~657pt on iPhone 8
    [engine performQuickSwipeFromPoint:CGPointMake(midX, startY)
                               toPoint:CGPointMake(midX, endY)
                            durationMs:95];
    usleep(220000);
    // Also tap the dimmed grey modal scrim at (187, 205) where zero Lobby buttons exist
    CGPoint scrimPt = CGPointMake(midX, engine.logicalScreenSize.height * 0.307);
    CGPoint outPt   = CGPointZero;
    [engine performHumanTapAtPoint:scrimPt
                      jitterRadius:MIN(3.0, config.jitterRadiusPt)
                         holdMinMs:40
                         holdMaxMs:65
                    outActualPoint:&outPt];
    usleep(420000);
    [engine invalidateAnalyzedBaseline];
}

static BOOL runOfflinePauseAndRestartCycle(FilterConfig **ioConfig,
                                           RuntimeDaemonState *state,
                                           ScreenTouchEngine *engine,
                                           OrderScanner *scanner,
                                           BOOL resumingExistingPause,
                                           BOOL *ioInActiveTrip,
                                           NSString *lastHandledOrderFp,
                                           double lastHandledOrderEpoch,
                                           NSInteger pauseOverrideSec,
                                           NSString *pauseReasonTag) {
    FilterConfig *config = *ioConfig;
    gSkipPauseRequested = NO;

    BOOL didKillApp     = NO;
    BOOL didRelaunchApp = NO;
    BOOL loggedWeak4GSpin = NO;

    if (!resumingExistingPause) {
        state.phaseDescription = @"Đang bấm [Power] Tắt nhận chuyến...";
        state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
        [state saveStateAndNotify:YES];

        // Short 480ms settle after [X] closes so [Power] is tapped fast while catching any back-to-back order
        usleep(480000);

        BOOL confirmedOffline = NO;
        double lastOfflineHbSave = state.workerHeartbeatEpoch;
        for (int attempt = 0; attempt < 18 && !gShouldExit && !gSkipPauseRequested; attempt++) {
            @autoreleasepool {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, false);
                double iterNow = [[NSDate date] timeIntervalSince1970];
                state.workerHeartbeatEpoch = iterNow;
                if (iterNow - lastOfflineHbSave >= 3.0) {
                    [state saveStateAndNotify:NO];
                    lastOfflineHbSave = iterNow;
                }

                CIImage *img = [engine captureScreenCIImage];
                ScreenAnalysis *ana = [scanner analyzeScreenImage:img
                                                       screenSize:engine.logicalScreenSize
                                                       yellowDotY:engine.lastOrderYellowDotY
                                                 hasBottomTealBar:engine.lastFrameHasBottomTealButton
                                                hasTopWhiteHeader:engine.lastFrameHasOrderHeaderAtTop
                                               headerIconWarmFood:engine.lastFrameHeaderIconWarmFood
                                               headerIconCoolRide:engine.lastFrameHeaderIconCoolRide
                                              hasLobbyPowerButton:engine.lastFrameLikelyHasLobbyPowerButton
                                                           config:config
                                                  priceRetryCount:0];

                // SAFETY GUARD 1: Active trip (Bike / Express / Food chained-ride) -> NEVER tap [Power] or Kill App!
                if (ana.isAnyActiveTripScreen || ana.isPaymentConfirmScreen) {
                    if (ioInActiveTrip) {
                        *ioInActiveTrip = ana.isAnyActiveTripScreen;
                    }
                    appendDaemonLog(@"Đang chạy cuốc xe dở (nối chuyến) -> Chỉ từ chối Food, giữ nguyên App!");
                    state.phaseDescription = @"Đang trong chuyến xe / Canh nối chuyến";
                    state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
                    [state saveStateAndNotify:YES];
                    return NO;
                }

                // Already confirmed Offline ('Mở nhận chuyến' visible)
                if (ana.isLobbyOffline) {
                    if (ioInActiveTrip) *ioInActiveTrip = NO;
                    confirmedOffline = YES;
                    break;
                }

                // WEAK-4G SPINNING CARD GUARD + BACK-TO-BACK ORDER INTERRUPT:
                // - If the SAME Food popup is still spinning on weak 4G waiting for server reject ACK -> wait quietly!
                // - If a DIFFERENT order (Bike/Express OR 2nd Food shop) popped up -> abort Offline immediately to handle it!
                if (ana.hasOrderPopup && ana.orderAction != OrderActionSkipDisabled) {
                    if (isSameSpinningOrderOnWeak4G(ana, lastHandledOrderFp, lastHandledOrderEpoch, NO, iterNow)) {
                        if (!loggedWeak4GSpin) {
                            loggedWeak4GSpin = YES;
                            appendDaemonLog(@"[CHỐNG LAG 4G] Đơn cũ đang xoay chờ mạng đóng -> Chờ êm, không bấm bồi [X]!");
                        }
                        usleep(450000);
                        continue;
                    }
                    appendDaemonLog(@"Nổ liền đơn mới (%@) khi chưa kịp Tắt app -> Quay lại xử lý đơn ngay!",
                                    ana.detectedServiceTitle.length > 0 ? ana.detectedServiceTitle : @"Mới");
                    [engine invalidateAnalyzedBaseline];
                    return YES;
                }

                // Clear lingering reject-reason confirmation dialog
                if (ana.hasRejectConfirmPopup && !config.dryRunMode) {
                    CGPoint rPt = CGPointZero;
                    [engine performHumanTapAtPoint:ana.rejectConfirmPoint
                                      jitterRadius:config.jitterRadiusPt
                                         holdMinMs:config.holdMinMs
                                         holdMaxMs:config.holdMaxMs
                                    outActualPoint:&rPt];
                    appendDaemonLog(@"Đã bấm đóng hộp thoại từ chối Food tại (%.0f, %.0f)", rPt.x, rPt.y);
                    usleep(950000);
                    continue;
                }

                // Confirm Offline modal ('Xác nhận' / 'Đồng ý' / 'Tắt nhận chuyến')
                if (ana.hasOfflineConfirmPopup) {
                    if (config.dryRunMode) {
                        appendDaemonLog(@"[THỬ] Sẽ bấm xác nhận tắt trực tuyến tại (%.0f, %.0f)",
                                        ana.confirmPopupPoint.x, ana.confirmPopupPoint.y);
                        confirmedOffline = YES;
                        break;
                    } else {
                        CGPoint pt = CGPointZero;
                        [engine performHumanTapAtPoint:ana.confirmPopupPoint
                                          jitterRadius:config.jitterRadiusPt
                                             holdMinMs:config.holdMinMs
                                             holdMaxMs:config.holdMaxMs
                                        outActualPoint:&pt];
                        appendDaemonLog(@"Đã bấm nút xác nhận ngừng nhận chuyến (%.0f, %.0f)", pt.x, pt.y);
                        usleep(1350000);
                        continue;
                    }
                }

                // Dismiss accidental '0.0/8 — Bạn đã lái xe liên tục' or warning bottom sheet immediately so 'Đang trực tuyến' & [Power] uncover!
                if (ana.hasBlockingBottomSheet) {
                    if (config.dryRunMode) {
                        appendDaemonLog(@"[THỬ] Sẽ đóng bảng phụ '0.0/8 lái xe liên tục' đang che nút Tắt trực tuyến");
                    } else {
                        appendDaemonLog(@"Phát hiện bảng phụ '0.0/8' che sảnh -> Tự hất đóng ngay để bấm Tắt trực tuyến!");
                        dismissBlockingLobbySheet(engine, config);
                        continue;
                    }
                }

                // Tap circular [Power] button when Lobby Online ('Đang trực tuyến') OR uncovered bright-teal [Power] ring at (40, 455) is confirmed
                BOOL canTapOfflinePower = ana.isLobbyOnline ||
                                          (attempt >= 2 &&
                                           engine.lastFrameLikelyHasLobbyPowerButton &&
                                           !ana.hasOrderPopup &&
                                           !ana.isAnyActiveTripScreen &&
                                           !ana.isPaymentConfirmScreen &&
                                           !ana.isLobbyOffline &&
                                           !ana.hasBlockingBottomSheet);

                if (canTapOfflinePower) {
                    if (ioInActiveTrip) *ioInActiveTrip = NO;
                    if (config.dryRunMode) {
                        appendDaemonLog(@"[THỬ] Sẽ bấm nút [Power] Tắt nhận chuyến tại (%.0f, %.0f)",
                                        ana.offlinePowerPoint.x, ana.offlinePowerPoint.y);
                        confirmedOffline = YES;
                        break;
                    } else {
                        CGPoint pt = CGPointZero;
                        [engine performHumanTapAtPoint:ana.offlinePowerPoint
                                          jitterRadius:config.jitterRadiusPt
                                             holdMinMs:config.holdMinMs
                                             holdMaxMs:config.holdMaxMs
                                        outActualPoint:&pt];
                        appendDaemonLog(@"Bấm nút tròn [Power] Tắt nhận chuyến tại (%.0f, %.0f)", pt.x, pt.y);
                        usleep(1500000);
                        continue;
                    }
                }

                usleep(500000);
            }
        }

        if (gShouldExit) return NO;

        // CRITICAL SAFETY: NEVER enter a blind 2-minute sleep if Xanh SM has NOT actually gone Offline!
        // Otherwise Xanh SM stays 'Đang trực tuyến' on screen while pind sleeps for 120s and misses real Bike/Express orders!
        if (!confirmedOffline && !config.dryRunMode) {
            state.pauseEndEpoch        = 0.0;
            state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
            state.phaseDescription     = @"Đang trực tuyến / Canh đơn";
            [state saveStateAndNotify:YES];
            appendDaemonLog(@"[AN TOÀN] App chưa tắt trực tuyến -> Bỏ qua nghỉ, quay lại canh đơn ngay để không lỡ cuốc!");
            [engine invalidateAnalyzedBaseline];
            return NO;
        }

        NSInteger pauseSec = (pauseOverrideSec > 0) ? MAX(20, pauseOverrideSec) : MAX(20, config.pauseDurationSec);
        NSString *pTag = (pauseReasonTag.length > 0) ? pauseReasonTag : @"xả Food";
        double nowEpoch = [[NSDate date] timeIntervalSince1970];
        state.pauseEndEpoch        = nowEpoch + (double)pauseSec;
        state.workerHeartbeatEpoch = nowEpoch;
        state.phaseDescription     = [NSString stringWithFormat:@"Đang nghỉ %@ (%lds)...", pTag, (long)pauseSec];
        [state saveStateAndNotify:YES];

        // Update top-bar status pill to 'NGHỈ 120s' IMMEDIATELY (0ms) before the 1.2s network-flush delay & app kill!
        if (!isDeviceScreenLocked() && config.masterEnabled && config.statusPillHUDEnabled) {
            [[StealthStatusPillHUD sharedHUD] updateWithMode:StealthPillModePausingFood
                                               acceptedCount:state.statAcceptedCount
                                               rejectedCount:state.statRejectedCount
                                           pauseRemainingSec:pauseSec
                                           orderPopupVisible:NO
                                                     enabled:YES];
        }

        appendDaemonLog(@"Đã Offline thành công! Bắt đầu nghỉ %ld giây trước khi bật lại nhận chuyến.",
                        (long)pauseSec);

        // SAFETY GUARD 2: Only kill Xanh SM AFTER Offline is confirmed on screen so GSM server never ghost-dispatches orders!
        if (config.autoKillAndRelaunchApp && !config.dryRunMode) {
            if (confirmedOffline) {
                // Allow 1.2s for Xanh SM's Offline network packet to flush cleanly before terminating process
                usleep(1200000);
                BOOL killed = killAppByBundleIDAndExec(config.driverAppBundleID, config.driverAppExecName);
                // Always mark didKillApp = YES once termination was issued so pre-relaunch at end of pause is guaranteed!
                didKillApp = YES;
                appendDaemonLog(@"%@ tiến trình Xanh SM để xả sạch RAM & làm mới phiên.",
                                killed ? @"Đã tự động Kill sạch" : @"Đã gửi lệnh đóng");
            }
        }
    } else {
        didKillApp = config.autoKillAndRelaunchApp;
        appendDaemonLog(@"[WATCHDOG] Tiếp tục đếm ngược chu kỳ nghỉ xả Food đang chạy dở...");
    }

    double pauseLoopStartEpoch = [[NSDate date] timeIntervalSince1970];
    int pauseTick = 0;
    double lastHbSave = 0.0;
    while (!gShouldExit && !gSkipPauseRequested) {
        @autoreleasepool {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, false);
            if (gNeedsReload) {
                FilterConfig *reloaded = [FilterConfig loadFromDisk];
                if (!reloaded.masterEnabled && readMasterEnabledSafely(YES)) {
                    reloaded.masterEnabled = YES;
                }
                *ioConfig = reloaded;
                config = *ioConfig;
                gNeedsReload = NO;
                resetFrontmostAppMonitors();
            }
            if (!config.masterEnabled || !config.pauseAfterRejectFood) {
                break;
            }
            if (gResetCntRequested) {
                gResetCntRequested = NO;
                double resetNow = [[NSDate date] timeIntervalSince1970];
                state.statAcceptedCount     = 0;
                state.statRejectedCount     = 0;
                state.arRecoveryActive      = NO;
                state.arRecoveryTier        = ARRecoveryTierNormal;
                state.arEffectivePct        = -1.0;
                state.arServerPct           = -1.0;
                state.arServerSyncEpoch     = 0.0;
                state.arServerRank          = @"";
                state.arUnlockNotifiedToday = NO;
                state.arTrackingDateYMD     = LocalCalendarDateYMDForEpoch(resetNow, nil);
                refreshARGuardState(state, config, scanner, resetNow, NO, NULL);
                state.workerHeartbeatEpoch  = resetNow;
                [state saveStateAndNotify:YES];
            }

            double cur = [[NSDate date] timeIntervalSince1970];
            if (cur - lastHbSave >= 3.0) {
                BOOL didPauseMidnight = NO;
                BOOL arChangedInPause = refreshARGuardState(state, config, scanner, cur, YES, &didPauseMidnight);
                state.workerHeartbeatEpoch = cur;
                [state saveStateAndNotify:(arChangedInPause || didPauseMidnight)];
                lastHbSave = cur;
            }

            double rem = state.pauseEndEpoch - cur;
            if (rem <= 0.0) break;

            if (isDeviceScreenLocked() || !config.masterEnabled || !config.statusPillHUDEnabled) {
                [[StealthStatusPillHUD sharedHUD] hideImmediately];
            } else {
                [[StealthStatusPillHUD sharedHUD] updateWithMode:StealthPillModePausingFood
                                                   acceptedCount:state.statAcceptedCount
                                                   rejectedCount:state.statRejectedCount
                                               pauseRemainingSec:(NSInteger)ceil(rem)
                                               orderPopupVisible:NO
                                                         enabled:(config.masterEnabled && config.statusPillHUDEnabled)];
            }

            // LIVE WAKEUP DURING PAUSE (WITH STRICT FOREGROUND + VISION OCR VERIFICATION):
            // 1. NEVER probe during the first 4.5s after killing Xanh SM (while SpringBoard animates back to the Home Screen).
            // 2. NEVER probe unless Xanh SM is strictly confirmed in the foreground by BKSApplicationStateMonitor / FBSDisplayLayoutMonitor
            //    (isDriverAppCurrentlyForeground(config) == YES). Sitting on the iOS Home Screen MUST NEVER trigger a false wakeup!
            // 3. Even if the driver manually reopened Xanh SM during the pause and a pixel sensor triggers, ALWAYS verify with Vision OCR
            //    (ana.hasOrderPopup or ana.isLobbyOnline && !ana.isLobbyOffline) before canceling the countdown!
            pauseTick++;
            BOOL pastKillSettleWindow = (!didKillApp || didRelaunchApp || (cur - pauseLoopStartEpoch) >= 4.5);
            if ((pauseTick % 2 == 0) &&
                !config.dryRunMode &&
                !isDeviceScreenLocked() &&
                pastKillSettleWindow &&
                isDriverAppCurrentlyForeground(config)) {
                BOOL pauseProbeOk = [engine captureScreenSensorsOnly];
                if (pauseProbeOk &&
                    (engine.lastFrameLikelyHasOrderPopup ||
                     (!didRelaunchApp && (cur - pauseLoopStartEpoch) >= 5.0 && engine.lastFrameLikelyHasLobbyPowerButton))) {
                    CIImage *pauseImg = [engine currentCapturedCIImage];
                    if (pauseImg) {
                        ScreenAnalysis *pauseAna = [scanner analyzeScreenImage:pauseImg
                                                                    screenSize:engine.logicalScreenSize
                                                                    yellowDotY:engine.lastOrderYellowDotY
                                                              hasBottomTealBar:engine.lastFrameHasBottomTealButton
                                                             hasTopWhiteHeader:engine.lastFrameHasOrderHeaderAtTop
                                                            headerIconWarmFood:engine.lastFrameHeaderIconWarmFood
                                                            headerIconCoolRide:engine.lastFrameHeaderIconCoolRide
                                                           hasLobbyPowerButton:engine.lastFrameLikelyHasLobbyPowerButton
                                                                        config:config
                                                               priceRetryCount:0];
                        if (!pauseAna.isLobbyOffline && pauseAna.hasOrderPopup && pauseAna.orderAction != OrderActionSkipDisabled) {
                            state.pauseEndEpoch        = 0.0;
                            state.workerHeartbeatEpoch = cur;
                            state.phaseDescription     = @"Đang trực tuyến / Canh đơn (Turbo)";
                            [state saveStateAndNotify:YES];
                            appendDaemonLog(@"Phát hiện có đơn nổ thật giữa lúc nghỉ -> Hủy đếm ngược vào bắt đơn ngay!");
                            [engine invalidateAnalyzedBaseline];
                            return YES;
                        }
                        if (!didRelaunchApp &&
                            (cur - pauseLoopStartEpoch) >= 5.0 &&
                            pauseAna.isLobbyOnline &&
                            !pauseAna.isLobbyOffline &&
                            !pauseAna.hasOrderPopup) {
                            state.pauseEndEpoch        = 0.0;
                            state.workerHeartbeatEpoch = cur;
                            state.phaseDescription     = @"Đang trực tuyến / Canh đơn";
                            [state saveStateAndNotify:YES];
                            appendDaemonLog(@"Phát hiện bạn vừa bật lại Trực tuyến sớm -> Tự kết thúc nghỉ, canh đơn ngay!");
                            [engine invalidateAnalyzedBaseline];
                            return NO;
                        }
                    }
                }
            }

            // Pre-relaunch Xanh SM ahead of timer ONLY when screen is unlocked (if locked in pocket, wait until unlock!)
            if (config.autoKillAndRelaunchApp && didKillApp && !didRelaunchApp && !config.dryRunMode) {
                if (rem <= (double)MAX(10, config.relaunchLeadSec) && !isDeviceScreenLocked()) {
                    if (config.hapticEnabled) triggerHapticFeedback(NO);
                    BOOL launched = launchAppByBundleID(config.driverAppBundleID);
                    didRelaunchApp = launched;
                    state.phaseDescription = @"Đang mở lại App Tài xế chờ khóa GPS...";
                    state.workerHeartbeatEpoch = cur;
                    [state saveStateAndNotify:YES];
                    appendDaemonLog(@"Còn %.0fs -> %@ App Tài xế chờ load bản đồ & GPS!",
                                    rem, launched ? @"Đã tự mở lại" : @"Đang gọi mở lại");
                }
            }

            usleep(500000);
        }
    }

    state.pauseEndEpoch = 0.0;
    state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
    if (gShouldExit) {
        [state saveStateAndNotify:YES];
        return NO;
    }

    if (gSkipPauseRequested) {
        appendDaemonLog(@"Nhận lệnh bỏ qua đếm ngược -> Bật lại nhận chuyến ngay!");
        gSkipPauseRequested = NO;
    }

    // If phone screen is currently locked when pause ends, wait cleanly until unlocked so iOS allows foreground launch & UI tap
    if (isDeviceScreenLocked() && !config.dryRunMode) {
        [[StealthStatusPillHUD sharedHUD] hideImmediately];
        state.phaseDescription = @"Hết giờ nghỉ — Chờ mở khóa màn hình để bật lại App...";
        state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
        [state saveStateAndNotify:YES];
        appendDaemonLog(@"Hết giờ nghỉ nhưng máy đang khóa -> Sẽ tự mở lại Xanh SM ngay khi mở khóa màn hình!");

        while (!gShouldExit && isDeviceScreenLocked()) {
            double cur = [[NSDate date] timeIntervalSince1970];
            if (cur - lastHbSave >= 3.0) {
                BOOL didLockMidnight = NO;
                BOOL arChangedLock = refreshARGuardState(state, config, scanner, cur, YES, &didLockMidnight);
                state.workerHeartbeatEpoch = cur;
                [state saveStateAndNotify:(arChangedLock || didLockMidnight)];
                lastHbSave = cur;
            }
            usleep(450000);
        }
        if (gShouldExit) return NO;
        usleep(400000);
    }

    if (config.autoKillAndRelaunchApp && !didRelaunchApp && !config.dryRunMode) {
        launchAppByBundleID(config.driverAppBundleID);
        didRelaunchApp = YES;
        usleep(2500000);
    }

    state.phaseDescription = @"Đang bấm [Mở nhận chuyến]...";
    state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
    [state saveStateAndNotify:YES];

    BOOL backOnline = NO;
    int onlineTapsSent = 0;
    double lastOnlineHbSave = state.workerHeartbeatEpoch;

    // Closed-loop re-online check (up to ~36s so iPhone 8 cold-launch + GSM Maps + GPS lock completes smoothly)
    for (int waitIdx = 0; waitIdx < 36 && !gShouldExit; waitIdx++) {
        @autoreleasepool {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, false);
            double onlineIterNow = [[NSDate date] timeIntervalSince1970];
            state.workerHeartbeatEpoch = onlineIterNow;
            if (onlineIterNow - lastOnlineHbSave >= 3.0) {
                [state saveStateAndNotify:NO];
                lastOnlineHbSave = onlineIterNow;
            }

            // Auto re-bring Xanh SM to foreground if cold-launch stalled or stayed on SpringBoard
            if (config.autoKillAndRelaunchApp && !config.dryRunMode && (waitIdx % 6 == 2)) {
                NSString *fgBid = currentFrontmostAppBundleIDForConfig(config);
                if (fgBid.length > 0 && !isFrontmostAppAllowedForScan(fgBid, config)) {
                    launchAppByBundleID(config.driverAppBundleID);
                    usleep(1800000);
                }
            }

            CIImage *img = [engine captureScreenCIImage];
            ScreenAnalysis *ana = [scanner analyzeScreenImage:img
                                                   screenSize:engine.logicalScreenSize
                                                   yellowDotY:engine.lastOrderYellowDotY
                                             hasBottomTealBar:engine.lastFrameHasBottomTealButton
                                            hasTopWhiteHeader:engine.lastFrameHasOrderHeaderAtTop
                                           headerIconWarmFood:engine.lastFrameHeaderIconWarmFood
                                           headerIconCoolRide:engine.lastFrameHeaderIconCoolRide
                                                       config:config
                                              priceRetryCount:0];

            if (!ana.isLobbyOffline && ana.hasOrderPopup) {
                resetFrontmostAppMonitors();
                [engine invalidateAnalyzedBaseline];
                if (ioInActiveTrip) *ioInActiveTrip = NO;
                state.phaseDescription = @"Đang trực tuyến / Canh đơn (Turbo)";
                state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
                [state saveStateAndNotify:YES];
                return YES;
            }

            if (ana.isLobbyOnline || ana.isAnyActiveTripScreen) {
                backOnline = YES;
                break;
            }

            if (ana.hasBlockingBottomSheet && !config.dryRunMode) {
                dismissBlockingLobbySheet(engine, config);
                continue;
            }

            if (ana.isLobbyOffline && onlineTapsSent < 4) {
                uint32_t dMs = 260 + arc4random_uniform(280);
                usleep(dMs * 1000);

                if (config.dryRunMode) {
                    appendDaemonLog(@"[THỬ] Hết nghỉ -> Sẽ bấm [Mở nhận chuyến] tại (%.0f, %.0f)",
                                    ana.onlineStartPoint.x, ana.onlineStartPoint.y);
                    backOnline = YES;
                    break;
                } else {
                    CGPoint pt = CGPointZero;
                    [engine performHumanTapAtPoint:ana.onlineStartPoint
                                      jitterRadius:config.jitterRadiusPt
                                         holdMinMs:config.holdMinMs
                                         holdMaxMs:config.holdMaxMs
                                    outActualPoint:&pt];
                    onlineTapsSent++;
                    appendDaemonLog(@"Hết giờ nghỉ -> Đã bấm [Mở nhận chuyến] phát %d tại (%.0f, %.0f)!",
                                    onlineTapsSent, pt.x, pt.y);
                    if (onlineTapsSent == 1 && config.hapticEnabled) {
                        triggerHapticFeedback(YES);
                    }

                    // Wait 1.9s then verify on next iteration that 'Đang trực tuyến' actually appeared!
                    usleep(1900000);
                    CIImage *vImg = [engine captureScreenCIImage];
                    ScreenAnalysis *vAna = [scanner analyzeScreenImage:vImg
                                                            screenSize:engine.logicalScreenSize
                                                            yellowDotY:engine.lastOrderYellowDotY
                                                      hasBottomTealBar:engine.lastFrameHasBottomTealButton
                                                     hasTopWhiteHeader:engine.lastFrameHasOrderHeaderAtTop
                                                    headerIconWarmFood:engine.lastFrameHeaderIconWarmFood
                                                    headerIconCoolRide:engine.lastFrameHeaderIconCoolRide
                                                   hasLobbyPowerButton:engine.lastFrameLikelyHasLobbyPowerButton
                                                                config:config
                                                       priceRetryCount:0];
                    if (!vAna.isLobbyOffline && vAna.hasOrderPopup) {
                        resetFrontmostAppMonitors();
                        [engine invalidateAnalyzedBaseline];
                        if (ioInActiveTrip) *ioInActiveTrip = NO;
                        state.phaseDescription = @"Đang trực tuyến / Canh đơn (Turbo)";
                        state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
                        [state saveStateAndNotify:YES];
                        return YES;
                    }
                    if (vAna.isLobbyOnline) {
                        backOnline = YES;
                        break;
                    }
                    continue;
                }
            }

            usleep(950000);
        }
    }

    if (!backOnline && !gShouldExit) {
        appendDaemonLog(@"[CHÚ Ý] Quá 35s chưa xác nhận lên 'Đang trực tuyến' — hãy kiểm tra màn hình GPS/mạng.");
    }

    resetFrontmostAppMonitors();
    [engine invalidateAnalyzedBaseline];
    if (ioInActiveTrip) *ioInActiveTrip = NO;
    state.phaseDescription = @"Đang trực tuyến / Canh đơn";
    state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
    [state saveStateAndNotify:YES];
    return NO;
}

static int runWorkerMain(void) {
    prepareWorkerSession();
    initWakeupPipeIfNeeded();

    @autoreleasepool {
        ignoreBenignDaemonSignals();
        signal(SIGTERM, handleWorkerSignal);
        signal(SIGINT,  handleWorkerSignal);

        pid_t myPid = getpid();
        NSString *myPidStr = [NSString stringWithFormat:@"%d", myPid];
        writeStringUnprotectedAtomically(myPidStr, kDaemonPidPath);

        dispatch_queue_t bgQ = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
        int reloadTok = 0, stopTok = 0, skipTok = 0, resetCntTok = 0, syncARTok = 0, diagTok = 0, mapRelayTok = 0, phoneDiagTok = 0;

        notify_register_dispatch(kNotifyReloadConfig,  &reloadTok,   bgQ, ^(int t) { gNeedsReload = YES; triggerRealtimeOrderAmbushWakeup(0.0); });
        notify_register_dispatch(kNotifyStopDaemon,    &stopTok,     bgQ, ^(int t) { gShouldExit = YES; triggerRealtimeOrderAmbushWakeup(0.0); });
        notify_register_dispatch(kNotifySkipPause,     &skipTok,     bgQ, ^(int t) { gSkipPauseRequested = YES; triggerRealtimeOrderAmbushWakeup(0.0); });
        notify_register_dispatch(kNotifyResetCounters, &resetCntTok, bgQ, ^(int t) { gResetCntRequested = YES; triggerRealtimeOrderAmbushWakeup(0.0); });
        notify_register_dispatch(kNotifySyncARStats,   &syncARTok,   bgQ, ^(int t) { gSyncARStatsRequested = YES; triggerRealtimeOrderAmbushWakeup(0.0); });
        notify_register_dispatch(kNotifyDiagCapture,   &diagTok,     bgQ, ^(int t) { gDiagRequested = YES; triggerRealtimeOrderAmbushWakeup(0.0); });
        notify_register_dispatch(kNotifyPhoneDiag,     &phoneDiagTok, bgQ, ^(int t) {
            FilterConfig *curCfg = [FilterConfig loadFromDisk];
            [[TelegramLogRelay sharedRelay] updateWithConfig:curCfg];
            NSString *detPhone = @"";
            NSString *rep = [[GSMOrderPayloadSniffer sharedSniffer] buildLivePhoneDiagnosticReportWithConfig:curCfg outDetectedPhone:&detPhone];
            NSMutableString *html = [NSMutableString stringWithCapacity:512];
            [html appendFormat:@"🔍 <b>[PHONE-DIAG] Quét Trực Tiếp v%@</b>\n<pre>%@</pre>",
             kCurrentDaemonVersion,
             [TelegramLogRelay escapeHTML:rep ?: @"(trống)"]];
            if (detPhone.length >= 8) {
                [html appendFormat:@"\n📞 SĐT khách: %@", [TelegramLogRelay escapeHTML:detPhone]];
            }
            [[TelegramLogRelay sharedRelay] enqueuePhoneContactCardHTML:html];
            [[TelegramLogRelay sharedRelay] flushNow];
        });
        notify_register_dispatch(kNotifySendMapRelay,  &mapRelayTok, bgQ, ^(int t) {
            processPendingMapRelayQueueIfAny(nil);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.8 * NSEC_PER_SEC)), bgQ, ^{
                processPendingMapRelayQueueIfAny(nil);
            });
        });

        __block FilterConfig *config = [FilterConfig loadFromDisk];
        if (!config.masterEnabled && readMasterEnabledSafely(YES)) {
            config.masterEnabled = YES;
        }
        [[TelegramLogRelay sharedRelay] updateWithConfig:config];
        setDaemonLogLineSink(^(NSString *formattedLine) {
            [[TelegramLogRelay sharedRelay] enqueueSystemLogLine:formattedLine];
        });
        processPendingMapRelayQueueIfAny(config);

        RuntimeDaemonState *state = [RuntimeDaemonState loadState];
        double bootEpoch          = [[NSDate date] timeIntervalSince1970];
        double prevHeartbeatEpoch = state.workerHeartbeatEpoch;
        NSString *myLiveBinPath   = resolveLiveAppPindBinaryPath() ?: @"";
        BOOL hadPreviousVersion   = [state.daemonVersion isEqualToString:kCurrentDaemonVersion] &&
                                    (myLiveBinPath.length == 0 || [state.daemonBinaryPath isEqualToString:myLiveBinPath]);
        BOOL isFreshUserStart     = (!hadPreviousVersion || prevHeartbeatEpoch <= 1.0);

        state.daemonVersion        = kCurrentDaemonVersion;
        if (myLiveBinPath.length > 0) {
            state.daemonBinaryPath = myLiveBinPath;
        }
        state.workerHeartbeatEpoch = bootEpoch;
        if (state.pauseEndEpoch <= bootEpoch + 2.0) {
            state.pauseEndEpoch    = 0.0;
            state.phaseDescription = @"Đang trực tuyến / Canh đơn";
        }
        [state saveStateAndNotify:YES];
        gNeedsReload = NO;
        syncGoogleMapsSchemeInterceptionForConfig(config);

        ScreenTouchEngine *engine = [ScreenTouchEngine sharedEngine];
        OrderScanner *scanner     = [OrderScanner sharedScanner];
        HanoiFoodFilterEngine *foodEngine = [HanoiFoodFilterEngine sharedEngine];
        [[StealthStatusPillHUD sharedHUD] configureWithLogicalScreenSize:engine.logicalScreenSize
                                                                   scale:engine.screenScale];

        if (!gServerARLock) {
            gServerARLock = [[NSLock alloc] init];
        }
        refreshARGuardState(state, config, scanner, bootEpoch, YES, NULL);
        [state saveStateAndNotify:YES];

        // Passive GSM 3.20.0 Statistics / DriverIndexInfo acceptance_rate probe (0% extra CPU)
        [[GSMOrderPayloadSniffer sharedSniffer] setDriverStatsProbeHandler:^(double acceptanceRatePct, NSString *rankRaw, NSString *sourceTag) {
            [gServerARLock lock];
            gPendingServerARPct    = acceptanceRatePct;
            gPendingServerARRank   = [rankRaw copy];
            gPendingServerARSource = [sourceTag copy];
            gPendingServerAREpoch  = [[NSDate date] timeIntervalSince1970];
            gServerARUpdated       = YES;
            [gServerARLock unlock];
            triggerRealtimeOrderAmbushWakeup(0.0);
        }];

        // Passive Express/Partner Order Code Probe (quiet: logs only ONCE per unique orderId + sorted partner_trip_id)
        NSMutableSet<NSString *> *loggedExpCodeSet = [NSMutableSet setWithCapacity:32];
        NSMutableArray<NSString *> *loggedExpCodeLRU = [NSMutableArray arrayWithCapacity:32];
        NSLock *expCodeLock = [[NSLock alloc] init];
        [[GSMOrderPayloadSniffer sharedSniffer] setPartnerProbeHandler:^(GSMSniffedOrder *ord) {
            if (!ord || ord.partnerTripId.length == 0) return;
            NSString *key = [NSString stringWithFormat:@"%@|%@", ord.orderId ?: @"", ord.partnerTripId];
            BOOL isNew = NO;
            [expCodeLock lock];
            if (![loggedExpCodeSet containsObject:key]) {
                isNew = YES;
                if (loggedExpCodeLRU.count >= 64) {
                    NSString *old = loggedExpCodeLRU.firstObject;
                    if (old) [loggedExpCodeSet removeObject:old];
                    [loggedExpCodeLRU removeObjectAtIndex:0];
                }
                [loggedExpCodeSet addObject:key];
                [loggedExpCodeLRU addObject:key];
            }
            [expCodeLock unlock];
            if (!isNew) return;
            NSString *svcStr = ord.serviceDisplayName.length > 0
                ? ord.serviceDisplayName
                : (ord.serviceTypeRaw.length > 0 ? ord.serviceTypeRaw : @"Express");
            appendDaemonLog(@"[EXP-MÃ] %@ (%@) | gốc=%ldđ | mã=%@",
                            svcStr,
                            ord.sniffSourceTag ?: @"WAL",
                            (long)ord.originalFareVND,
                            ord.partnerTripId);
            notify_post(kNotifyStatsUpdated);
        }];

        // Passive Customer Phone / Contact Telemetry Probe -> Telegram Full Log + clickable Telegram SĐT card (no Bark push)
        NSLock *phoneTgLock = [[NSLock alloc] init];
        NSMutableSet<NSString *> *sentTgPhoneSet = [NSMutableSet setWithCapacity:32];
        NSMutableArray<NSString *> *sentTgPhoneLRU = [NSMutableArray arrayWithCapacity:32];
        __block NSString *latestAcceptedOrderIdForPhone = @"";
        __block NSString *newestPhoneOrderIdSeen = @"";

        [[GSMOrderPayloadSniffer sharedSniffer] setPhoneProbeHandler:^(GSMPhoneProbeEvent *ev) {
            if (!ev) return;
            if (ev.primaryNormalizedPhone.length < 8 &&
                ev.customerPhone.length < 8 &&
                ev.pickupPhone.length < 8 &&
                ev.dropoffPhone.length < 8) {
                return;
            }

            NSString *uStatus = [ev.orderStatus ?: @"" uppercaseString];
            BOOL isTerminal = ([uStatus containsString:@"CANCEL"] ||
                               [uStatus containsString:@"EXPIR"] ||
                               [uStatus containsString:@"COMPLET"] ||
                               [uStatus containsString:@"FINISH"] ||
                               [uStatus containsString:@"REJECT"]);
            if (isTerminal) return;

            [phoneTgLock lock];
            BOOL matchesAcceptedId = (ev.orderId.length == 26 && [latestAcceptedOrderIdForPhone isEqualToString:ev.orderId]);
            if (ev.orderId.length == 26 &&
                (newestPhoneOrderIdSeen.length == 0 || [ev.orderId compare:newestPhoneOrderIdSeen] == NSOrderedDescending)) {
                newestPhoneOrderIdSeen = [ev.orderId copy];
            }
            [phoneTgLock unlock];

            // Guard against stale historical records sitting in Cache.db-wal (>45 min old), while allowing GroupOrder / chained trips
            if (ev.orderId.length == 26 && !matchesAcceptedId) {
                double ulidEpoch = [GSMOrderPayloadSniffer decodeULIDTimestampEpoch:ev.orderId];
                double nowWall   = [[NSDate date] timeIntervalSince1970];
                if (ulidEpoch > 0.0 && (nowWall - ulidEpoch) > 2700.0) {
                    return;
                }
            }

            NSString *dedupeKey = [NSString stringWithFormat:@"%@|%@|%@|%@",
                                   ev.orderId ?: @"",
                                   ev.primaryNormalizedPhone ?: @"",
                                   ev.pickupPhone ?: @"",
                                   ev.dropoffPhone ?: @""];
            BOOL shouldSendCard = NO;
            [phoneTgLock lock];
            if (![sentTgPhoneSet containsObject:dedupeKey]) {
                shouldSendCard = YES;
                if (sentTgPhoneLRU.count >= 64) {
                    NSString *oldest = sentTgPhoneLRU.firstObject;
                    if (oldest) {
                        [sentTgPhoneSet removeObject:oldest];
                        [sentTgPhoneLRU removeObjectAtIndex:0];
                    }
                }
                [sentTgPhoneSet addObject:dedupeKey];
                [sentTgPhoneLRU addObject:dedupeKey];
            }
            [phoneTgLock unlock];

            if (shouldSendCard) {
                static NSDateFormatter *sPhoneTF = nil;
                static dispatch_once_t ptfOnce;
                dispatch_once(&ptfOnce, ^{
                    sPhoneTF = [[NSDateFormatter alloc] init];
                    sPhoneTF.dateFormat = @"HH:mm:ss";
                });
                [phoneTgLock lock];
                sPhoneTF.timeZone = [NSTimeZone systemTimeZone] ?: [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
                NSString *tStr = [sPhoneTF stringFromDate:[NSDate date]] ?: @"";
                [phoneTgLock unlock];

                NSString *stStr = [NSString stringWithFormat:@"%@/%@",
                                   ev.orderStatus.length > 0 ? ev.orderStatus : @"?",
                                   ev.pickupStatus.length > 0 ? ev.pickupStatus : @"?"];
                NSString *svcStr = ev.serviceDisplayName.length > 0 ? ev.serviceDisplayName : @"Xanh SM";

                NSMutableArray<NSString *> *logPhones = [NSMutableArray arrayWithCapacity:3];
                if (ev.pickupPhone.length >= 8)  [logPhones addObject:[NSString stringWithFormat:@"Lấy=%@", ev.pickupPhone]];
                if (ev.dropoffPhone.length >= 8 && ![ev.dropoffPhone isEqualToString:ev.pickupPhone]) {
                    [logPhones addObject:[NSString stringWithFormat:@"Giao=%@", ev.dropoffPhone]];
                }
                if (logPhones.count == 0 && ev.primaryNormalizedPhone.length >= 8) {
                    [logPhones addObject:ev.primaryNormalizedPhone];
                }
                appendDaemonLog(@"[SĐT KHÁCH] %@ (%@) | %@",
                                svcStr,
                                ev.sniffSourceTag ?: @"FSCache",
                                [logPhones componentsJoinedByString:@" • "]);
                notify_post(kNotifyStatsUpdated);

                NSString *cardHTML = [TelegramLogRelay formatPhoneContactCardHTMLWithPrimaryPhone:ev.primaryNormalizedPhone
                                                                                    customerPhone:ev.customerPhone
                                                                                      pickupPhone:ev.pickupPhone
                                                                                     dropoffPhone:ev.dropoffPhone
                                                                                        actorName:ev.customerName
                                                                                     serviceTitle:svcStr
                                                                                          orderId:ev.orderId
                                                                                        sourceTag:ev.sniffSourceTag
                                                                                        statusStr:stStr
                                                                                          timeStr:tStr];
                [[TelegramLogRelay sharedRelay] enqueuePhoneContactCardHTML:cardHTML];
            }
        }];

        // Start 2-Phase Kernel kqueue VNODE Sniffer (0% Idle CPU, <0.2ms wakeup on vn.gsm.md.plist & Cache.db-wal):
        [[GSMOrderPayloadSniffer sharedSniffer] startRealtimeKernelMonitorWithConfigProvider:^FilterConfig *{
            return config;
        } eventHandler:^(NSString *ambushULID, GSMSniffedOrder *sniffedOrder) {
            if (sniffedOrder) {
                [scanner preEvaluateSniffedOrder:sniffedOrder withConfig:config];
            }
            triggerRealtimeOrderAmbushWakeup(1.65);
        }];

        BOOL lowRAMMode           = isLowRAMDevice();
        uint64_t sleepTrimMB      = lowRAMMode ? 185 : 240;
        uint64_t idleActiveTrimMB = lowRAMMode ? 215 : 280;

        if (!hadPreviousVersion) {
            CIImage *probeImg = [engine captureScreenCIImage];
            BOOL screenOk = (probeImg != nil && engine.lastCaptureHadPixels);
            appendDaemonLog(@"pind v%@ Siêu Nhẹ RAM%@ + Snipe kqueue + Bắn Map + DB 3 Sàn (%ld quán + %ld ghim) chạy (WD:%d WK:%d, Quét:%@)",
                            kCurrentDaemonVersion,
                            lowRAMMode ? @" (2GB)" : @"",
                            (long)foodEngine.loadedMerchantCount,
                            (long)foodEngine.loadedStreetPinCount,
                            getRunningWatchdogPID(), myPid,
                            screenOk ? @"OK" : @"LỖI");
            notify_post(kNotifyStatsUpdated);
        }

        if (isFreshUserStart) {
            // v5.6.13: Always push an instant priority [PHONE-DIAG] startup card (0.15s queue, bypasses 6s batch timer)
            // on fresh install OR Master OFF->ON toggle so user sees exact container/CacheWAL/Prefs status right away.
            FilterConfig *bootCfgCopy = config;
            dispatch_async(bgQ, ^{
                NSString *detPhone = @"";
                NSString *rep = [[GSMOrderPayloadSniffer sharedSniffer] buildLivePhoneDiagnosticReportWithConfig:bootCfgCopy outDetectedPhone:&detPhone];
                appendDaemonLog(@"[PHONE-DIAG] Khởi động v%@ | %@", kCurrentDaemonVersion, [rep stringByReplacingOccurrencesOfString:@"\n" withString:@" || "]);
                NSMutableString *html = [NSMutableString stringWithCapacity:512];
                [html appendFormat:@"📡 <b>[PHONE-DIAG] Khởi Động v%@</b>\n<pre>%@</pre>",
                 kCurrentDaemonVersion,
                 [TelegramLogRelay escapeHTML:rep ?: @"(trống)"]];
                if (detPhone.length >= 8) {
                    [html appendFormat:@"\n📞 SĐT khách: %@", [TelegramLogRelay escapeHTML:detPhone]];
                }
                [[TelegramLogRelay sharedRelay] enqueuePhoneContactCardHTML:html];
                [[TelegramLogRelay sharedRelay] flushNow];
            });
        }

        BOOL inActiveTripSession = NO;
        int consecutiveOfflineInterrupts = 0;

        // Seamlessly finish an in-progress Food Pause if revived mid-countdown
        if (state.pauseEndEpoch > bootEpoch + 2.0 && config.masterEnabled) {
            runOfflinePauseAndRestartCycle(&config, state, engine, scanner, YES, &inActiveTripSession, nil, 0.0, 0, nil);
        }

        NSInteger retryCount                  = 0;
        int bannerSwipeCountForPopup          = 0;
        NSString *lastSkippedPopupSignature   = nil;
        NSString *lastHandledOrderFingerprint = nil;
        NSString *pendingHandledSniffedOrderId = nil;
        double lastHandledOrderEpoch          = 0.0;
        BOOL lastHandledWasAccept             = NO;
        NSMutableArray<NSNumber *> *recentRejectEpochs = [NSMutableArray arrayWithCapacity:8];
        double lastSeenUnactedPopupEpoch      = 0.0;
        double lastAutoAcceptEpoch            = 0.0;
        BOOL seenLobbyOnlineBeforeTrip        = NO;
        double lastLobbyOnlineEpoch           = 0.0;
        BOOL wasInCoolSleep                   = NO;
        double lockedSinceEpoch               = 0.0;
        int coolSleepTickCounter              = 0;
        double turboUntilEpoch                = bootEpoch + 3.0;
        double postTransitionUntilEpoch       = 0.0;
        double lastFullOCREpoch               = 0.0;
        double lastHeartbeatSaveEpoch         = bootEpoch;
        double lastPressureReliefEpoch        = bootEpoch;

        while (!gShouldExit) {
            @autoreleasepool {
                @try {
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, false);
                double now = [[NSDate date] timeIntervalSince1970];
                BOOL inAmbushMode = (now < gAmbushUntilEpoch);
                if (inAmbushMode) {
                    [engine ensureFreshHIDClientBeforeTouch];
                }

                if (now - lastHeartbeatSaveEpoch >= 5.0) {
                    if (readRawPidValueFromFile(kDaemonPidPath) != myPid) {
                        writeStringUnprotectedAtomically(myPidStr, kDaemonPidPath);
                    }
                    if (config.masterEnabled && getRunningWatchdogPID() <= 0 && myLiveBinPath.length > 0) {
                        spawnRoot(myLiveBinPath, @[@"--daemonize"]);
                    }
                    processPendingMapRelayQueueIfAny(config);
                    BOOL didMidnight = NO;
                    BOOL arRolled = refreshARGuardState(state, config, scanner, now, YES, &didMidnight);
                    if (didMidnight) {
                        [recentRejectEpochs removeAllObjects];
                        lastSeenUnactedPopupEpoch   = 0.0;
                        lastHandledOrderFingerprint = nil;
                        lastHandledOrderEpoch       = 0.0;
                        lastHandledWasAccept        = NO;
                        seenLobbyOnlineBeforeTrip   = NO;
                        lastLobbyOnlineEpoch        = 0.0;
                        if (!isDeviceScreenLocked() && config.masterEnabled && config.statusPillHUDEnabled) {
                            [[StealthStatusPillHUD sharedHUD] showActionToastWithSummary:@"00:00 RESET 0/0"
                                                                                isAccept:YES
                                                                             durationSec:3.0];
                            [[StealthStatusPillHUD sharedHUD] updateWithMode:(inActiveTripSession ? StealthPillModeActiveTrip : StealthPillModeScanning)
                                                               acceptedCount:0
                                                               rejectedCount:0
                                                           pauseRemainingSec:0
                                                           orderPopupVisible:NO
                                                                     enabled:YES];
                        }
                    }
                    state.workerHeartbeatEpoch = now;
                    [state saveStateAndNotify:(arRolled || didMidnight)];
                    lastHeartbeatSaveEpoch = now;
                }

                if (gNeedsReload) {
                    FilterConfig *reloaded = [FilterConfig loadFromDisk];
                    if (!reloaded.masterEnabled && readMasterEnabledSafely(YES)) {
                        reloaded.masterEnabled = YES;
                    }
                    config = reloaded;
                    gNeedsReload = NO;
                    [[TelegramLogRelay sharedRelay] updateWithConfig:config];
                    BOOL didReloadMidnight = NO;
                    refreshARGuardState(state, config, scanner, now, YES, &didReloadMidnight);
                    if (didReloadMidnight) {
                        [recentRejectEpochs removeAllObjects];
                    }
                    state.workerHeartbeatEpoch = now;
                    [state saveStateAndNotify:YES];
                    lastHeartbeatSaveEpoch = now;
                    syncGoogleMapsSchemeInterceptionForConfig(config);
                    resetFrontmostAppMonitors();
                    [engine invalidateAnalyzedBaseline];
                }
                if (gResetCntRequested) {
                    gResetCntRequested = NO;
                    state.statAcceptedCount     = 0;
                    state.statRejectedCount     = 0;
                    state.arRecoveryActive      = NO;
                    state.arRecoveryTier        = ARRecoveryTierNormal;
                    state.arEffectivePct        = -1.0;
                    state.arServerPct           = -1.0;
                    state.arServerSyncEpoch     = 0.0;
                    state.arServerRank          = @"";
                    state.arUnlockNotifiedToday = NO;
                    state.arTrackingDateYMD     = LocalCalendarDateYMDForEpoch(now, nil);
                    [recentRejectEpochs removeAllObjects];
                    refreshARGuardState(state, config, scanner, now, NO, NULL);
                    [state saveStateAndNotify:YES];
                }
                if (gSyncARStatsRequested) {
                    gSyncARStatsRequested = NO;
                    RuntimeDaemonState *disk = [RuntimeDaemonState loadState];
                    state.statAcceptedCount     = MAX(0, disk.statAcceptedCount);
                    state.statRejectedCount     = MAX(0, disk.statRejectedCount);
                    state.arRecoveryActive      = NO;
                    state.arServerPct           = -1.0;
                    state.arServerSyncEpoch     = 0.0;
                    state.arServerRank          = @"";
                    state.arUnlockNotifiedToday = (state.statAcceptedCount >= 3);
                    state.arTrackingDateYMD     = LocalCalendarDateYMDForEpoch(now, nil);
                    [recentRejectEpochs removeAllObjects];
                    refreshARGuardState(state, config, scanner, now, YES, NULL);
                    [state saveStateAndNotify:YES];
                    appendDaemonLog(@"[AR GUARD] Đã khớp tay sổ đếm: Nhận %ld / Hủy %ld (AR=%.1f%%, Bậc=%ld)",
                                    (long)state.statAcceptedCount,
                                    (long)state.statRejectedCount,
                                    state.arEffectivePct >= 0.0 ? state.arEffectivePct : 100.0,
                                    (long)state.arRecoveryTier);
                    notify_post(kNotifyStatsUpdated);
                }
                if (gServerARUpdated) {
                    double srvPct = -1.0, srvEpoch = 0.0;
                    NSString *srvRank = @"", *srvSrc = @"WAL";
                    [gServerARLock lock];
                    gServerARUpdated = NO;
                    srvPct   = gPendingServerARPct;
                    srvRank  = gPendingServerARRank ?: @"";
                    srvSrc   = gPendingServerARSource ?: @"WAL";
                    srvEpoch = gPendingServerAREpoch;
                    [gServerARLock unlock];
                    if (srvPct >= 0.0 && srvPct <= 100.0) {
                        BOOL isHistoricalSrc = ([srvSrc isEqualToString:@"CacheDB"] || [srvSrc isEqualToString:@"LibCache"]);
                        BOOL hasFreshLiveAR  = (state.arServerPct >= 0.0 && state.arServerSyncEpoch > 0.0 && (now - state.arServerSyncEpoch) < 600.0);
                        if (isHistoricalSrc && hasFreshLiveAR) {
                            // Never let stale SQLite CacheDB overwrite live CacheWAL/FSCache acceptance_rate!
                            srvPct = -1.0;
                        }
                    }
                    if (srvPct >= 0.0 && srvPct <= 100.0) {
                        double prevPct = state.arServerPct;
                        NSString *prevRank = state.arServerRank ?: @"";
                        BOOL changedVal = (prevPct < 0.0 || fabs(srvPct - prevPct) >= 0.05 || ![srvRank isEqualToString:prevRank]);
                        state.arServerPct       = srvPct;
                        state.arServerRank      = srvRank;
                        state.arServerSyncEpoch = srvEpoch > 0.0 ? srvEpoch : now;
                        refreshARGuardState(state, config, scanner, now, YES, NULL);
                        [state saveStateAndNotify:changedVal];
                        if (changedVal) {
                            appendDaemonLog(@"[AR-SYNC] GSM (%@): Tỉ lệ nhận server = %.1f%%%@",
                                            srvSrc,
                                            srvPct,
                                            srvRank.length > 0 ? [NSString stringWithFormat:@" (Rank: %@)", srvRank] : @"");
                            notify_post(kNotifyStatsUpdated);
                        }
                    }
                }
                if (gDiagRequested) {
                    gDiagRequested = NO;
                    runDiagnosticCapture4Sec(config, engine, scanner, state);
                    continue;
                }

                if (!config.masterEnabled) {
                    if (readMasterEnabledSafely(YES)) {
                        config.masterEnabled = YES;
                    } else {
                        [[StealthStatusPillHUD sharedHUD] hideImmediately];
                        waitInterruptibleMs(650);
                        continue;
                    }
                }

                // Always track lock-screen state so unlocking after >= 3 mins spawns a 100% fresh Worker
                BOOL screenLocked = isDeviceScreenLocked();
                if (screenLocked) {
                    [[StealthStatusPillHUD sharedHUD] hideImmediately];
                    seenLobbyOnlineBeforeTrip = NO;
                    if (lockedSinceEpoch <= 0.0) {
                        lockedSinceEpoch = now;
                    }
                    if (!wasInCoolSleep) {
                        wasInCoolSleep = YES;
                        retryCount = 0;
                        bannerSwipeCountForPopup = 0;
                        [engine invalidateAnalyzedBaseline];
                        state.phaseDescription = @"Ngủ mát 0% Nhiệt (Đang khóa màn hình)";
                        state.workerHeartbeatEpoch = now;
                        [state saveStateAndNotify:YES];
                    }
                    if (!isMapRelayInFlight() &&
                        (now - lastPressureReliefEpoch) >= 45.0 &&
                        currentProcessFootprintMB() > sleepTrimMB) {
                        malloc_zone_pressure_relief(NULL, 0);
                        lastPressureReliefEpoch = now;
                    }
                    waitInterruptibleMs(750);
                    continue;
                } else if (lockedSinceEpoch > 0.0) {
                    lockedSinceEpoch = 0.0;
                    resetFrontmostAppMonitors();
                    [engine invalidateAnalyzedBaseline];
                    // Rebuild CAContext cleanly on unlock in case backboardd/CARenderServer invalidated remote contexts during display sleep
                    [[StealthStatusPillHUD sharedHUD] invalidateAndResetContext];
                    BOOL didUnlockMidnight = NO;
                    BOOL arUnlockChanged = refreshARGuardState(state, config, scanner, now, YES, &didUnlockMidnight);
                    if (didUnlockMidnight) {
                        [recentRejectEpochs removeAllObjects];
                        lastSeenUnactedPopupEpoch   = 0.0;
                        lastHandledOrderFingerprint = nil;
                        lastHandledOrderEpoch       = 0.0;
                        lastHandledWasAccept        = NO;
                    }
                    if (arUnlockChanged || didUnlockMidnight) {
                        state.workerHeartbeatEpoch = now;
                        [state saveStateAndNotify:YES];
                    }
                    turboUntilEpoch = now + 3.0;
                    malloc_zone_pressure_relief(NULL, 0);
                    lastPressureReliefEpoch = now;
                }

                BOOL preCapturedSensors = NO;

                // --- TẦNG HẠ NHIỆT 1: SMART-SLEEP KHI ĐANG Ở NGOÀI APP TÀI XẾ (TỰ PHỤC HỒI NẾU MONITOR KẸT) ---
                if (config.smartCoolMode) {
                    NSString *frontBid = currentFrontmostAppBundleIDForConfig(config);
                    BOOL canScan = isFrontmostAppAllowedForScan(frontBid, config);

                    // SELF-HEAL PIXEL PROBE:
                    // Even if BKSApplicationStateMonitor / FBSDisplayLayoutMonitor got stuck reporting a stale app
                    // (e.g. PinNhietDo after Map Relay bounce-back, SpringBoard banner, phone call, or Camera),
                    // probe screen pixels every 2 ticks (~1.2s) in 0.02ms (0 CIImage allocation) — or IMMEDIATELY on kqueue Ambush — to wake up when Xanh SM is on screen!
                    if (!canScan) {
                        coolSleepTickCounter++;
                        BOOL isGoogleMapsFront = [frontBid isEqualToString:@"com.google.Maps"];
                        int probeMod = isGoogleMapsFront ? 4 : 2;
                        if (inAmbushMode || (coolSleepTickCounter % probeMod) == 0) {
                            BOOL probeOk = [engine captureScreenSensorsOnly];
                            if (probeOk && !engine.lastFrameLooksLikeGoogleMapsNav &&
                                (engine.lastFrameLikelyHasOrderPopup ||
                                 engine.lastFrameHasBottomTealButton ||
                                 (!isGoogleMapsFront && engine.lastFrameLikelyHasLobbyPowerButton))) {
                                canScan = YES;
                                preCapturedSensors = YES;
                                resetFrontmostAppMonitors();
                            }
                        }
                        if (!canScan && (coolSleepTickCounter % 8) == 0) {
                            resetFrontmostAppMonitors();
                        }
                    }

                    if (!canScan) {
                        if (!wasInCoolSleep) {
                            wasInCoolSleep = YES;
                            seenLobbyOnlineBeforeTrip = NO;
                            retryCount = 0;
                            bannerSwipeCountForPopup = 0;
                            [engine invalidateAnalyzedBaseline];
                            state.phaseDescription = [frontBid isEqualToString:@"com.google.Maps"]
                                ? @"Ngủ mát 0% Nhiệt (Đang mở Google Maps)"
                                : [NSString stringWithFormat:@"Ngủ mát 0%% Nhiệt (App ngoài: %@)", frontBid ?: @"khác"];
                            state.workerHeartbeatEpoch = now;
                            [state saveStateAndNotify:YES];
                        }
                        [[StealthStatusPillHUD sharedHUD] updateWithMode:StealthPillModeCoolSleep
                                                           acceptedCount:state.statAcceptedCount
                                                           rejectedCount:state.statRejectedCount
                                                       pauseRemainingSec:0
                                                       orderPopupVisible:NO
                                                                 enabled:(config.masterEnabled && config.statusPillHUDEnabled)];

                        if (!isMapRelayInFlight() &&
                            (now - lastPressureReliefEpoch) >= 45.0 &&
                            currentProcessFootprintMB() > sleepTrimMB) {
                            malloc_zone_pressure_relief(NULL, 0);
                            lastPressureReliefEpoch = now;
                        }

                        waitInterruptibleMs(inAmbushMode ? 55 : 600);
                        continue;
                    } else if (wasInCoolSleep) {
                        wasInCoolSleep = NO;
                        coolSleepTickCounter = 0;
                        turboUntilEpoch = now + 2.5;
                        [engine invalidateAnalyzedBaseline];
                        state.phaseDescription = @"Đang trực tuyến / Canh đơn";
                        state.workerHeartbeatEpoch = now;
                        [state saveStateAndNotify:YES];
                    } else {
                        coolSleepTickCounter = 0;
                    }
                } else if (wasInCoolSleep) {
                    wasInCoolSleep = NO;
                    coolSleepTickCounter = 0;
                    state.phaseDescription = @"Đang trực tuyến / Canh đơn";
                    [state saveStateAndNotify:YES];
                }

                // --- CHỤP KHUNG HÌNH & TẦNG HẠ NHIỆT 2: CẢM BIẾN PIXEL 0.02ms CHẶN VISION OCR + 0 CIIMAGE ALLOC KHI MÀN HÌNH ĐỨNG YÊN ---
                BOOL hasCapturedPixels = preCapturedSensors ? engine.lastCaptureHadPixels : [engine captureScreenSensorsOnly];
                if (!hasCapturedPixels) {
                    waitInterruptibleMs(inAmbushMode ? 35 : MAX(250, config.scanIntervalMs));
                    continue;
                }

                if (config.smartCoolMode &&
                    engine.lastFrameLooksLikeGoogleMapsNav &&
                    !engine.lastFrameLikelyHasOrderPopup &&
                    !engine.lastFrameHasBottomTealButton) {
                    [[StealthStatusPillHUD sharedHUD] updateWithMode:StealthPillModeCoolSleep
                                                       acceptedCount:state.statAcceptedCount
                                                       rejectedCount:state.statRejectedCount
                                                   pauseRemainingSec:0
                                                   orderPopupVisible:NO
                                                             enabled:(config.masterEnabled && config.statusPillHUDEnabled)];
                    waitInterruptibleMs(600);
                    continue;
                }

                // --- TẦNG BẢO VỆ CAMERA XÁC NHẬN ĐƠN HÀNG ("Chụp ảnh xác nhận" trên iPhone 8 2GB RAM) ---
                // Khi tài xế mở Camera trong app để chụp ảnh nhận/giao hàng, cameracaptured + mediaserverd ngốn ~280MB RAM.
                // Giữ nguyên viên thuốc trạng thái trên thanh đỉnh, NHƯNG ngắt 100% Vision OCR (0 CIImage alloc) trên khung ngắm Camera!
                if (engine.lastFrameLooksLikeCameraViewfinder &&
                    !engine.lastFrameLikelyHasOrderPopup &&
                    !engine.lastFrameHasBottomTealButton &&
                    !engine.lastFrameHasOrderHeaderAtTop) {
                    [[StealthStatusPillHUD sharedHUD] updateWithMode:(inActiveTripSession ? StealthPillModeActiveTrip : activeScanningPillModeForState(state, config))
                                                       acceptedCount:state.statAcceptedCount
                                                       rejectedCount:state.statRejectedCount
                                                   pauseRemainingSec:0
                                                   orderPopupVisible:NO
                                                             enabled:(config.masterEnabled && config.statusPillHUDEnabled)];
                    [engine markCurrentFrameAnalyzed];
                    if ((now - lastPressureReliefEpoch) >= 20.0) {
                        malloc_zone_pressure_relief(NULL, 0);
                        lastPressureReliefEpoch = now;
                    }
                    waitInterruptibleMs(inAmbushMode ? 65 : 480);
                    continue;
                }

                NSInteger frameChangedBeforeMark = engine.lastFrameChangedSamples;
                BOOL hasPopupOrActionCandidate = engine.lastFrameLikelyHasOrderPopup ||
                                                 engine.lastFrameHasBottomTealButton ||
                                                 engine.lastFrameHasOrderHeaderAtTop ||
                                                 (retryCount > 0);

                if (config.smartCoolMode && !hasPopupOrActionCandidate) {
                    // CASE A: Uncovered bright teal Lobby [Power] circle is visible at (40, 455) in 0.01ms!
                    // We know with 100% certainty: in Lobby Online, NO order popup, NO '0.0/8' modal sheet -> SKIP Vision OCR & 0 CIImage alloc!
                    // During Ambush Mode (after kqueue detects a new order ULID), strobe the 0.02ms pixel sensors every 25ms until the card slides up!
                    if (engine.lastFrameLikelyHasLobbyPowerButton && frameChangedBeforeMark < 28) {
                        seenLobbyOnlineBeforeTrip = YES;
                        lastLobbyOnlineEpoch = now;
                        if (inActiveTripSession ||
                            ![state.phaseDescription isEqualToString:@"Đang trực tuyến / Canh đơn"]) {
                            inActiveTripSession = NO;
                            state.phaseDescription = @"Đang trực tuyến / Canh đơn";
                            state.workerHeartbeatEpoch = now;
                            [state saveStateAndNotify:YES];
                        }
                        [[StealthStatusPillHUD sharedHUD] updateWithMode:activeScanningPillModeForState(state, config)
                                                           acceptedCount:state.statAcceptedCount
                                                           rejectedCount:state.statRejectedCount
                                                       pauseRemainingSec:0
                                                       orderPopupVisible:NO
                                                                 enabled:(config.masterEnabled && config.statusPillHUDEnabled)];
                        consecutiveOfflineInterrupts = 0;
                        [engine markCurrentFrameAnalyzed];
                        NSInteger idleMs = inAmbushMode ? 25 : MAX(260, config.scanIntervalMs);
                        waitInterruptibleMs(idleMs);
                        continue;
                    }

                    // CASE B: Inside Green SM without any order popup candidate (!hasPopupOrActionCandidate).
                    // - Static screen (frameChangedBeforeMark <= 4): skip OCR for 2.4s.
                    // - Minor map drift (frameChangedBeforeMark < 16): throttle OCR to once every 0.85s.
                    // - High motion without any order popup candidate (e.g. moving Camera preview in "Chụp ảnh xác nhận" or panning map):
                    //   throttle OCR to once every 1.6s during an active trip (or 0.85s in Lobby) so live Camera video NEVER triggers a 5.5x/sec OCR storm!
                    //   The millisecond a real order popup appears, hasPopupOrActionCandidate flips to YES in 0.02ms and runs OCR in 0ms!
                    double highMotionInterval = inActiveTripSession ? 1.60 : 0.85;
                    BOOL shouldSkipIdleOCR = (!inAmbushMode &&
                                              now >= turboUntilEpoch &&
                                              now >= postTransitionUntilEpoch &&
                                              ((frameChangedBeforeMark <= 4 && (now - lastFullOCREpoch) < 2.4) ||
                                               (frameChangedBeforeMark < 16 && (now - lastFullOCREpoch) < 0.85) ||
                                               (frameChangedBeforeMark >= 16 && (now - lastFullOCREpoch) < highMotionInterval))) ||
                                             (inAmbushMode && frameChangedBeforeMark <= 6);
                    if (shouldSkipIdleOCR) {
                        [[StealthStatusPillHUD sharedHUD] updateWithMode:(inActiveTripSession ? StealthPillModeActiveTrip : activeScanningPillModeForState(state, config))
                                                           acceptedCount:state.statAcceptedCount
                                                           rejectedCount:state.statRejectedCount
                                                       pauseRemainingSec:0
                                                       orderPopupVisible:NO
                                                                 enabled:(config.masterEnabled && config.statusPillHUDEnabled)];
                        if (!isMapRelayInFlight() &&
                            (now - lastPressureReliefEpoch) >= 45.0 &&
                            currentProcessFootprintMB() > idleActiveTrimMB) {
                            malloc_zone_pressure_relief(NULL, 0);
                            lastPressureReliefEpoch = now;
                        }
                        NSInteger idleMs = inAmbushMode ? 25 : MAX(260, config.scanIntervalMs);
                        waitInterruptibleMs(idleMs);
                        continue;
                    }
                }

                CIImage *screenImg = [engine currentCapturedCIImage];
                if (!screenImg) {
                    waitInterruptibleMs(inAmbushMode ? 25 : MAX(250, config.scanIntervalMs));
                    continue;
                }

                [engine markCurrentFrameAnalyzed];
                lastFullOCREpoch = now;

                ScreenAnalysis *ana = [scanner analyzeScreenImage:screenImg
                                                       screenSize:engine.logicalScreenSize
                                                       yellowDotY:engine.lastOrderYellowDotY
                                                 hasBottomTealBar:engine.lastFrameHasBottomTealButton
                                                hasTopWhiteHeader:engine.lastFrameHasOrderHeaderAtTop
                                               headerIconWarmFood:engine.lastFrameHeaderIconWarmFood
                                               headerIconCoolRide:engine.lastFrameHeaderIconCoolRide
                                              hasLobbyPowerButton:engine.lastFrameLikelyHasLobbyPowerButton
                                                           config:config
                                                  priceRetryCount:retryCount];

                if (!ana.hasOrderPopup && hasPopupOrActionCandidate && frameChangedBeforeMark >= 18) {
                    // An actual order popup candidate (bottom teal bar or top white header) just slid in at 40ms:
                    // force a fast 180ms follow-up OCR scan! Never trigger this on pure Camera video or map panning (!hasPopupOrActionCandidate).
                    postTransitionUntilEpoch = now + 0.85;
                }

                // 1. CẬP NHẬT TRẠNG THÁI ĐANG TRONG CHUYẾN (CHỐNG TẮT APP KHI TỪ CHỐI ĐƠN FOOD NỐI CHUYẾN + ĐẾM ĐƠN NHẬN TAY & TỰ ĐỘNG NHẬN XANH SM)
                BOOL wasInActiveTripBefore = inActiveTripSession;
                if (ana.isPaymentConfirmScreen) {
                    inActiveTripSession = NO;
                    seenLobbyOnlineBeforeTrip = NO;
                } else if (ana.isLobbyOnline) {
                    inActiveTripSession = NO;
                    consecutiveOfflineInterrupts = 0;
                    seenLobbyOnlineBeforeTrip = YES;
                    lastLobbyOnlineEpoch = now;
                } else if (ana.isLobbyOffline) {
                    inActiveTripSession = NO;
                    consecutiveOfflineInterrupts = 0;
                    seenLobbyOnlineBeforeTrip = NO;
                } else if (ana.isAnyActiveTripScreen) {
                    inActiveTripSession = YES;
                    consecutiveOfflineInterrupts = 0;
                    if (!wasInActiveTripBefore &&
                        lastSeenUnactedPopupEpoch > 0.0 &&
                        (now - lastSeenUnactedPopupEpoch) <= 22.0 &&
                        (now - lastAutoAcceptEpoch) > 22.0) {
                        lastSeenUnactedPopupEpoch = 0.0;
                        seenLobbyOnlineBeforeTrip = NO;
                        lastLobbyOnlineEpoch = 0.0;
                        state.statAcceptedCount += 1;
                        [recentRejectEpochs removeAllObjects];
                        refreshARGuardState(state, config, scanner, now, YES, NULL);
                        checkAndNotify3OrderUnlock(state, config, YES);
                        state.workerHeartbeatEpoch = now;
                        [state saveStateAndNotify:YES];
                        appendDaemonLog(@"[AR GUARD] Phát hiện tự bấm Nhận tay (+1) -> Nhận %ld / Hủy %ld (%.1f%%)",
                                        (long)state.statAcceptedCount,
                                        (long)state.statRejectedCount,
                                        state.arEffectivePct >= 0.0 ? state.arEffectivePct : 100.0);
                        notify_post(kNotifyStatsUpdated);
                    } else if (!wasInActiveTripBefore &&
                               seenLobbyOnlineBeforeTrip &&
                               lastLobbyOnlineEpoch > 0.0 &&
                               (now - lastLobbyOnlineEpoch) <= 35.0 &&
                               (now - lastAutoAcceptEpoch) > 25.0) {
                        seenLobbyOnlineBeforeTrip = NO;
                        lastLobbyOnlineEpoch = 0.0;
                        lastSeenUnactedPopupEpoch = 0.0;
                        state.statAcceptedCount += 1;
                        [recentRejectEpochs removeAllObjects];
                        refreshARGuardState(state, config, scanner, now, YES, NULL);
                        checkAndNotify3OrderUnlock(state, config, YES);
                        state.workerHeartbeatEpoch = now;
                        [state saveStateAndNotify:YES];
                        appendDaemonLog(@"[AR GUARD] Đếm đơn Xanh SM Tự Động Nhận (+1) -> Nhận %ld / Hủy %ld (%.1f%%)",
                                        (long)state.statAcceptedCount,
                                        (long)state.statRejectedCount,
                                        state.arEffectivePct >= 0.0 ? state.arEffectivePct : 100.0);
                        notify_post(kNotifyStatsUpdated);
                    }
                }

                [[StealthStatusPillHUD sharedHUD] updateWithMode:(inActiveTripSession ? StealthPillModeActiveTrip : activeScanningPillModeForState(state, config))
                                                   acceptedCount:state.statAcceptedCount
                                                   rejectedCount:state.statRejectedCount
                                               pauseRemainingSec:0
                                               orderPopupVisible:ana.hasOrderPopup
                                                         enabled:(config.masterEnabled && config.statusPillHUDEnabled)];

                // 2. XỬ LÝ BẢNG NỔ ĐƠN ('Bike' / 'Express' / 'Express 2H' vs 'Green Food')
                if (ana.hasOrderPopup) {
                    turboUntilEpoch = now + 4.0;
                    if (pendingHandledSniffedOrderId.length > 0 &&
                        ana.sniffedOrderId.length > 0 &&
                        ![ana.sniffedOrderId isEqualToString:pendingHandledSniffedOrderId]) {
                        [[GSMOrderPayloadSniffer sharedSniffer] markOrderHandled:pendingHandledSniffedOrderId];
                        pendingHandledSniffedOrderId = nil;
                    }

                    // WEAK-4G SPINNING POPUP GUARD:
                    // If we JUST confirmed-tapped [Nhận] (0.85s) or [X] (4.2s) on this exact order and 4G lag keeps it spinning,
                    // wait smoothly for GSM server ACK without double-tapping or double-counting stats!
                    if (!config.dryRunMode &&
                        isSameSpinningOrderOnWeak4G(ana, lastHandledOrderFingerprint, lastHandledOrderEpoch, lastHandledWasAccept, now)) {
                        usleep(220000);
                        continue;
                    }

                    if (ana.orderAction == OrderActionHeaderCovered) {
                        retryCount++;
                        if (!config.dryRunMode && bannerSwipeCountForPopup < 2 && (retryCount == 1 || retryCount == 3)) {
                            CGFloat midX = engine.logicalScreenSize.width * 0.5;
                            [engine performQuickSwipeFromPoint:CGPointMake(midX, 62.0)
                                                       toPoint:CGPointMake(midX, 6.0)
                                                    durationMs:55];
                            bannerSwipeCountForPopup++;
                            appendDaemonLog(@"[CHỐNG CHE] Vuốt hất banner thông báo đỉnh màn hình (nhịp %d) để đọc rõ tên đơn...", bannerSwipeCountForPopup);
                            notify_post(kNotifyStatsUpdated);
                            usleep(165000);
                            continue;
                        }
                        usleep(115000);
                        continue;
                    }

                    if (ana.orderAction == OrderActionWaitRetryPrice) {
                        retryCount++;
                        usleep(115000);
                        continue;
                    }

                    if (ana.orderAction == OrderActionSkipDisabled) {
                        lastSeenUnactedPopupEpoch = now;
                        retryCount = 0;
                        bannerSwipeCountForPopup = 0;
                        NSString *sig = ana.orderReason ?: @"skip";
                        if (![lastSkippedPopupSignature isEqualToString:sig]) {
                            lastSkippedPopupSignature = sig;
                            appendDaemonLog(@"%@", sig);
                            recordStructuredOrderAndSyncTelegram(ana, ana.isAR50CliffHold ? @"HOLD_50" : @"SKIP", config);
                            if (ana.isAR50CliffHold) {
                                if (config.hapticEnabled) triggerHapticFeedback(NO);
                                if (!isDeviceScreenLocked() && config.masterEnabled && config.statusPillHUDEnabled) {
                                    [[StealthStatusPillHUD sharedHUD] showActionToastWithSummary:@"VÁCH 50% • TỰ CHỌN!"
                                                                                        isAccept:NO
                                                                                     durationSec:3.0];
                                }
                            }
                            notify_post(kNotifyStatsUpdated);
                        }
                        usleep(550000);
                        continue;
                    }

                    if (ana.orderAction == OrderActionTapAccept || ana.orderAction == OrderActionTapRejectX) {
                        uint32_t spentVerifyMs = 0;

                        // KHÓA KIỂM CHỨNG GIÁ 2 KHUNG HÌNH CHO ĐƠN GREEN FOOD & BIKE LỌC GIÁ (CHỐNG NHÒE 17k -> 77k KHI DÙNG OCR THUẦN)
                        // Nếu đã xác thực giá số nguyên 100% từ gói tin ngầm GSM (priceVerifiedByPayload), bỏ qua chờ 95ms để đớp/hủy tức thì!
                        BOOL needsTwoFrameFareVerify =
                            ((ana.isGreenFood && !config.rejectAllFood) ||
                             (ana.isPassengerBike && config.filterBikeEnabled && !config.rejectAllBike)) &&
                            !ana.priceVerifiedByPayload;
                        if (needsTwoFrameFareVerify) {
                            double tVerifyStart = CFAbsoluteTimeGetCurrent();
                            usleep(95000);
                            if (gShouldExit) break;

                            CIImage *verifyImg = [engine captureScreenCIImage];
                            if (verifyImg) {
                                [engine markCurrentFrameAnalyzed];
                                ScreenAnalysis *verifyAna = [scanner analyzeScreenImage:verifyImg
                                                                             screenSize:engine.logicalScreenSize
                                                                             yellowDotY:engine.lastOrderYellowDotY
                                                                       hasBottomTealBar:engine.lastFrameHasBottomTealButton
                                                                      hasTopWhiteHeader:engine.lastFrameHasOrderHeaderAtTop
                                                                     headerIconWarmFood:engine.lastFrameHeaderIconWarmFood
                                                                     headerIconCoolRide:engine.lastFrameHeaderIconCoolRide
                                                                    hasLobbyPowerButton:engine.lastFrameLikelyHasLobbyPowerButton
                                                                                 config:config
                                                                        priceRetryCount:retryCount + 1];
                                if (!verifyAna.hasOrderPopup) {
                                    retryCount = 0;
                                    bannerSwipeCountForPopup = 0;
                                    continue;
                                }
                                if ((verifyAna.isGreenFood || verifyAna.isPassengerBike) && verifyAna.detectedPriceVND > 0) {
                                    if (verifyAna.detectedPriceVND != ana.detectedPriceVND && retryCount < 2) {
                                        // Giá đang dao động do trượt bảng -> Đợi nhịp kế tiếp lấy số đứng im
                                        retryCount++;
                                        continue;
                                    }
                                    ana = verifyAna;
                                }
                            }
                            double verifyElapsedMs = (CFAbsoluteTimeGetCurrent() - tVerifyStart) * 1000.0;
                            spentVerifyMs = (verifyElapsedMs > 0.0) ? (uint32_t)verifyElapsedMs : 95;
                        }

                        retryCount = 0;
                        bannerSwipeCountForPopup = 0;
                        lastSkippedPopupSignature = nil;

                        if (ana.orderAction != OrderActionTapAccept && ana.orderAction != OrderActionTapRejectX) {
                            continue;
                        }

                        BOOL isAccept = (ana.orderAction == OrderActionTapAccept);
                        BOOL newOrderArrivedImmediately = NO;
                        NSInteger minD = isAccept ? config.acceptDelayMinMs : config.rejectDelayMinMs;
                        NSInteger maxD = isAccept ? config.acceptDelayMaxMs : config.rejectDelayMaxMs;
                        if (maxD < minD) maxD = minD + 20;

                        uint32_t rawDelayMs = (uint32_t)(minD + arc4random_uniform((uint32_t)(maxD - minD + 1)));
                        uint32_t remainDelayMs = (rawDelayMs > spentVerifyMs + 25) ? (rawDelayMs - spentVerifyMs) : 25;
                        usleep(remainDelayMs * 1000);
                        if (gShouldExit) break;

                        if (config.dryRunMode) {
                            lastSeenUnactedPopupEpoch = now;
                            appendDaemonLog(@"[THỬ] %@ | Tâm (%.0f, %.0f) trễ %ums",
                                            ana.orderReason, ana.orderTargetPoint.x, ana.orderTargetPoint.y, rawDelayMs);
                            if (config.hapticEnabled) triggerHapticFeedback(isAccept);
                            NSString *dryToast = buildPillToastSummaryForOrder(ana, isAccept, YES);
                            [[StealthStatusPillHUD sharedHUD] showActionToastWithSummary:dryToast
                                                                                isAccept:isAccept
                                                                             durationSec:2.5];
                            [[StealthStatusPillHUD sharedHUD] updateWithMode:(inActiveTripSession ? StealthPillModeActiveTrip : activeScanningPillModeForState(state, config))
                                                               acceptedCount:state.statAcceptedCount
                                                               rejectedCount:state.statRejectedCount
                                                           pauseRemainingSec:0
                                                           orderPopupVisible:NO
                                                                     enabled:(config.masterEnabled && config.statusPillHUDEnabled)];
                            notify_post(kNotifyStatsUpdated);
                        } else {
                            // KHÓA AN TOÀN 0.5ms TRƯỚC KHI BẤM [X]: Nếu bảng đơn vừa tự trôi mất trong lúc chờ delay -> HỦY CHẠM NGAY!
                            if (!isAccept) {
                                BOOL preTapOk = [engine captureScreenSensorsOnly];
                                if (!preTapOk || !engine.lastFrameLikelyHasOrderPopup) {
                                    appendDaemonLog(@"[AN TOÀN] Bảng đơn Green Food vừa tự trôi mất trước khi hạ ngón tay -> Hủy cú chạm [X] (tránh bấm nhầm 0.0/8)!");
                                    [engine invalidateAnalyzedBaseline];
                                    notify_post(kNotifyStatsUpdated);
                                    turboUntilEpoch = [[NSDate date] timeIntervalSince1970] + 4.5;
                                    continue;
                                }
                                // Nếu đúng lúc sắp hạ ngón tay bấm [X] mà có Banner thông báo trượt xuống đè lên vùng y=52pt (!lastFrameHasOrderHeaderAtTop):
                                // Vuốt hất Banner bay lên trước rồi mới bấm [X], tuyệt đối không bấm trúng Banner!
                                if (!engine.lastFrameHasOrderHeaderAtTop) {
                                    CGFloat midX = engine.logicalScreenSize.width * 0.5;
                                    [engine performQuickSwipeFromPoint:CGPointMake(midX, 62.0)
                                                               toPoint:CGPointMake(midX, 6.0)
                                                            durationMs:50];
                                    appendDaemonLog(@"[CHỐNG CHE] Phát hiện Banner đè lên nút [X] -> Đã vuốt hất Banner lên trước khi bấm [X]!");
                                    usleep(145000);
                                    preTapOk = [engine captureScreenSensorsOnly];
                                    if (!preTapOk || !engine.lastFrameLikelyHasOrderPopup) {
                                        [engine invalidateAnalyzedBaseline];
                                        turboUntilEpoch = [[NSDate date] timeIntervalSince1970] + 4.5;
                                        continue;
                                    }
                                }
                            }

                            // BẤM VÒNG KÍN CÓ KIỂM CHỨNG & BỒI CHỐNG TRƯỢT CẢM ỨNG (CLOSED-LOOP TAP RETRY)
                            // Riêng nút [X] góc trên phải trùng khít vị trí nút ⚠️ / 0.0/8 ở sảnh -> Tối đa bồi 1 nhịp + chờ 620ms đủ đóng hẳn!
                            NSInteger maxRetries = isAccept ? config.tapVerifyRetries : MIN(1, config.tapVerifyRetries);
                            CGFloat tapJitter    = isAccept ? config.jitterRadiusPt   : MIN(3.0, config.jitterRadiusPt);
                            CGPoint targetPt     = ana.orderTargetPoint;
                            CGPoint actualPt     = targetPt;
                            NSInteger tapsSent   = 0;
                            BOOL confirmedGone   = NO;

                            for (NSInteger attempt = 0; attempt <= maxRetries && !gShouldExit; attempt++) {
                                if (attempt == 1) {
                                    [engine refreshHIDClient];
                                }
                                if (attempt > 0 && !isAccept) {
                                    // Nếu phát đầu bấm [X] Food chưa tắt (vướng banner góc trên), hất banner lên rồi kiểm tra lại pixel 1 lần nữa trước khi bồi!
                                    CGFloat midX = engine.logicalScreenSize.width * 0.5;
                                    [engine performQuickSwipeFromPoint:CGPointMake(midX, 62.0)
                                                               toPoint:CGPointMake(midX, 6.0)
                                                            durationMs:50];
                                    usleep(140000);
                                    BOOL recheckOk = [engine captureScreenSensorsOnly];
                                    if (!recheckOk || !engine.lastFrameLikelyHasOrderPopup || !engine.lastFrameHasOrderHeaderAtTop) {
                                        confirmedGone = YES;
                                        break;
                                    }
                                }

                                BOOL tapOk = [engine performHumanTapAtPoint:targetPt
                                                               jitterRadius:tapJitter
                                                                  holdMinMs:config.holdMinMs
                                                                  holdMaxMs:config.holdMaxMs
                                                             outActualPoint:&actualPt];
                                if (tapOk) {
                                    tapsSent++;
                                }

                                if (maxRetries <= 0) {
                                    confirmedGone = YES;
                                    break;
                                }

                                // Với [X] hủy Food: chờ đủ 620ms cho hiệu ứng trượt bảng đóng dứt điểm (không bồi xuyên xuống nút ⚠️ / 0.0/8)!
                                uint32_t postTapWaitUs = isAccept ? 380000 : 620000;
                                usleep(postTapWaitUs);
                                if (gShouldExit) break;

                                BOOL chkOk = [engine captureScreenSensorsOnly];
                                if (!chkOk) {
                                    confirmedGone = YES;
                                    break;
                                }

                                // Kiểm tra nhanh 0.01ms bằng cảm biến Pixel (0 CIImage alloc): nếu thanh xanh 'Nhận chuyến' đáy màn đã biến mất -> Bảng đơn đã tắt 100%!
                                if (!isAccept && !engine.lastFrameLikelyHasOrderPopup) {
                                    confirmedGone = YES;
                                    break;
                                }

                                CIImage *chkImg = [engine currentCapturedCIImage];
                                if (!chkImg) {
                                    confirmedGone = YES;
                                    break;
                                }

                                [engine markCurrentFrameAnalyzed];
                                ScreenAnalysis *chkAna = [scanner analyzeScreenImage:chkImg
                                                                          screenSize:engine.logicalScreenSize
                                                                          yellowDotY:engine.lastOrderYellowDotY
                                                                    hasBottomTealBar:engine.lastFrameHasBottomTealButton
                                                                   hasTopWhiteHeader:engine.lastFrameHasOrderHeaderAtTop
                                                                  headerIconWarmFood:engine.lastFrameHeaderIconWarmFood
                                                                  headerIconCoolRide:engine.lastFrameHeaderIconCoolRide
                                                                 hasLobbyPowerButton:engine.lastFrameLikelyHasLobbyPowerButton
                                                                              config:config
                                                                     priceRetryCount:2];
                                if (chkAna.isAnyActiveTripScreen) {
                                    inActiveTripSession = YES;
                                } else if (chkAna.isLobbyOnline || chkAna.isLobbyOffline || chkAna.isPaymentConfirmScreen || chkAna.hasAnyLobbyMarker) {
                                    inActiveTripSession = NO;
                                }

                                if (chkAna.hasBlockingBottomSheet && !config.dryRunMode) {
                                    appendDaemonLog(@"[GỠ KẸT] Đóng bảng '0.0/8 Lái xe liên tục' ngay sau khi hủy đơn!");
                                    dismissBlockingLobbySheet(engine, config);
                                    confirmedGone = YES;
                                    break;
                                }

                                if (!isAccept && chkAna.hasRejectConfirmPopup) {
                                    CGPoint cfmPt = CGPointZero;
                                    [engine performHumanTapAtPoint:chkAna.rejectConfirmPoint
                                                      jitterRadius:config.jitterRadiusPt
                                                         holdMinMs:config.holdMinMs
                                                         holdMaxMs:config.holdMaxMs
                                                    outActualPoint:&cfmPt];
                                    appendDaemonLog(@"Đã bấm xác nhận từ chối đơn Food tại (%.0f, %.0f)", cfmPt.x, cfmPt.y);
                                    usleep(350000);
                                    confirmedGone = YES;
                                    break;
                                }

                                if (!chkAna.hasOrderPopup || (!isAccept && chkAna.hasAnyLobbyMarker)) {
                                    confirmedGone = YES;
                                    break;
                                }

                                // Nếu vừa bấm [X] hủy đơn (Food hoặc Express Long Châu) xong mà nổ liền 1 đơn mới ngon (hoặc đơn thứ 2 khác quán/khác giá):
                                // DỪNG BỒI [X] NGAY LẬP TỨC để sang nhịp sau vồ đơn mới hoặc xử lý chuẩn đơn mới!
                                if (!isAccept) {
                                    double chkEpoch = [[NSDate date] timeIntervalSince1970];
                                    BOOL switchedToAcceptOrder = (chkAna.orderAction == OrderActionTapAccept);
                                    BOOL switchedToDifferentOrder = (ana.orderFingerprint.length > 0 &&
                                                                     !isSameSpinningOrderOnWeak4G(chkAna, ana.orderFingerprint, chkEpoch, NO, chkEpoch));
                                    if (switchedToAcceptOrder || switchedToDifferentOrder) {
                                        confirmedGone = YES;
                                        newOrderArrivedImmediately = YES;
                                        break;
                                    }
                                    if (!engine.lastFrameHasOrderHeaderAtTop && chkAna.orderAction != OrderActionHeaderCovered) {
                                        // Tiêu đề đơn đã tụt khỏi đỉnh màn hình -> Đang đóng dở, tuyệt đối không bồi!
                                        confirmedGone = YES;
                                        break;
                                    }
                                }

                                // Bảng đơn cũ vẫn còn trên màn hình -> cập nhật tọa độ nút mới nhất để bồi ngay!
                                if ((isAccept && chkAna.orderAction == OrderActionTapAccept) ||
                                    (!isAccept && chkAna.orderAction == OrderActionTapRejectX)) {
                                    targetPt = chkAna.orderTargetPoint;
                                }
                            }

                            if (tapsSent > 0) {
                                double doneNow = [[NSDate date] timeIntervalSince1970];
                                // CRITICAL: Only lock out Accept if the card actually closed (confirmedGone)!
                                // If an Accept tap missed and the popup is still sitting there, allow immediate retry on next loop!
                                if (ana.orderFingerprint.length > 0 && (!isAccept || confirmedGone)) {
                                    lastHandledOrderFingerprint = ana.orderFingerprint;
                                    lastHandledOrderEpoch       = doneNow;
                                    lastHandledWasAccept        = isAccept;
                                }
                                if (ana.sniffedOrderId.length > 0) {
                                    if (isAccept) {
                                        [phoneTgLock lock];
                                        latestAcceptedOrderIdForPhone = [ana.sniffedOrderId copy];
                                        [phoneTgLock unlock];
                                    }
                                    if (confirmedGone) {
                                        [[GSMOrderPayloadSniffer sharedSniffer] markOrderHandled:ana.sniffedOrderId];
                                        if (pendingHandledSniffedOrderId.length > 0) {
                                            [[GSMOrderPayloadSniffer sharedSniffer] markOrderHandled:pendingHandledSniffedOrderId];
                                            pendingHandledSniffedOrderId = nil;
                                        }
                                    } else {
                                        // Popup is still on screen (e.g. spinning on weak 4G or tap missed);
                                        // keep ULID readable while visible and blacklist it as soon as the card closes!
                                        pendingHandledSniffedOrderId = ana.sniffedOrderId;
                                    }
                                }
                                if (isAccept) {
                                    if (confirmedGone) {
                                        inActiveTripSession = YES;
                                        seenLobbyOnlineBeforeTrip = NO;
                                        lastLobbyOnlineEpoch = 0.0;
                                        consecutiveOfflineInterrupts = 0;
                                        lastAutoAcceptEpoch = doneNow;
                                        lastSeenUnactedPopupEpoch = 0.0;
                                        [recentRejectEpochs removeAllObjects];
                                        state.statAcceptedCount += 1;
                                        state.phaseDescription = @"Đang trong chuyến xe / Canh nối chuyến";
                                    }
                                } else {
                                    state.statRejectedCount += 1;
                                    [recentRejectEpochs addObject:@(doneNow)];
                                    while (recentRejectEpochs.count > 0 && (doneNow - [recentRejectEpochs.firstObject doubleValue]) > 180.0) {
                                        [recentRejectEpochs removeObjectAtIndex:0];
                                    }
                                }
                                refreshARGuardState(state, config, scanner, doneNow, YES, NULL);
                                state.workerHeartbeatEpoch = doneNow;
                                [state saveStateAndNotify:YES];

                                NSString *tapNote = (tapsSent == 1)
                                    ? @"Ăn ngay phát 1"
                                    : [NSString stringWithFormat:@"Bồi %ld phát%@", (long)tapsSent, confirmedGone ? @" ăn chắc" : @" (sẽ bồi tiếp nếu còn)"];
                                appendDaemonLog(@"%@ | Chạm (%.0f, %.0f) [%@]",
                                                ana.orderReason, actualPt.x, actualPt.y, tapNote);
                                if (!isAccept || confirmedGone) {
                                    NSString *actTag = isAccept
                                        ? (ana.isARRecoveryOverride ? @"AR_ACCEPT" : @"ACCEPT")
                                        : @"REJECT";
                                    recordStructuredOrderAndSyncTelegram(ana, actTag, config);
                                }
                                if (config.hapticEnabled && (!isAccept || confirmedGone)) triggerHapticFeedback(isAccept);
                                if (!isAccept || confirmedGone) {
                                    NSString *toastSummary = buildPillToastSummaryForOrder(ana, isAccept, NO);
                                    [[StealthStatusPillHUD sharedHUD] showActionToastWithSummary:toastSummary
                                                                                        isAccept:isAccept
                                                                                     durationSec:2.5];
                                    [[StealthStatusPillHUD sharedHUD] updateWithMode:(inActiveTripSession ? StealthPillModeActiveTrip : activeScanningPillModeForState(state, config))
                                                                       acceptedCount:state.statAcceptedCount
                                                                       rejectedCount:state.statRejectedCount
                                                                   pauseRemainingSec:0
                                                                   orderPopupVisible:NO
                                                                             enabled:(config.masterEnabled && config.statusPillHUDEnabled)];
                                    if (isAccept && confirmedGone && checkAndNotify3OrderUnlock(state, config, inActiveTripSession)) {
                                        [state saveStateAndNotify:NO];
                                    }
                                }
                                notify_post(kNotifyStatsUpdated);
                            }
                        }

                        [engine invalidateAnalyzedBaseline];

                        // CASE 1: Nổ liền đơn thứ 2 ngay tức khắc sau khi vừa hủy -> Xử lý đơn mới luôn với độ trễ 0ms!
                        if (!isAccept && newOrderArrivedImmediately) {
                            appendDaemonLog(@"Nổ chèn đơn mới ngay lập tức -> Dừng Tắt app để vồ/xử lý đơn mới ngay!");
                            turboUntilEpoch = [[NSDate date] timeIntervalSince1970] + 6.5;
                            continue;
                        }

                        // CASE 2: Đơn hủy kiểu NỐI CHUYẾN khi đang dở cuốc xe -> CHỈ TỪ CHỐI [X], TUYỆT ĐỐI KHÔNG TẮT APP!
                        if (!isAccept && inActiveTripSession) {
                            if (ana.isGreenFood) {
                                appendDaemonLog(@"Đã từ chối Food nối chuyến — Đang trong chuyến xe nên giữ nguyên cuốc, KHÔNG tắt app!");
                                state.phaseDescription = @"Đang trong chuyến xe / Canh nối chuyến";
                                state.workerHeartbeatEpoch = [[NSDate date] timeIntervalSince1970];
                                [state saveStateAndNotify:YES];
                            }
                            NSInteger cdTripMs = MAX(450, MIN(900, config.cooldownMs - 380));
                            usleep((useconds_t)(cdTripMs * 1000));
                            continue;
                        }

                        // CASE 3A: Ở sảnh chờ rảnh rỗi vừa hủy Food -> Vào quy trình Tắt nhận chuyến + Kill App (nếu nổ chèn đơn mới thì tự ngắt quay ra ngay!)
                        if (!isAccept && ana.isGreenFood && config.pauseAfterRejectFood) {
                            BOOL interruptedByNewOrder = runOfflinePauseAndRestartCycle(&config, state, engine, scanner, NO, &inActiveTripSession, lastHandledOrderFingerprint, lastHandledOrderEpoch, 0, @"xả Food");
                            if (!interruptedByNewOrder) {
                                [recentRejectEpochs removeAllObjects];
                                if (pendingHandledSniffedOrderId.length > 0) {
                                    [[GSMOrderPayloadSniffer sharedSniffer] markOrderHandled:pendingHandledSniffedOrderId];
                                    pendingHandledSniffedOrderId = nil;
                                }
                            }
                            if (interruptedByNewOrder && consecutiveOfflineInterrupts < 8) {
                                consecutiveOfflineInterrupts++;
                                turboUntilEpoch = [[NSDate date] timeIntervalSince1970] + 6.5;
                                continue;
                            }
                            consecutiveOfflineInterrupts = 0;
                            continue;
                        }

                        // CASE 3B: Anti-Streak Auto-Offline (cắt chuỗi xả đơn rác cho CẢ Bike / Express Long Châu / Food khi tắt pauseFood)
                        // Kích hoạt khi bấm [X] >= 2 đơn liên tiếp trong 3 phút HOẶC vừa bấm [X] lúc AR sát ngưỡng an toàn (<= arEnterPct + 3%) HOẶC quỹ hủy chỉ còn <= 1 đơn!
                        BOOL nearARFloor = (state.arEffectivePct >= 0.0 && state.arEffectivePct <= (double)(config.arEnterPct + 3));
                        BOOL lowRejectBudget = (config.arHardFloor50Protect && (state.statAcceptedCount - state.statRejectedCount) <= 1);
                        if (!isAccept &&
                            config.arGuardEnabled &&
                            config.arAntiStreakOfflineEnabled &&
                            (recentRejectEpochs.count >= 2 || nearARFloor || lowRejectBudget)) {
                            NSInteger streakSec = MAX(20, config.arAntiStreakPauseSec);
                            appendDaemonLog(@"[CẮT CHUỖI X] Đã hủy %lu đơn/3p (AR=%.1f%%) -> Tắt nhận chuyến nghỉ %lds tránh tụt dưới 50%%!",
                                            (unsigned long)recentRejectEpochs.count,
                                            state.arEffectivePct >= 0.0 ? state.arEffectivePct : 0.0,
                                            (long)streakSec);
                            BOOL interruptedByNewOrder = runOfflinePauseAndRestartCycle(&config, state, engine, scanner, NO, &inActiveTripSession, lastHandledOrderFingerprint, lastHandledOrderEpoch, streakSec, @"cắt chuỗi [X] giữ AR");
                            if (!interruptedByNewOrder) {
                                [recentRejectEpochs removeAllObjects];
                                if (pendingHandledSniffedOrderId.length > 0) {
                                    [[GSMOrderPayloadSniffer sharedSniffer] markOrderHandled:pendingHandledSniffedOrderId];
                                    pendingHandledSniffedOrderId = nil;
                                }
                            }
                            if (interruptedByNewOrder && consecutiveOfflineInterrupts < 8) {
                                consecutiveOfflineInterrupts++;
                                turboUntilEpoch = [[NSDate date] timeIntervalSince1970] + 6.5;
                                continue;
                            }
                            consecutiveOfflineInterrupts = 0;
                            continue;
                        }

                        NSInteger cdMs = isAccept ? 420 : MAX(600, config.cooldownMs - 380);
                        usleep((useconds_t)(cdMs * 1000));
                        continue;
                    }
                } else {
                    retryCount = 0;
                    bannerSwipeCountForPopup = 0;
                    lastSkippedPopupSignature = nil;
                    if (pendingHandledSniffedOrderId.length > 0) {
                        [[GSMOrderPayloadSniffer sharedSniffer] markOrderHandled:pendingHandledSniffedOrderId];
                        pendingHandledSniffedOrderId = nil;
                    }
                    if (lastHandledOrderFingerprint && (now - lastHandledOrderEpoch) > 0.55) {
                        // Card has cleanly left the screen -> reset fingerprint immediately!
                        lastHandledOrderFingerprint = nil;
                        lastHandledOrderEpoch       = 0.0;
                        lastHandledWasAccept        = NO;
                    }

                    if (ana.hasBlockingBottomSheet) {
                        inActiveTripSession = NO;
                        if (!config.dryRunMode) {
                            appendDaemonLog(@"[GỠ KẸT] Thấy bảng '0.0/8 Lái xe liên tục' che sảnh -> Tự đóng ngay!");
                            dismissBlockingLobbySheet(engine, config);
                            [engine invalidateAnalyzedBaseline];
                            notify_post(kNotifyStatsUpdated);
                            continue;
                        }
                    }
                }

                // Ambush 25ms strobe when kqueue detected a live ULID/order; Turbo 180ms right after transitions; normal scanIntervalMs otherwise
                NSInteger sleepMs = inAmbushMode
                    ? 25
                    : ((now < turboUntilEpoch || now < postTransitionUntilEpoch || engine.lastFrameLikelyHasOrderPopup)
                        ? MIN(180, MAX(140, config.scanIntervalMs))
                        : MAX(150, config.scanIntervalMs));
                waitInterruptibleMs(sleepMs);
                } @catch (NSException *ex) {
                    appendDaemonLog(@"[TỰ PHỤC HỒI] Bắt ngoại lệ %@ -> Tự làm mới và tiếp tục canh đơn!", ex.name ?: @"ObjC");
                    resetFrontmostAppMonitors();
                    [engine invalidateAnalyzedBaseline];
                    waitInterruptibleMs(250);
                }
            }
        }

        [[GSMOrderPayloadSniffer sharedSniffer] stopRealtimeKernelMonitor];
        [[StealthStatusPillHUD sharedHUD] hideImmediately];
        unlinkPidFileIfOwnedByMe(kDaemonPidPath);
        notify_cancel(reloadTok);
        notify_cancel(stopTok);
        notify_cancel(skipTok);
        notify_cancel(resetCntTok);
        notify_cancel(syncARTok);
        notify_cancel(diagTok);
        notify_cancel(mapRelayTok);
    }
    return 0;
}

int main(int argc, char *argv[]) {
    if (argc >= 2 && strcmp(argv[1], "--daemonize") == 0) {
        return runDaemonizeMain(argv[0]);
    }
    if (argc >= 2 && strcmp(argv[1], "--stop") == 0) {
        return runStopMain();
    }
    if (argc >= 2 && strcmp(argv[1], "--sync-gmaps-scheme") == 0) {
        return runSyncGmapsSchemeMain();
    }
    if (argc >= 2 && strcmp(argv[1], "--restore-gmaps") == 0) {
        @autoreleasepool {
            ensureSharedFilesPermissions();
            forceRestoreGoogleMapsIconNow();
            ensureSharedFilesPermissions();
        }
        return 0;
    }
    if (argc >= 3 && strcmp(argv[1], "--return-to-app") == 0) {
        return runReturnToAppMain(argv[2]);
    }
    if (argc >= 3 && strcmp(argv[1], "--kill-pid") == 0) {
        return runKillPidMain((pid_t)atoi(argv[2]));
    }
    if (argc >= 2 && strcmp(argv[1], "--worker") == 0) {
        return runWorkerMain();
    }
    return runWatchdogMain(argv[0]);
}
