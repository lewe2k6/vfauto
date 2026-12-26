#import "SecretConfigViewController.h"
#import "CoordinatePickerViewController.h"
#import "FullLogViewerViewController.h"
#import "TelegramLogRelay.h"
#import "SharedConfig.h"
#import "PureQRCode.h"
#import <notify.h>
#import <sys/stat.h>

@implementation SecretConfigViewController {
    FilterConfig *_cfg;
    UIScrollView *_scrollView;
    UIStackView *_stackView;

    // Card 0: Live Status, Map Relay Status, Pause Countdown & Counters
    UILabel *_daemonStatusLabel;
    UILabel *_phaseLabel;
    UILabel *_lastMapRelayLabel;
    UIButton *_skipPauseBtn;
    UILabel *_statsLabel;
    UISwitch *_swARAutoResetDaily;

    // Card 1: Core Switches & Green Food Min Price
    UISwitch *_swMaster;
    UISwitch *_swSmartCool;
    UISwitch *_swStatusPillHUD;
    UISwitch *_swAutoBike;
    UISwitch *_swFilterBike;
    UIStackView *_bikeFilterGroup;
    UISwitch *_swRejectAllBike;
    UILabel  *_lblMinBikePrice;
    UIView   *_bikePriceControlRow;
    UISwitch *_swFilterExp2HNormal;
    UIStackView *_exp2HNormalGroup;
    UISwitch *_swRejectAllExp2HNormal;
    UILabel  *_lblMinExp2HNormalPrice;
    UIView   *_exp2HNormalPriceRow;
    UISwitch *_swFilterExp2HShopee;
    UIStackView *_exp2HShopeeGroup;
    UISwitch *_swRejectAllExp2HShopee;
    UILabel  *_lblMinExp2HShopeePrice;
    UIView   *_exp2HShopeePriceRow;
    UISwitch *_swExp2HShopeeNightBlock;
    UIStackView *_exp2HShopeeNightRow;
    UILabel  *_lblExp2HShopeeNightWindow;
    UISwitch *_swExpressBlockLongChau;
    UISwitch *_swExpressCloserDropoff;
    UIStackView *_expressCloserGroup;
    UILabel  *_lblExpressCloserExempt;
    UISwitch *_swExpressCloserApplyGroup;
    UISwitch *_swRejectAllFood;
    UILabel  *_lblMinFoodPrice;
    UIView   *_priceControlRow;
    UISwitch *_swHaptic;
    UISwitch *_swDryRun;

    // Card 1B: Hanoi Food TTTM / Crowded Chain Blacklist & Distance (>3km) Filter
    UIStackView *_foodSmartFilterCardBody;
    UISwitch *_swBlockMall;
    UISwitch *_swBlockChains;
    UILabel  *_lblMaxMerchantOrders; UISlider *_slMaxMerchantOrders;
    UISwitch *_swAcceptLongDist;
    UILabel  *_lblMinFoodDistKm;     UISlider *_slMinFoodDistKm;
    UIView   *_distSliderWrap;

    // Card 1C: Acceptance-Rate (>50%) Guard — Smart Auto-Recovery (Type A) & Anti-Streak Offline
    UISwitch *_swARGuard;
    UIStackView *_arGuardBodyGroup;
    UILabel  *_lblAREnterPct;        UISlider *_slAREnterPct;
    UILabel  *_lblARExitPct;         UISlider *_slARExitPct;
    UILabel  *_lblARCritPct;         UISlider *_slARCritPct;
    UILabel  *_lblARMaxBikeKm;       UISlider *_slARMaxBikeKm;
    UISwitch *_swARAntiStreak;
    UILabel  *_lblARAntiStreakSec;   UISlider *_slARAntiStreakSec;
    UIView   *_arAntiStreakSliderWrap;
    UISwitch *_swARHardFloor50;

    // Card 2: 2-Min Pause & Kill/Relaunch Driver App
    UISwitch *_swPauseFood;
    UILabel  *_lblPauseSec;    UISlider *_slPauseSec;
    UISwitch *_swAutoKill;
    UILabel  *_lblRelaunchSec; UISlider *_slRelaunchSec;
    UILabel  *_lblDriverApp;

    // Card 3: Navigation Relay Bridge (iPhone 8 -> Second Phone)
    UILabel     *_lblGmapsStatus;
    UISwitch    *_swMapRelay;
    UISwitch    *_swMapReturn;
    UISwitch    *_swAutoPhoneBark;

    // Card 6: Full Daily Log & Rate-Limit-Safe Telegram Sync
    UISwitch           *_swTelegramLog;
    UIStackView        *_tgConfigGroup;
    UILabel            *_lblTelegramCreds;
    UISegmentedControl *_segTelegramMode;
    UISwitch           *_swTelegramAutoDailyFile;
    UIImageView *_qrImageView;
    UILabel     *_lblMapTopic;
    UILabel     *_lblBarkStatus;
    NSString    *_lastRenderedQRTopic;
    NSTimeInterval _lastGmapsCheckEpoch;
    BOOL         _cachedGmapsInstalled;
    BOOL         _gmapsCheckInFlight;

    // Card 4: 4 Coordinates Calibration
    UISegmentedControl *_segCoordMode;
    UIStackView *_autoCoordGroup;
    UIStackView *_manualCoordGroup;

    UILabel *_lblCloseRatio;   UISlider *_slCloseRatio;
    UILabel *_lblCloseOffX;    UISlider *_slCloseOffX;
    UILabel *_lblCloseOffY;    UISlider *_slCloseOffY;
    UILabel *_lblAcceptOffX;   UISlider *_slAcceptOffX;
    UILabel *_lblAcceptOffY;   UISlider *_slAcceptOffY;
    UILabel *_lblOnlineOffX;   UISlider *_slOnlineOffX;
    UILabel *_lblOnlineOffY;   UISlider *_slOnlineOffY;

    UILabel *_lblManCloseX;    UISlider *_slManCloseX;
    UILabel *_lblManCloseY;    UISlider *_slManCloseY;
    UILabel *_lblManAcceptX;   UISlider *_slManAcceptX;
    UILabel *_lblManAcceptY;   UISlider *_slManAcceptY;
    UILabel *_lblManOfflineX;  UISlider *_slManOfflineX;
    UILabel *_lblManOfflineY;  UISlider *_slManOfflineY;
    UILabel *_lblManOnlineX;   UISlider *_slManOnlineX;
    UILabel *_lblManOnlineY;   UISlider *_slManOnlineY;

    // Card 5: Timing & Humanizer + Live Log
    UILabel *_lblTapRetries;   UISlider *_slTapRetries;
    UILabel *_lblScanMs;       UISlider *_slScanMs;
    UILabel *_lblAccMinMs;     UISlider *_slAccMinMs;
    UILabel *_lblAccMaxMs;     UISlider *_slAccMaxMs;
    UILabel *_lblRejMinMs;     UISlider *_slRejMinMs;
    UILabel *_lblRejMaxMs;     UISlider *_slRejMaxMs;
    UILabel *_lblJitter;       UISlider *_slJitter;
    UILabel *_lblHoldMin;      UISlider *_slHoldMin;
    UILabel *_lblHoldMax;      UISlider *_slHoldMax;
    UILabel *_lblCooldown;     UISlider *_slCooldown;

    UITextView *_logTextView;
    NSTimer *_refreshTimer;
    NSTimer *_sliderSaveTimer;
    BOOL _hasPendingSliderSave;
    NSTimeInterval _lastAutoHealEpoch;
    int _statsNotifyToken;
    time_t _lastLogMtimeSec;
    long _lastLogMtimeNsec;
    off_t _lastLogFileSize;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    NSString *navTitleText = [NSString stringWithFormat:@"Tinh Chỉnh Lọc Đơn v%@", kCurrentDaemonVersion];
    self.title = navTitleText;
    UILabel *navTitleLbl = [[UILabel alloc] init];
    navTitleLbl.text = navTitleText;
    navTitleLbl.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightBold];
    navTitleLbl.textColor = [UIColor whiteColor];
    navTitleLbl.adjustsFontSizeToFitWidth = YES;
    navTitleLbl.minimumScaleFactor = 0.72;
    navTitleLbl.textAlignment = NSTextAlignmentCenter;
    self.navigationItem.titleView = navTitleLbl;
    self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.07 blue:0.09 alpha:1.0];

    UIBarButtonItem *fullLogItem = [[UIBarButtonItem alloc] initWithTitle:@"Nhật Ký"
                                                                    style:UIBarButtonItemStylePlain
                                                                   target:self
                                                                   action:@selector(openFullLogViewer)];
    fullLogItem.tintColor = [UIColor colorWithRed:0.25 green:0.90 blue:0.65 alpha:1.0];
    self.navigationItem.leftBarButtonItem = fullLogItem;

    UIBarButtonItem *closeItem = [[UIBarButtonItem alloc] initWithTitle:@"Đóng"
                                                                  style:UIBarButtonItemStyleDone
                                                                 target:self
                                                                 action:@selector(closePanel)];
    closeItem.tintColor = [UIColor systemTealColor];
    self.navigationItem.rightBarButtonItem = closeItem;

    upgradeSharedFilesProtectionNone();
    _cfg = [FilterConfig loadFromDisk];
    if (_cfg.masterEnabled) {
        _lastAutoHealEpoch = [[NSDate date] timeIntervalSince1970];
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            startFilterDaemonIfNeeded();
        });
    }

    [self buildScrollLayout];
    [self syncUIFromConfig];
    [self refreshStatusAndLogs];

    __weak typeof(self) weakSelf = self;
    if (_cfg.driverAppBundleID.length == 0 || _cfg.driverAppExecName.length == 0) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            InstalledAppInfo *det = autoDetectDriverApp();
            if (!det) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                BOOL changed = NO;
                if (strongSelf->_cfg.driverAppBundleID.length == 0 && det.bundleID.length > 0) {
                    strongSelf->_cfg.driverAppBundleID = det.bundleID;
                    changed = YES;
                }
                if (strongSelf->_cfg.driverAppExecName.length == 0 && det.executableName.length > 0) {
                    strongSelf->_cfg.driverAppExecName = det.executableName;
                    changed = YES;
                }
                if (det.displayName.length > 0 &&
                    (strongSelf->_cfg.driverAppDisplayName.length == 0 ||
                     [strongSelf->_cfg.driverAppDisplayName isEqualToString:@"Tự động dò Xanh SM"])) {
                    strongSelf->_cfg.driverAppDisplayName = det.displayName;
                    changed = YES;
                }
                if (changed) {
                    [strongSelf updateValueLabels];
                    [strongSelf->_cfg saveToDiskAndNotify:NO];
                }
            });
        });
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) {
            syncGoogleMapsSchemeInterceptionForConfig(strongSelf->_cfg);
        }
    });

    notify_register_dispatch(kNotifyStatsUpdated, &_statsNotifyToken, dispatch_get_main_queue(), ^(int token) {
        [weakSelf refreshStatusAndLogs];
    });

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAppDidEnterBackground)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(handleAppWillEnterForeground)
                                                 name:UIApplicationWillEnterForegroundNotification
                                               object:nil];

    [self startRefreshTimerIfNeeded];
}

- (void)startRefreshTimerIfNeeded {
    if (!_refreshTimer) {
        _refreshTimer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                         target:self
                                                       selector:@selector(refreshStatusAndLogs)
                                                       userInfo:nil
                                                        repeats:YES];
    }
}

- (void)stopRefreshTimer {
    if (_refreshTimer) {
        [_refreshTimer invalidate];
        _refreshTimer = nil;
    }
}

- (void)handleAppDidEnterBackground {
    if (_hasPendingSliderSave) {
        [_sliderSaveTimer invalidate];
        _sliderSaveTimer = nil;
        _hasPendingSliderSave = NO;
        [_cfg saveToDiskAndNotify:YES];
    }
    [self stopRefreshTimer];
}

- (void)handleAppWillEnterForeground {
    [self startRefreshTimerIfNeeded];
    [self refreshStatusAndLogs];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stopRefreshTimer];
    [_sliderSaveTimer invalidate];
    _sliderSaveTimer = nil;
    if (_statsNotifyToken != 0) {
        notify_cancel(_statsNotifyToken);
        _statsNotifyToken = 0;
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if (_hasPendingSliderSave) {
        [_sliderSaveTimer invalidate];
        _sliderSaveTimer = nil;
        _hasPendingSliderSave = NO;
        [_cfg saveToDiskAndNotify:YES];
    }
    if (self.isBeingDismissed || self.navigationController.isBeingDismissed) {
        [_refreshTimer invalidate];
        _refreshTimer = nil;
        if (_statsNotifyToken != 0) {
            notify_cancel(_statsNotifyToken);
            _statsNotifyToken = 0;
        }
    }
}

- (void)closePanel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - UI Helpers

- (UIView *)makeCardWithTitle:(NSString *)title addTo:(UIStackView *)parent outBody:(UIStackView * __strong *)outBody {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor colorWithRed:0.12 green:0.13 blue:0.16 alpha:1.0];
    card.layer.cornerRadius = 14;
    card.clipsToBounds = YES;
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *vStack = [[UIStackView alloc] init];
    vStack.axis = UILayoutConstraintAxisVertical;
    vStack.alignment = UIStackViewAlignmentFill;
    vStack.spacing = 12;
    vStack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:vStack];

    [NSLayoutConstraint activateConstraints:@[
        [vStack.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [vStack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [vStack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [vStack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12]
    ]];

    if (title.length > 0) {
        UILabel *hdr = [[UILabel alloc] init];
        hdr.text = title.uppercaseString;
        hdr.font = [UIFont systemFontOfSize:12 weight:UIFontWeightBold];
        hdr.textColor = [UIColor colorWithRed:0.0 green:0.78 blue:0.72 alpha:1.0];
        hdr.numberOfLines = 0;
        hdr.lineBreakMode = NSLineBreakByWordWrapping;
        [hdr setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [vStack addArrangedSubview:hdr];
    }

    [parent addArrangedSubview:card];
    if (outBody) *outBody = vStack;
    return card;
}

- (void)configureResponsiveLabel:(UILabel *)lbl {
    lbl.numberOfLines = 0;
    lbl.lineBreakMode = NSLineBreakByWordWrapping;
    [lbl setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
}

- (void)configureResponsiveButton:(UIButton *)b {
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.70;
    b.titleLabel.numberOfLines = 2;
    b.titleLabel.textAlignment = NSTextAlignmentCenter;
    b.titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
    b.contentEdgeInsets = UIEdgeInsetsMake(4, 6, 4, 6);
    b.clipsToBounds = YES;
    [b setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
}

- (UISwitch *)addSwitchRowTo:(UIStackView *)stack title:(NSString *)title subtitle:(NSString *)sub action:(SEL)sel {
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *txtStack = [[UIStackView alloc] init];
    txtStack.axis = UILayoutConstraintAxisVertical;
    txtStack.alignment = UIStackViewAlignmentFill;
    txtStack.spacing = 2;
    txtStack.translatesAutoresizingMaskIntoConstraints = NO;
    [txtStack setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

    UILabel *lbl = [[UILabel alloc] init];
    lbl.text = title;
    lbl.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    lbl.textColor = [UIColor whiteColor];
    [self configureResponsiveLabel:lbl];
    [txtStack addArrangedSubview:lbl];

    if (sub.length > 0) {
        UILabel *sLbl = [[UILabel alloc] init];
        sLbl.text = sub;
        sLbl.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
        sLbl.textColor = [UIColor colorWithWhite:0.65 alpha:1.0];
        [self configureResponsiveLabel:sLbl];
        [txtStack addArrangedSubview:sLbl];
    }

    UISwitch *sw = [[UISwitch alloc] init];
    sw.onTintColor = [UIColor colorWithRed:0.0 green:0.75 blue:0.68 alpha:1.0];
    sw.translatesAutoresizingMaskIntoConstraints = NO;
    [sw setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [sw setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [sw addTarget:self action:sel forControlEvents:UIControlEventValueChanged];

    [row addSubview:txtStack];
    [row addSubview:sw];

    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintGreaterThanOrEqualToConstant:36],
        [sw.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-2],
        [sw.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [sw.widthAnchor constraintEqualToConstant:51],
        [txtStack.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [txtStack.trailingAnchor constraintEqualToAnchor:sw.leadingAnchor constant:-10],
        [txtStack.topAnchor constraintEqualToAnchor:row.topAnchor constant:2],
        [txtStack.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-2]
    ]];

    [stack addArrangedSubview:row];
    return sw;
}

- (UISlider *)addSliderRowTo:(UIStackView *)stack
                         min:(float)minVal
                         max:(float)maxVal
                    outLabel:(UILabel * __strong *)outLbl
                      action:(SEL)sel {
    UIStackView *wrap = [[UIStackView alloc] init];
    wrap.axis = UILayoutConstraintAxisVertical;
    wrap.alignment = UIStackViewAlignmentFill;
    wrap.spacing = 4;

    UILabel *lbl = [[UILabel alloc] init];
    lbl.font = [UIFont monospacedDigitSystemFontOfSize:12.2 weight:UIFontWeightMedium];
    lbl.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];
    [self configureResponsiveLabel:lbl];
    [wrap addArrangedSubview:lbl];

    UISlider *sl = [[UISlider alloc] init];
    sl.minimumValue = minVal;
    sl.maximumValue = maxVal;
    sl.minimumTrackTintColor = [UIColor colorWithRed:0.0 green:0.75 blue:0.68 alpha:1.0];
    [sl setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [sl addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
    [wrap addArrangedSubview:sl];

    [stack addArrangedSubview:wrap];
    if (outLbl) *outLbl = lbl;
    return sl;
}

- (UIButton *)makeStepButton:(NSString *)title tag:(NSInteger)tag action:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightBold];
    b.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1.0];
    b.layer.cornerRadius = 8;
    b.tag = tag;
    [self configureResponsiveButton:b];
    [b.heightAnchor constraintGreaterThanOrEqualToConstant:38].active = YES;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)buildScrollLayout {
    _scrollView = [[UIScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.alwaysBounceHorizontal = NO;
    _scrollView.showsHorizontalScrollIndicator = NO;
    _scrollView.directionalLockEnabled = YES;
    [self.view addSubview:_scrollView];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor]
    ]];

    _stackView = [[UIStackView alloc] init];
    _stackView.axis = UILayoutConstraintAxisVertical;
    _stackView.alignment = UIStackViewAlignmentFill;
    _stackView.spacing = 14;
    _stackView.translatesAutoresizingMaskIntoConstraints = NO;
    [_scrollView addSubview:_stackView];

    UILayoutGuide *contentG = _scrollView.contentLayoutGuide;
    UILayoutGuide *frameG   = _scrollView.frameLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_stackView.topAnchor constraintEqualToAnchor:contentG.topAnchor constant:12],
        [_stackView.bottomAnchor constraintEqualToAnchor:contentG.bottomAnchor constant:-32],
        [_stackView.leadingAnchor constraintEqualToAnchor:contentG.leadingAnchor constant:10],
        [_stackView.trailingAnchor constraintEqualToAnchor:contentG.trailingAnchor constant:-10],
        [_stackView.widthAnchor constraintEqualToAnchor:frameG.widthAnchor constant:-20]
    ]];

    // --- CARD 0: LIVE STATUS, MAP RELAY & COUNTDOWN ---
    UIStackView *statBody = nil;
    [self makeCardWithTitle:@"Trạng Thái Trực Tiếp & Cầu Nối Map" addTo:_stackView outBody:&statBody];

    _daemonStatusLabel = [[UILabel alloc] init];
    _daemonStatusLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightBold];
    [self configureResponsiveLabel:_daemonStatusLabel];
    [statBody addArrangedSubview:_daemonStatusLabel];

    _phaseLabel = [[UILabel alloc] init];
    _phaseLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightSemibold];
    _phaseLabel.textColor = [UIColor systemYellowColor];
    [self configureResponsiveLabel:_phaseLabel];
    [statBody addArrangedSubview:_phaseLabel];

    _skipPauseBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [_skipPauseBtn setTitle:@"Bỏ Qua Đếm Ngược Nghỉ — Bật Lại Ngay!" forState:UIControlStateNormal];
    [_skipPauseBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    _skipPauseBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
    _skipPauseBtn.backgroundColor = [UIColor systemOrangeColor];
    _skipPauseBtn.layer.cornerRadius = 8;
    [self configureResponsiveButton:_skipPauseBtn];
    [_skipPauseBtn.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    _skipPauseBtn.hidden = YES;
    [_skipPauseBtn addTarget:self action:@selector(skipPauseTapped) forControlEvents:UIControlEventTouchUpInside];
    [statBody addArrangedSubview:_skipPauseBtn];

    _lastMapRelayLabel = [[UILabel alloc] init];
    _lastMapRelayLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.8 weight:UIFontWeightMedium];
    _lastMapRelayLabel.textColor = [UIColor colorWithRed:0.35 green:0.92 blue:0.86 alpha:1.0];
    [self configureResponsiveLabel:_lastMapRelayLabel];
    [statBody addArrangedSubview:_lastMapRelayLabel];

    UIStackView *statRow = [[UIStackView alloc] init];
    statRow.axis = UILayoutConstraintAxisHorizontal;
    statRow.alignment = UIStackViewAlignmentCenter;
    statRow.spacing = 8;

    _statsLabel = [[UILabel alloc] init];
    _statsLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.2 weight:UIFontWeightMedium];
    _statsLabel.textColor = [UIColor colorWithWhite:0.88 alpha:1.0];
    [self configureResponsiveLabel:_statsLabel];
    [statRow addArrangedSubview:_statsLabel];

    UIButton *syncARBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [syncARBtn setTitle:@"Khớp AR" forState:UIControlStateNormal];
    [syncARBtn setTitleColor:[UIColor systemTealColor] forState:UIControlStateNormal];
    syncARBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    [syncARBtn setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [syncARBtn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [syncARBtn addTarget:self action:@selector(promptSyncARCountsTapped) forControlEvents:UIControlEventTouchUpInside];
    [statRow addArrangedSubview:syncARBtn];

    UIButton *resetStatBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [resetStatBtn setTitle:@"Reset" forState:UIControlStateNormal];
    [resetStatBtn setTitleColor:[UIColor systemOrangeColor] forState:UIControlStateNormal];
    resetStatBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    [resetStatBtn setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [resetStatBtn setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [resetStatBtn addTarget:self action:@selector(resetStatsTapped) forControlEvents:UIControlEventTouchUpInside];
    [statRow addArrangedSubview:resetStatBtn];
    [statBody addArrangedSubview:statRow];

    _swARAutoResetDaily = [self addSwitchRowTo:statBody
                                         title:@"Tự reset về 0/0 khi qua 00:00 mỗi ngày (giờ VN)"
                                      subtitle:@"Tự chốt tổng kết ngày cũ & đưa Nhận/Hủy về 0/0 lúc 00:00 giờ Việt Nam (chạy độc lập ngay cả khi tắt AR Guard, khóa màn hay tắt Master)"
                                        action:@selector(generalControlChanged)];

    UIStackView *actionRow = [[UIStackView alloc] init];
    actionRow.axis = UILayoutConstraintAxisHorizontal;
    actionRow.distribution = UIStackViewDistributionFillEqually;
    actionRow.spacing = 8;

    UIButton *diagBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [diagBtn setTitle:@"Test Quét Màn (4s)" forState:UIControlStateNormal];
    [diagBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    diagBtn.titleLabel.font = [UIFont systemFontOfSize:12.8 weight:UIFontWeightBold];
    diagBtn.backgroundColor = [UIColor colorWithRed:0.16 green:0.45 blue:0.82 alpha:1.0];
    diagBtn.layer.cornerRadius = 8;
    [self configureResponsiveButton:diagBtn];
    [diagBtn.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    [diagBtn addTarget:self action:@selector(diagCaptureTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *restartDaemonBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [restartDaemonBtn setTitle:@"Làm Mới Lõi Ngầm" forState:UIControlStateNormal];
    [restartDaemonBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    restartDaemonBtn.titleLabel.font = [UIFont systemFontOfSize:12.8 weight:UIFontWeightBold];
    restartDaemonBtn.backgroundColor = [UIColor colorWithRed:0.0 green:0.58 blue:0.50 alpha:1.0];
    restartDaemonBtn.layer.cornerRadius = 8;
    [self configureResponsiveButton:restartDaemonBtn];
    [restartDaemonBtn.heightAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
    [restartDaemonBtn addTarget:self action:@selector(forceRestartDaemonTapped) forControlEvents:UIControlEventTouchUpInside];

    [actionRow addArrangedSubview:diagBtn];
    [actionRow addArrangedSubview:restartDaemonBtn];
    [statBody addArrangedSubview:actionRow];

    // --- CARD 1: FILTER & GREEN FOOD MIN PRICE ---
    UIStackView *sec1 = nil;
    [self makeCardWithTitle:@"1. Lọc Đơn, Hạ Nhiệt & Ngưỡng Giá Food" addTo:_stackView outBody:&sec1];

    _swMaster = [self addSwitchRowTo:sec1
                               title:@"Chạy Lõi Auto Bất Tử (Master)"
                            subtitle:@"Watchdog 2 tầng tự hồi sinh ngầm 24/7 trên iPhone 8 2GB"
                              action:@selector(masterSwitchChanged:)];

    _swSmartCool = [self addSwitchRowTo:sec1
                                  title:@"Chế độ Siêu Mát (Smart-Sleep Hạ Nhiệt)"
                               subtitle:@"Ngắt 100% quét khi đang mở Google Maps/khóa máy & chống gọi AI thừa"
                                 action:@selector(generalControlChanged)];

    _swStatusPillHUD = [self addSwitchRowTo:sec1
                                      title:@"Viên thuốc trạng thái ở mép đỉnh (Chỉ nhìn, 0% chạm)"
                                   subtitle:@"Hiện trạng thái Canh đơn, Nghỉ Food & kết quả Đớp/Hủy ở khe trống thanh pin (xuyên thấu cảm ứng 100%)"
                                     action:@selector(generalControlChanged)];

    _swAutoBike = [self addSwitchRowTo:sec1
                                 title:@"Tự động [Nhận] Bike, Express, Express 2H..."
                              subtitle:@"Đớp trọn mọi đơn chở khách & giao hàng (chỉ lọc riêng Green Food, Không chở người & ghi chú cấm Express)"
                                action:@selector(generalControlChanged)];

    _swFilterBike = [self addSwitchRowTo:sec1
                                   title:@"Không chở người (Lọc giá đơn Bike)"
                                subtitle:@"Bật để ưu tiên đơn chở hàng: Bike thấp hơn ngưỡng giá sẽ tự bấm [X] (KHÔNG nghỉ 2p), Express vẫn nhận mọi giá"
                                  action:@selector(generalControlChanged)];

    UIStackView *bikeGroup = [[UIStackView alloc] init];
    bikeGroup.axis = UILayoutConstraintAxisVertical;
    bikeGroup.alignment = UIStackViewAlignmentFill;
    bikeGroup.spacing = 10;
    bikeGroup.layoutMargins = UIEdgeInsetsMake(10, 10, 10, 10);
    bikeGroup.layoutMarginsRelativeArrangement = YES;
    bikeGroup.backgroundColor = [UIColor colorWithRed:0.16 green:0.17 blue:0.22 alpha:1.0];
    bikeGroup.layer.cornerRadius = 10;
    bikeGroup.clipsToBounds = YES;

    _swRejectAllBike = [self addSwitchRowTo:bikeGroup
                                      title:@"Hủy sạch 100% đơn Bike (Mọi giá)"
                                   subtitle:@"Từ chối toàn bộ đơn chở người kể cả giá cao; tắt để nhận đơn Bike từ mức giá bên dưới"
                                     action:@selector(generalControlChanged)];

    UIStackView *bikePriceWrap = [[UIStackView alloc] init];
    bikePriceWrap.axis = UILayoutConstraintAxisVertical;
    bikePriceWrap.alignment = UIStackViewAlignmentFill;
    bikePriceWrap.spacing = 8;

    _lblMinBikePrice = [[UILabel alloc] init];
    _lblMinBikePrice.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightBold];
    _lblMinBikePrice.textColor = [UIColor systemTealColor];
    [self configureResponsiveLabel:_lblMinBikePrice];
    _lblMinBikePrice.userInteractionEnabled = YES;
    [_lblMinBikePrice addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(promptExactBikePrice)]];
    [bikePriceWrap addArrangedSubview:_lblMinBikePrice];

    UIStackView *bikeBtnRow = [[UIStackView alloc] init];
    bikeBtnRow.axis = UILayoutConstraintAxisHorizontal;
    bikeBtnRow.distribution = UIStackViewDistributionFillEqually;
    bikeBtnRow.spacing = 6;
    [bikeBtnRow addArrangedSubview:[self makeStepButton:@"-5k" tag:-5000 action:@selector(stepBikePrice:)]];
    [bikeBtnRow addArrangedSubview:[self makeStepButton:@"-1k" tag:-1000 action:@selector(stepBikePrice:)]];
    [bikeBtnRow addArrangedSubview:[self makeStepButton:@"+1k" tag:1000  action:@selector(stepBikePrice:)]];
    [bikeBtnRow addArrangedSubview:[self makeStepButton:@"+5k" tag:5000  action:@selector(stepBikePrice:)]];
    [bikeBtnRow addArrangedSubview:[self makeStepButton:@"Nhập" tag:0    action:@selector(promptExactBikePrice)]];
    [bikePriceWrap addArrangedSubview:bikeBtnRow];

    _bikePriceControlRow = bikePriceWrap;
    [bikeGroup addArrangedSubview:bikePriceWrap];
    _bikeFilterGroup = bikeGroup;
    [sec1 addArrangedSubview:bikeGroup];

    // --- 1B-1: Express 2H Filter (Normal Customers) ---
    _swFilterExp2HNormal = [self addSwitchRowTo:sec1
                                          title:@"Lọc Express 2H (Người đặt bình thường)"
                                       subtitle:@"Chỉ tác động Express 2H khách thường (KHÔNG gồm đơn Shopee seller/buyer và KHÔNG ảnh hưởng Express Siêu tốc)"
                                         action:@selector(generalControlChanged)];

    UIStackView *exp2HNormGrp = [[UIStackView alloc] init];
    exp2HNormGrp.axis = UILayoutConstraintAxisVertical;
    exp2HNormGrp.alignment = UIStackViewAlignmentFill;
    exp2HNormGrp.spacing = 10;
    exp2HNormGrp.layoutMargins = UIEdgeInsetsMake(10, 10, 10, 10);
    exp2HNormGrp.layoutMarginsRelativeArrangement = YES;
    exp2HNormGrp.backgroundColor = [UIColor colorWithRed:0.14 green:0.18 blue:0.23 alpha:1.0];
    exp2HNormGrp.layer.cornerRadius = 10;
    exp2HNormGrp.clipsToBounds = YES;

    _swRejectAllExp2HNormal = [self addSwitchRowTo:exp2HNormGrp
                                             title:@"Hủy sạch 100% Express 2H thường (Mọi giá)"
                                          subtitle:@"Chặn cứng mọi Express 2H khách thường (KHÔNG tự nhận khi AR Guard cứu; sát Vách 50% sẽ DỪNG tự chọn)"
                                            action:@selector(generalControlChanged)];

    UIStackView *exp2HNormPriceWrap = [[UIStackView alloc] init];
    exp2HNormPriceWrap.axis = UILayoutConstraintAxisVertical;
    exp2HNormPriceWrap.alignment = UIStackViewAlignmentFill;
    exp2HNormPriceWrap.spacing = 8;

    _lblMinExp2HNormalPrice = [[UILabel alloc] init];
    _lblMinExp2HNormalPrice.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightBold];
    _lblMinExp2HNormalPrice.textColor = [UIColor colorWithRed:0.35 green:0.82 blue:1.0 alpha:1.0];
    [self configureResponsiveLabel:_lblMinExp2HNormalPrice];
    _lblMinExp2HNormalPrice.userInteractionEnabled = YES;
    [_lblMinExp2HNormalPrice addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(promptExactExp2HNormalPrice)]];
    [exp2HNormPriceWrap addArrangedSubview:_lblMinExp2HNormalPrice];

    UIStackView *exp2HNormBtnRow = [[UIStackView alloc] init];
    exp2HNormBtnRow.axis = UILayoutConstraintAxisHorizontal;
    exp2HNormBtnRow.distribution = UIStackViewDistributionFillEqually;
    exp2HNormBtnRow.spacing = 6;
    [exp2HNormBtnRow addArrangedSubview:[self makeStepButton:@"-5k" tag:-5000 action:@selector(stepExp2HNormalPrice:)]];
    [exp2HNormBtnRow addArrangedSubview:[self makeStepButton:@"-1k" tag:-1000 action:@selector(stepExp2HNormalPrice:)]];
    [exp2HNormBtnRow addArrangedSubview:[self makeStepButton:@"+1k" tag:1000  action:@selector(stepExp2HNormalPrice:)]];
    [exp2HNormBtnRow addArrangedSubview:[self makeStepButton:@"+5k" tag:5000  action:@selector(stepExp2HNormalPrice:)]];
    [exp2HNormBtnRow addArrangedSubview:[self makeStepButton:@"Nhập" tag:0    action:@selector(promptExactExp2HNormalPrice)]];
    [exp2HNormPriceWrap addArrangedSubview:exp2HNormBtnRow];

    _exp2HNormalPriceRow = exp2HNormPriceWrap;
    [exp2HNormGrp addArrangedSubview:exp2HNormPriceWrap];
    _exp2HNormalGroup = exp2HNormGrp;
    [sec1 addArrangedSubview:exp2HNormGrp];

    // --- 1B-2: Express 2H Filter (Shopee Seller / Shopee Buyer) ---
    _swFilterExp2HShopee = [self addSwitchRowTo:sec1
                                          title:@"Lọc Express 2H Shopee (Shopee seller / buyer)"
                                       subtitle:@"Chỉ lọc Express 2H có tên người gửi 'Shopee seller', người nhận 'Shopee buyer' hoặc UUID Shopee (rất hữu ích lúc tối shop đóng cửa)"
                                         action:@selector(generalControlChanged)];

    UIStackView *exp2HShpGrp = [[UIStackView alloc] init];
    exp2HShpGrp.axis = UILayoutConstraintAxisVertical;
    exp2HShpGrp.alignment = UIStackViewAlignmentFill;
    exp2HShpGrp.spacing = 10;
    exp2HShpGrp.layoutMargins = UIEdgeInsetsMake(10, 10, 10, 10);
    exp2HShpGrp.layoutMarginsRelativeArrangement = YES;
    exp2HShpGrp.backgroundColor = [UIColor colorWithRed:0.22 green:0.15 blue:0.14 alpha:1.0];
    exp2HShpGrp.layer.cornerRadius = 10;
    exp2HShpGrp.clipsToBounds = YES;

    _swRejectAllExp2HShopee = [self addSwitchRowTo:exp2HShpGrp
                                             title:@"Hủy sạch 100% Express 2H Shopee (Mọi giá)"
                                          subtitle:@"Chặn cứng mọi đơn Shopee 2H (KHÔNG để AR Guard tự nhận shop đóng cửa; sát Vách 50% chỉ DỪNG tay tự chọn)"
                                            action:@selector(generalControlChanged)];

    UIStackView *exp2HShpPriceWrap = [[UIStackView alloc] init];
    exp2HShpPriceWrap.axis = UILayoutConstraintAxisVertical;
    exp2HShpPriceWrap.alignment = UIStackViewAlignmentFill;
    exp2HShpPriceWrap.spacing = 8;

    _lblMinExp2HShopeePrice = [[UILabel alloc] init];
    _lblMinExp2HShopeePrice.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightBold];
    _lblMinExp2HShopeePrice.textColor = [UIColor systemOrangeColor];
    [self configureResponsiveLabel:_lblMinExp2HShopeePrice];
    _lblMinExp2HShopeePrice.userInteractionEnabled = YES;
    [_lblMinExp2HShopeePrice addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(promptExactExp2HShopeePrice)]];
    [exp2HShpPriceWrap addArrangedSubview:_lblMinExp2HShopeePrice];

    UIStackView *exp2HShpBtnRow = [[UIStackView alloc] init];
    exp2HShpBtnRow.axis = UILayoutConstraintAxisHorizontal;
    exp2HShpBtnRow.distribution = UIStackViewDistributionFillEqually;
    exp2HShpBtnRow.spacing = 6;
    [exp2HShpBtnRow addArrangedSubview:[self makeStepButton:@"-5k" tag:-5000 action:@selector(stepExp2HShopeePrice:)]];
    [exp2HShpBtnRow addArrangedSubview:[self makeStepButton:@"-1k" tag:-1000 action:@selector(stepExp2HShopeePrice:)]];
    [exp2HShpBtnRow addArrangedSubview:[self makeStepButton:@"+1k" tag:1000  action:@selector(stepExp2HShopeePrice:)]];
    [exp2HShpBtnRow addArrangedSubview:[self makeStepButton:@"+5k" tag:5000  action:@selector(stepExp2HShopeePrice:)]];
    [exp2HShpBtnRow addArrangedSubview:[self makeStepButton:@"Nhập" tag:0    action:@selector(promptExactExp2HShopeePrice)]];
    [exp2HShpPriceWrap addArrangedSubview:exp2HShpBtnRow];

    _exp2HShopeePriceRow = exp2HShpPriceWrap;
    [exp2HShpGrp addArrangedSubview:exp2HShpPriceWrap];

    _swExp2HShopeeNightBlock = [self addSwitchRowTo:exp2HShpGrp
                                              title:@"Tự động Hủy sạch 100% Shopee 2H buổi tối"
                                           subtitle:@"Bật để tự động chặn cứng 100% Shopee 2H trong khung giờ tối (shop đóng cửa), ban ngày tự trở về lọc theo mức tiền trên"
                                             action:@selector(generalControlChanged)];

    UIStackView *nightWrap = [[UIStackView alloc] init];
    nightWrap.axis = UILayoutConstraintAxisVertical;
    nightWrap.alignment = UIStackViewAlignmentFill;
    nightWrap.spacing = 8;

    _lblExp2HShopeeNightWindow = [[UILabel alloc] init];
    _lblExp2HShopeeNightWindow.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightBold];
    _lblExp2HShopeeNightWindow.textColor = [UIColor colorWithRed:1.0 green:0.78 blue:0.35 alpha:1.0];
    [self configureResponsiveLabel:_lblExp2HShopeeNightWindow];
    [nightWrap addArrangedSubview:_lblExp2HShopeeNightWindow];

    UIStackView *nightBtnRow = [[UIStackView alloc] init];
    nightBtnRow.axis = UILayoutConstraintAxisHorizontal;
    nightBtnRow.distribution = UIStackViewDistributionFillEqually;
    nightBtnRow.spacing = 6;
    [nightBtnRow addArrangedSubview:[self makeStepButton:@"Mở -30p" tag:-30 action:@selector(stepExp2HShopeeNightStart:)]];
    [nightBtnRow addArrangedSubview:[self makeStepButton:@"Mở +30p" tag:30  action:@selector(stepExp2HShopeeNightStart:)]];
    [nightBtnRow addArrangedSubview:[self makeStepButton:@"Tắt -30p" tag:-30 action:@selector(stepExp2HShopeeNightEnd:)]];
    [nightBtnRow addArrangedSubview:[self makeStepButton:@"Tắt +30p" tag:30  action:@selector(stepExp2HShopeeNightEnd:)]];
    [nightWrap addArrangedSubview:nightBtnRow];

    _exp2HShopeeNightRow = nightWrap;
    [exp2HShpGrp addArrangedSubview:nightWrap];

    _exp2HShopeeGroup = exp2HShpGrp;
    [sec1 addArrangedSubview:exp2HShpGrp];

    _swExpressBlockLongChau = [self addSwitchRowTo:sec1
                                             title:@"Từ chối đơn Gửi Hàng có ghi chú Long Châu"
                                          subtitle:@"Tự bấm [X] khi ghi chú (address_note) chứa cụm 'TX đến Nhà Thuốc Long Châu' (không quét tên điểm nhận/gửi, không nghỉ 2p)"
                                            action:@selector(generalControlChanged)];

    UIButton *editExpNoteBtn = [self makeStepButton:@"Sửa Cụm Ghi Chú Cấm Đơn Gửi Hàng (Express)" tag:3 action:@selector(openKeywordEditorTapped:)];
    editExpNoteBtn.backgroundColor = [UIColor colorWithRed:0.55 green:0.22 blue:0.26 alpha:1.0];
    [sec1 addArrangedSubview:editExpNoteBtn];

    _swExpressCloserDropoff = [self addSwitchRowTo:sec1
                                             title:@"Từ chối Express nếu Giao gần hơn Nhận"
                                          subtitle:@"Tự bấm [X] khi quãng đường giao tính cước ngắn hơn quãng đường chạy không đi đón/nhận hàng (tự nới khi AR Guard cứu tỉ lệ)"
                                            action:@selector(generalControlChanged)];

    UIStackView *expCloserGrp = [[UIStackView alloc] init];
    expCloserGrp.axis = UILayoutConstraintAxisVertical;
    expCloserGrp.alignment = UIStackViewAlignmentFill;
    expCloserGrp.spacing = 10;
    expCloserGrp.layoutMargins = UIEdgeInsetsMake(10, 10, 10, 10);
    expCloserGrp.layoutMarginsRelativeArrangement = YES;
    expCloserGrp.backgroundColor = [UIColor colorWithRed:0.16 green:0.17 blue:0.22 alpha:1.0];
    expCloserGrp.layer.cornerRadius = 10;
    expCloserGrp.clipsToBounds = YES;

    _lblExpressCloserExempt = [[UILabel alloc] init];
    _lblExpressCloserExempt.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightBold];
    _lblExpressCloserExempt.textColor = [UIColor systemOrangeColor];
    [self configureResponsiveLabel:_lblExpressCloserExempt];
    _lblExpressCloserExempt.userInteractionEnabled = YES;
    [_lblExpressCloserExempt addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(promptExactExpressExemptPrice)]];
    [expCloserGrp addArrangedSubview:_lblExpressCloserExempt];

    UIStackView *expExBtnRow = [[UIStackView alloc] init];
    expExBtnRow.axis = UILayoutConstraintAxisHorizontal;
    expExBtnRow.distribution = UIStackViewDistributionFillEqually;
    expExBtnRow.spacing = 6;
    [expExBtnRow addArrangedSubview:[self makeStepButton:@"-10k" tag:-10000 action:@selector(stepExpressExemptPrice:)]];
    [expExBtnRow addArrangedSubview:[self makeStepButton:@"+10k" tag:10000  action:@selector(stepExpressExemptPrice:)]];
    [expExBtnRow addArrangedSubview:[self makeStepButton:@"0đ"   tag:-999999 action:@selector(stepExpressExemptPrice:)]];
    [expExBtnRow addArrangedSubview:[self makeStepButton:@"Nhập" tag:0      action:@selector(promptExactExpressExemptPrice)]];
    [expCloserGrp addArrangedSubview:expExBtnRow];

    _swExpressCloserApplyGroup = [self addSwitchRowTo:expCloserGrp
                                                title:@"Áp dụng cả cho Express 2H / Đơn ghép"
                                             subtitle:@"Tắt (mặc định) để bảo vệ Combo Express 2H Shopee nhiều điểm giao; bật nếu muốn lọc cả đơn ghép"
                                               action:@selector(generalControlChanged)];

    _expressCloserGroup = expCloserGrp;
    [sec1 addArrangedSubview:expCloserGrp];

    _swRejectAllFood = [self addSwitchRowTo:sec1
                                      title:@"Hủy sạch 100% Green Food (Mọi giá)"
                                   subtitle:@"Tắt mục này để nhận đơn Food từ mức giá bên dưới"
                                     action:@selector(generalControlChanged)];

    UIStackView *priceWrap = [[UIStackView alloc] init];
    priceWrap.axis = UILayoutConstraintAxisVertical;
    priceWrap.alignment = UIStackViewAlignmentFill;
    priceWrap.spacing = 8;

    _lblMinFoodPrice = [[UILabel alloc] init];
    _lblMinFoodPrice.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightBold];
    _lblMinFoodPrice.textColor = [UIColor systemGreenColor];
    [self configureResponsiveLabel:_lblMinFoodPrice];
    _lblMinFoodPrice.userInteractionEnabled = YES;
    [_lblMinFoodPrice addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(promptExactFoodPrice)]];
    [priceWrap addArrangedSubview:_lblMinFoodPrice];

    UIStackView *btnRow = [[UIStackView alloc] init];
    btnRow.axis = UILayoutConstraintAxisHorizontal;
    btnRow.distribution = UIStackViewDistributionFillEqually;
    btnRow.spacing = 6;
    [btnRow addArrangedSubview:[self makeStepButton:@"-5k" tag:-5000 action:@selector(stepFoodPrice:)]];
    [btnRow addArrangedSubview:[self makeStepButton:@"-1k" tag:-1000 action:@selector(stepFoodPrice:)]];
    [btnRow addArrangedSubview:[self makeStepButton:@"+1k" tag:1000  action:@selector(stepFoodPrice:)]];
    [btnRow addArrangedSubview:[self makeStepButton:@"+5k" tag:5000  action:@selector(stepFoodPrice:)]];
    [btnRow addArrangedSubview:[self makeStepButton:@"Nhập" tag:0    action:@selector(promptExactFoodPrice)]];
    [priceWrap addArrangedSubview:btnRow];

    _priceControlRow = priceWrap;
    [sec1 addArrangedSubview:priceWrap];

    _swHaptic = [self addSwitchRowTo:sec1
                               title:@"Báo rung Haptic"
                            subtitle:@"Rung 1 nhịp khi hủy/bắn Map, rung 2 nhịp khi Nhận"
                              action:@selector(generalControlChanged)];

    _swDryRun = [self addSwitchRowTo:sec1
                               title:@"Chế độ Chạy Thử (Dry-Run)"
                            subtitle:@"Chỉ đọc chữ + ghi Log, KHÔNG chạm thật"
                              action:@selector(generalControlChanged)];

    // --- CARD 1B: HANOI GREEN FOOD TTTM/CHAIN BLACKLIST & >3KM DISTANCE ---
    UIStackView *sec1B = nil;
    [self makeCardWithTitle:@"1B. Chặn TTTM/Quán Đông 3 Sàn & Đo Km Food (>3km)" addTo:_stackView outBody:&sec1B];
    _foodSmartFilterCardBody = sec1B;

    _swBlockMall = [self addSwitchRowTo:sec1B
                                  title:@"Chặn cứng TTTM, Tầng Hầm & Gian Hàng"
                               subtitle:@"Điểm nhận trúng TTTM / Hầm B1-B2 / Kiosk (DB 74.496 quán Xanh-Shopee-Grab + Từ khóa, tự miễn trừ 'Đối diện/Cạnh') -> Bấm [X] 100%"
                                 action:@selector(generalControlChanged)];

    _swBlockChains = [self addSwitchRowTo:sec1B
                                    title:@"Chặn cứng Chuỗi Quán Đông Chờ Lâu"
                                 subtitle:@"Phê La, Chú Long, Katinat, Phúc Long, Lotteria, KFC, Pizza Home, Kaoya, Yu Tang, Cơm Sườn Đào Duy Từ... -> Bấm [X] 100%"
                                   action:@selector(generalControlChanged)];

    _slMaxMerchantOrders = [self addSliderRowTo:sec1B min:0.0f max:20000.0f outLabel:&_lblMaxMerchantOrders action:@selector(sliderChanged)];

    UIStackView *kwBtnRow = [[UIStackView alloc] init];
    kwBtnRow.axis = UILayoutConstraintAxisHorizontal;
    kwBtnRow.distribution = UIStackViewDistributionFillEqually;
    kwBtnRow.spacing = 8;

    UIButton *editMallKwBtn = [self makeStepButton:@"Sửa Từ Khóa TTTM" tag:1 action:@selector(openKeywordEditorTapped:)];
    editMallKwBtn.backgroundColor = [UIColor colorWithRed:0.18 green:0.32 blue:0.52 alpha:1.0];
    UIButton *editChainKwBtn = [self makeStepButton:@"Sửa Quán Đông" tag:2 action:@selector(openKeywordEditorTapped:)];
    editChainKwBtn.backgroundColor = [UIColor colorWithRed:0.42 green:0.24 blue:0.46 alpha:1.0];
    [kwBtnRow addArrangedSubview:editMallKwBtn];
    [kwBtnRow addArrangedSubview:editChainKwBtn];
    [sec1B addArrangedSubview:kwBtnRow];

    _swAcceptLongDist = [self addSwitchRowTo:sec1B
                                       title:@"Quán Sạch: Nhận Cả Khi Đường Giao > Km"
                                    subtitle:@"Thỏa Một Trong Hai: Giá >= Mức tối thiểu HOẶC Quãng đường Điểm nhận -> Điểm giao > ngưỡng km bên dưới"
                                      action:@selector(generalControlChanged)];

    _slMinFoodDistKm = [self addSliderRowTo:sec1B min:1.0f max:10.0f outLabel:&_lblMinFoodDistKm action:@selector(sliderChanged)];
    _distSliderWrap  = _slMinFoodDistKm.superview;

    // --- CARD 1C: ACCEPTANCE-RATE GUARD (>50% AR PROTECTION — TYPE A AUTO RECOVERY) ---
    UIStackView *sec1C = nil;
    [self makeCardWithTitle:@"1C. Bảo Vệ Tỉ Lệ Nhận > 50% (AR Guard — Kiểu A)" addTo:_stackView outBody:&sec1C];

    _swARGuard = [self addSwitchRowTo:sec1C
                                title:@"Tự động Cứu Tỉ Lệ Nhận > 50% (Kiểu A)"
                             subtitle:@"Khi tỉ lệ nhận tụt gần 50%, tự nới đơn Bike ngắn trước rồi tới Food quán sạch để kéo AR lên; VẪN KHÓA CỨNG TTTM / Hầm / Chuỗi đông / Long Châu!"
                               action:@selector(generalControlChanged)];

    UIStackView *arBody = [[UIStackView alloc] init];
    arBody.axis = UILayoutConstraintAxisVertical;
    arBody.alignment = UIStackViewAlignmentFill;
    arBody.spacing = 10;
    _arGuardBodyGroup = arBody;
    [sec1C addArrangedSubview:arBody];

    _slAREnterPct   = [self addSliderRowTo:arBody min:50.0f max:75.0f outLabel:&_lblAREnterPct action:@selector(sliderChanged)];
    _slARExitPct    = [self addSliderRowTo:arBody min:54.0f max:85.0f outLabel:&_lblARExitPct action:@selector(sliderChanged)];
    _slARCritPct    = [self addSliderRowTo:arBody min:48.0f max:65.0f outLabel:&_lblARCritPct action:@selector(sliderChanged)];
    _slARMaxBikeKm  = [self addSliderRowTo:arBody min:0.0f  max:15.0f outLabel:&_lblARMaxBikeKm action:@selector(sliderChanged)];

    _swARAntiStreak = [self addSwitchRowTo:arBody
                                     title:@"Cắt chuỗi [X] tự Offline nghỉ ngắn (Bike + Food)"
                                  subtitle:@"Tự tắt nhận chuyến nghỉ ngắn nếu bấm [X] >= 2 đơn/3p hoặc vừa [X] lúc AR sát ngưỡng an toàn để tránh bị xả đơn tụt dưới 50%"
                                    action:@selector(generalControlChanged)];

    _slARAntiStreakSec      = [self addSliderRowTo:arBody min:30.0f max:240.0f outLabel:&_lblARAntiStreakSec action:@selector(sliderChanged)];
    _arAntiStreakSliderWrap = _slARAntiStreakSec.superview;

    _swARHardFloor50 = [self addSwitchRowTo:arBody
                                      title:@"Khóa Vách Đá 50% (Chống khóa Tự động nhận)"
                                   subtitle:@"Không bao giờ tự bấm [X] nếu sẽ tụt AR < 50%: đơn mềm tự nhận giữ tỉ lệ, đơn TTTM/Chuỗi/Long Châu dừng [X] + rung báo bạn tự chọn"
                                     action:@selector(generalControlChanged)];

    // --- CARD 2: 2-MINUTE PAUSE & KILL/RELAUNCH DRIVER APP ---
    UIStackView *sec2 = nil;
    [self makeCardWithTitle:@"2. Nghỉ 2 Phút & Kill App Sau Khi [X] Food" addTo:_stackView outBody:&sec2];

    _swPauseFood = [self addSwitchRowTo:sec2
                                  title:@"Tắt nhận chuyến sau khi [X] đơn Food"
                               subtitle:@"Bấm nút tròn [⏻] nghỉ xả luồng Food rồi tự bật lại"
                                 action:@selector(generalControlChanged)];

    _slPauseSec = [self addSliderRowTo:sec2 min:30.0f max:600.0f outLabel:&_lblPauseSec action:@selector(sliderChanged)];

    _swAutoKill = [self addSwitchRowTo:sec2
                                 title:@"Tự động Kill & Mở lại App Tài Xế"
                              subtitle:@"Đóng sạch app xả RAM sau khi Offline, tự mở lại trước khi hết giờ (Tắt mục này nếu muốn tự tay vuốt Kill)"
                                action:@selector(generalControlChanged)];

    _slRelaunchSec = [self addSliderRowTo:sec2 min:8.0f max:35.0f outLabel:&_lblRelaunchSec action:@selector(sliderChanged)];

    _lblDriverApp = [[UILabel alloc] init];
    _lblDriverApp.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    _lblDriverApp.textColor = [UIColor systemTealColor];
    [self configureResponsiveLabel:_lblDriverApp];
    [sec2 addArrangedSubview:_lblDriverApp];

    UIStackView *appBtnRow = [[UIStackView alloc] init];
    appBtnRow.axis = UILayoutConstraintAxisHorizontal;
    appBtnRow.distribution = UIStackViewDistributionFillEqually;
    appBtnRow.spacing = 8;

    UIButton *pickAppBtn = [self makeStepButton:@"Chọn App Tài Xế" tag:0 action:@selector(pickDriverAppTapped:)];
    UIButton *testKillBtn = [self makeStepButton:@"Test Kill & Mở Lại" tag:0 action:@selector(testKillAndRelaunchTapped)];
    testKillBtn.backgroundColor = [UIColor colorWithRed:0.45 green:0.20 blue:0.15 alpha:1.0];
    [appBtnRow addArrangedSubview:pickAppBtn];
    [appBtnRow addArrangedSubview:testKillBtn];
    [sec2 addArrangedSubview:appBtnRow];

    // --- CARD 3: NAVIGATION RELAY BRIDGE (IPHONE 8 -> SECOND PHONE) ---
    UIStackView *sec3 = nil;
    [self makeCardWithTitle:@"3. Bắn Định Vị Map Sang Máy Thứ 2 (0% Tốn RAM Máy 8)" addTo:_stackView outBody:&sec3];

    _lblGmapsStatus = [[UILabel alloc] init];
    _lblGmapsStatus.font = [UIFont systemFontOfSize:12.2 weight:UIFontWeightSemibold];
    [self configureResponsiveLabel:_lblGmapsStatus];
    [sec3 addArrangedSubview:_lblGmapsStatus];

    UIButton *restoreGmapsBtn = [self makeStepButton:@"Khôi Phục Icon Google Maps Lên Màn Hình" tag:0 action:@selector(restoreGoogleMapsIconTapped:)];
    restoreGmapsBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.56 blue:0.32 alpha:1.0];
    [sec3 addArrangedSubview:restoreGmapsBtn];

    _swMapRelay = [self addSwitchRowTo:sec3
                                 title:@"Bắt Nút 'Điều Hướng' -> Bắn Sang Máy Kia"
                              subtitle:@"Giữ nguyên icon Google Maps trên iPhone 8: Bấm 'Điều hướng' trong Xanh SM là tọa độ bắn thẳng sang máy thứ 2"
                                action:@selector(generalControlChanged)];

    _swMapReturn = [self addSwitchRowTo:sec3
                                  title:@"Tự Quay Lại Xanh SM Ngay Lập Tức (0.08s)"
                               subtitle:@"Màn hình iPhone 8 đứng yên ở Xanh SM, không bị văng ra ngoài"
                                 action:@selector(generalControlChanged)];

    UIStackView *qrRow = [[UIStackView alloc] init];
    qrRow.axis = UILayoutConstraintAxisVertical;
    qrRow.alignment = UIStackViewAlignmentCenter;
    qrRow.spacing = 8;

    _qrImageView = [[UIImageView alloc] init];
    _qrImageView.backgroundColor = [UIColor whiteColor];
    _qrImageView.layer.cornerRadius = 12;
    _qrImageView.clipsToBounds = YES;
    _qrImageView.contentMode = UIViewContentModeScaleAspectFit;
    _qrImageView.layer.magnificationFilter = kCAFilterNearest;
    [_qrImageView.widthAnchor constraintEqualToConstant:168].active = YES;
    [_qrImageView.heightAnchor constraintEqualToConstant:168].active = YES;
    [qrRow addArrangedSubview:_qrImageView];

    _lblMapTopic = [[UILabel alloc] init];
    _lblMapTopic.font = [UIFont monospacedSystemFontOfSize:11.8 weight:UIFontWeightSemibold];
    _lblMapTopic.textColor = [UIColor colorWithWhite:0.90 alpha:1.0];
    _lblMapTopic.textAlignment = NSTextAlignmentCenter;
    [self configureResponsiveLabel:_lblMapTopic];
    [qrRow addArrangedSubview:_lblMapTopic];
    [_lblMapTopic.widthAnchor constraintLessThanOrEqualToAnchor:qrRow.widthAnchor].active = YES;
    [sec3 addArrangedSubview:qrRow];

    UIStackView *relayRow1 = [[UIStackView alloc] init];
    relayRow1.axis = UILayoutConstraintAxisHorizontal;
    relayRow1.distribution = UIStackViewDistributionFillEqually;
    relayRow1.spacing = 8;
    UIButton *copyLinkBtn = [self makeStepButton:@"Copy Link Màn Phụ" tag:0 action:@selector(copyMapViewerLinkTapped)];
    copyLinkBtn.backgroundColor = [UIColor colorWithRed:0.0 green:0.52 blue:0.46 alpha:1.0];
    UIButton *editTopicBtn = [self makeStepButton:@"Đổi Mã Kênh" tag:0 action:@selector(editMapTopicTapped)];
    editTopicBtn.backgroundColor = [UIColor colorWithRed:0.24 green:0.28 blue:0.38 alpha:1.0];
    [relayRow1 addArrangedSubview:copyLinkBtn];
    [relayRow1 addArrangedSubview:editTopicBtn];
    [sec3 addArrangedSubview:relayRow1];

    UIStackView *relayRow2 = [[UIStackView alloc] init];
    relayRow2.axis = UILayoutConstraintAxisHorizontal;
    relayRow2.distribution = UIStackViewDistributionFillEqually;
    relayRow2.spacing = 8;
    UIButton *testRelayBtn = [self makeStepButton:@"Bắn Thử Map Ngay" tag:0 action:@selector(testMapRelayTapped)];
    testRelayBtn.backgroundColor = [UIColor colorWithRed:0.14 green:0.44 blue:0.82 alpha:1.0];
    UIButton *clipRelayBtn = [self makeStepButton:@"Bắn Từ Clipboard" tag:0 action:@selector(relayClipboardTapped)];
    clipRelayBtn.backgroundColor = [UIColor colorWithRed:0.46 green:0.28 blue:0.56 alpha:1.0];
    [relayRow2 addArrangedSubview:testRelayBtn];
    [relayRow2 addArrangedSubview:clipRelayBtn];
    [sec3 addArrangedSubview:relayRow2];

    _lblBarkStatus = [[UILabel alloc] init];
    _lblBarkStatus.font = [UIFont monospacedDigitSystemFontOfSize:11.8 weight:UIFontWeightSemibold];
    _lblBarkStatus.textColor = [UIColor colorWithRed:0.98 green:0.78 blue:0.32 alpha:1.0];
    [self configureResponsiveLabel:_lblBarkStatus];
    [sec3 addArrangedSubview:_lblBarkStatus];

    UIStackView *barkRow = [[UIStackView alloc] init];
    barkRow.axis = UILayoutConstraintAxisHorizontal;
    barkRow.distribution = UIStackViewDistributionFillEqually;
    barkRow.spacing = 8;
    UIButton *editBarkBtn = [self makeStepButton:@"Nhập / Dán Key Bark" tag:0 action:@selector(editBarkKeyTapped)];
    editBarkBtn.backgroundColor = [UIColor colorWithRed:0.82 green:0.32 blue:0.22 alpha:1.0];
    UIButton *pullBarkBtn = [self makeStepButton:@"Lấy Key Bark Từ Máy 2" tag:0 action:@selector(pullBarkKeyFromPeerTapped:)];
    pullBarkBtn.backgroundColor = [UIColor colorWithRed:0.65 green:0.42 blue:0.12 alpha:1.0];
    [barkRow addArrangedSubview:editBarkBtn];
    [barkRow addArrangedSubview:pullBarkBtn];
    [sec3 addArrangedSubview:barkRow];

    _swAutoPhoneBark = [self addSwitchRowTo:sec3
                                      title:@"Tự Đẩy SĐT Khách Sang Bark (iPhone 16)"
                                   subtitle:@"Tự log full key SĐT từ Cache Xanh SM về Telegram & đẩy 1 chạm tel:// sang máy gắn SIM khi có số"
                                     action:@selector(generalControlChanged)];

    // --- CARD 4: 4 COORDINATES & SCREENSHOT PICKER ---
    UIStackView *sec4 = nil;
    [self makeCardWithTitle:@"4. Tinh Chỉnh 4 Tọa Độ & Kéo Hồng Tâm" addTo:_stackView outBody:&sec4];

    _segCoordMode = [[UISegmentedControl alloc] initWithItems:@[@"Bám Chữ + Bù Lệch", @"Tọa Độ Tĩnh / Ảnh"]];
    _segCoordMode.selectedSegmentTintColor = [UIColor colorWithRed:0.0 green:0.65 blue:0.60 alpha:1.0];
    [_segCoordMode setTitleTextAttributes:@{
        NSForegroundColorAttributeName: [UIColor whiteColor],
        NSFontAttributeName: [UIFont systemFontOfSize:12.2 weight:UIFontWeightSemibold]
    } forState:UIControlStateNormal];
    [_segCoordMode setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [_segCoordMode addTarget:self action:@selector(generalControlChanged) forControlEvents:UIControlEventValueChanged];
    [sec4 addArrangedSubview:_segCoordMode];

    UIButton *pickImgBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [pickImgBtn setTitle:@"Mở Ảnh Màn Hình Kéo 4 Hồng Tâm" forState:UIControlStateNormal];
    [pickImgBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    pickImgBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
    pickImgBtn.backgroundColor = [UIColor colorWithRed:0.0 green:0.52 blue:0.85 alpha:1.0];
    pickImgBtn.layer.cornerRadius = 10;
    [self configureResponsiveButton:pickImgBtn];
    [pickImgBtn.heightAnchor constraintGreaterThanOrEqualToConstant:42].active = YES;
    [pickImgBtn addTarget:self action:@selector(openScreenshotPicker) forControlEvents:UIControlEventTouchUpInside];
    [sec4 addArrangedSubview:pickImgBtn];

    // Group A: Auto OCR + Offset (plus Offline Power X/Y since [⏻] is an icon)
    _autoCoordGroup = [[UIStackView alloc] init];
    _autoCoordGroup.axis = UILayoutConstraintAxisVertical;
    _autoCoordGroup.alignment = UIStackViewAlignmentFill;
    _autoCoordGroup.spacing = 10;
    _slCloseRatio = [self addSliderRowTo:_autoCoordGroup min:0.82f max:0.97f outLabel:&_lblCloseRatio action:@selector(sliderChanged)];
    _slCloseOffX  = [self addSliderRowTo:_autoCoordGroup min:-40.0f max:40.0f outLabel:&_lblCloseOffX action:@selector(sliderChanged)];
    _slCloseOffY  = [self addSliderRowTo:_autoCoordGroup min:-40.0f max:40.0f outLabel:&_lblCloseOffY action:@selector(sliderChanged)];
    _slAcceptOffX = [self addSliderRowTo:_autoCoordGroup min:-60.0f max:60.0f outLabel:&_lblAcceptOffX action:@selector(sliderChanged)];
    _slAcceptOffY = [self addSliderRowTo:_autoCoordGroup min:-40.0f max:40.0f outLabel:&_lblAcceptOffY action:@selector(sliderChanged)];
    _slOnlineOffX = [self addSliderRowTo:_autoCoordGroup min:-50.0f max:50.0f outLabel:&_lblOnlineOffX action:@selector(sliderChanged)];
    _slOnlineOffY = [self addSliderRowTo:_autoCoordGroup min:-40.0f max:40.0f outLabel:&_lblOnlineOffY action:@selector(sliderChanged)];
    [sec4 addArrangedSubview:_autoCoordGroup];

    // Group B: Manual Fixed X/Y for all 4 buttons
    _manualCoordGroup = [[UIStackView alloc] init];
    _manualCoordGroup.axis = UILayoutConstraintAxisVertical;
    _manualCoordGroup.alignment = UIStackViewAlignmentFill;
    _manualCoordGroup.spacing = 10;
    _slManCloseX   = [self addSliderRowTo:_manualCoordGroup min:10.0f max:365.0f outLabel:&_lblManCloseX action:@selector(sliderChanged)];
    _slManCloseY   = [self addSliderRowTo:_manualCoordGroup min:15.0f max:200.0f outLabel:&_lblManCloseY action:@selector(sliderChanged)];
    _slManAcceptX  = [self addSliderRowTo:_manualCoordGroup min:20.0f max:355.0f outLabel:&_lblManAcceptX action:@selector(sliderChanged)];
    _slManAcceptY  = [self addSliderRowTo:_manualCoordGroup min:450.0f max:662.0f outLabel:&_lblManAcceptY action:@selector(sliderChanged)];
    _slManOnlineX  = [self addSliderRowTo:_manualCoordGroup min:30.0f max:345.0f outLabel:&_lblManOnlineX action:@selector(sliderChanged)];
    _slManOnlineY  = [self addSliderRowTo:_manualCoordGroup min:180.0f max:500.0f outLabel:&_lblManOnlineY action:@selector(sliderChanged)];
    [sec4 addArrangedSubview:_manualCoordGroup];

    // Offline Power [⏻] is always icon-based, keep visible in both modes
    _slManOfflineX = [self addSliderRowTo:sec4 min:10.0f max:200.0f outLabel:&_lblManOfflineX action:@selector(sliderChanged)];
    _slManOfflineY = [self addSliderRowTo:sec4 min:300.0f max:600.0f outLabel:&_lblManOfflineY action:@selector(sliderChanged)];

    // --- CARD 5: TIMING, JITTER & LIVE LOG ---
    UIStackView *sec5 = nil;
    [self makeCardWithTitle:@"5. Chạm Bồi Kiểm Chứng, Delay & Nhật Ký" addTo:_stackView outBody:&sec5];

    _slTapRetries = [self addSliderRowTo:sec5 min:0.0f max:4.0f outLabel:&_lblTapRetries action:@selector(sliderChanged)];
    _slScanMs   = [self addSliderRowTo:sec5 min:150.0f  max:1500.0f outLabel:&_lblScanMs action:@selector(sliderChanged)];
    _slAccMinMs = [self addSliderRowTo:sec5 min:80.0f   max:2000.0f outLabel:&_lblAccMinMs action:@selector(sliderChanged)];
    _slAccMaxMs = [self addSliderRowTo:sec5 min:120.0f  max:3000.0f outLabel:&_lblAccMaxMs action:@selector(sliderChanged)];
    _slRejMinMs = [self addSliderRowTo:sec5 min:150.0f  max:3000.0f outLabel:&_lblRejMinMs action:@selector(sliderChanged)];
    _slRejMaxMs = [self addSliderRowTo:sec5 min:250.0f  max:4000.0f outLabel:&_lblRejMaxMs action:@selector(sliderChanged)];
    _slJitter   = [self addSliderRowTo:sec5 min:0.0f    max:18.0f   outLabel:&_lblJitter action:@selector(sliderChanged)];
    _slHoldMin  = [self addSliderRowTo:sec5 min:30.0f   max:120.0f  outLabel:&_lblHoldMin action:@selector(sliderChanged)];
    _slHoldMax  = [self addSliderRowTo:sec5 min:45.0f   max:180.0f  outLabel:&_lblHoldMax action:@selector(sliderChanged)];
    _slCooldown = [self addSliderRowTo:sec5 min:1000.0f max:6000.0f outLabel:&_lblCooldown action:@selector(sliderChanged)];

    UIButton *openFullLogBtn = [self makeStepButton:@"Mở Sổ Nhật Ký Full (7 Ngày • Thẻ Đơn + Log Thô)" tag:0 action:@selector(openFullLogViewer)];
    openFullLogBtn.backgroundColor = [UIColor colorWithRed:0.06 green:0.55 blue:0.42 alpha:1.0];
    [sec5 addArrangedSubview:openFullLogBtn];

    _logTextView = [[UITextView alloc] init];
    _logTextView.editable = NO;
    _logTextView.backgroundColor = [UIColor colorWithWhite:0.05 alpha:1.0];
    _logTextView.textColor = [UIColor colorWithRed:0.45 green:0.95 blue:0.55 alpha:1.0];
    _logTextView.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightRegular];
    _logTextView.layer.cornerRadius = 8;
    [_logTextView.heightAnchor constraintEqualToConstant:210].active = YES;
    [sec5 addArrangedSubview:_logTextView];

    UIButton *clearLogBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [clearLogBtn setTitle:@"Xóa sạch Nhật ký hôm nay" forState:UIControlStateNormal];
    [clearLogBtn setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
    [self configureResponsiveButton:clearLogBtn];
    [clearLogBtn addTarget:self action:@selector(clearLogsTapped) forControlEvents:UIControlEventTouchUpInside];
    [sec5 addArrangedSubview:clearLogBtn];

    // --- CARD 6: TELEGRAM FULL LOG SYNC (0% RATE LIMIT) ---
    UIStackView *sec6 = nil;
    [self makeCardWithTitle:@"6. Đồng Bộ Nhật Ký Telegram (0% Chạm Rate Limit)" addTo:_stackView outBody:&sec6];

    _swTelegramLog = [self addSwitchRowTo:sec6
                                    title:@"Bật đồng bộ Nhật ký lên Telegram"
                                 subtitle:@"Gom gói 6s & giãn nhịp >= 3.5s/tin (an toàn cả DM lẫn Group), tự xử lý 429 và đóng file .txt nếu tồn > 12KB"
                                   action:@selector(generalControlChanged)];

    UIStackView *tgGrp = [[UIStackView alloc] init];
    tgGrp.axis = UILayoutConstraintAxisVertical;
    tgGrp.alignment = UIStackViewAlignmentFill;
    tgGrp.spacing = 10;
    tgGrp.layoutMargins = UIEdgeInsetsMake(10, 10, 10, 10);
    tgGrp.layoutMarginsRelativeArrangement = YES;
    tgGrp.backgroundColor = [UIColor colorWithRed:0.10 green:0.15 blue:0.22 alpha:1.0];
    tgGrp.layer.cornerRadius = 10;
    tgGrp.clipsToBounds = YES;

    _lblTelegramCreds = [[UILabel alloc] init];
    _lblTelegramCreds.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightSemibold];
    _lblTelegramCreds.textColor = [UIColor colorWithRed:0.55 green:0.86 blue:1.0 alpha:1.0];
    [self configureResponsiveLabel:_lblTelegramCreds];
    [tgGrp addArrangedSubview:_lblTelegramCreds];

    UIButton *editTgBtn = [self makeStepButton:@"Nhập Bot Token & Chat ID Telegram" tag:0 action:@selector(promptTelegramCredentials)];
    editTgBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.44 blue:0.78 alpha:1.0];
    [tgGrp addArrangedSubview:editTgBtn];

    UILabel *modeLbl = [[UILabel alloc] init];
    modeLbl.text = @"Chế độ gửi Realtime:";
    modeLbl.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightBold];
    modeLbl.textColor = [UIColor colorWithWhite:0.85 alpha:1.0];
    [tgGrp addArrangedSubview:modeLbl];

    _segTelegramMode = [[UISegmentedControl alloc] initWithItems:@[@"Chỉ Thẻ Đơn", @"Full Mọi Thứ (Gom 6s)"]];
    [_segTelegramMode addTarget:self action:@selector(generalControlChanged) forControlEvents:UIControlEventValueChanged];
    [tgGrp addArrangedSubview:_segTelegramMode];

    _swTelegramAutoDailyFile = [self addSwitchRowTo:tgGrp
                                              title:@"Tự gửi File Full Log lúc 00:00 mỗi ngày"
                                           subtitle:@"Trước khi reset ngày mới, tự gửi tổng kết + đính kèm đủ file .log & .jsonl của ngày cũ (chỉ tốn 1-2 request)"
                                             action:@selector(generalControlChanged)];

    UIStackView *tgActionRow = [[UIStackView alloc] init];
    tgActionRow.axis = UILayoutConstraintAxisHorizontal;
    tgActionRow.distribution = UIStackViewDistributionFillEqually;
    tgActionRow.spacing = 8;
    UIButton *testTgBtn = [self makeStepButton:@"Test Telegram" tag:0 action:@selector(testTelegramTapped)];
    testTgBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.56 blue:0.40 alpha:1.0];
    UIButton *sendFileBtn = [self makeStepButton:@"Gửi Full Log Hôm Nay" tag:0 action:@selector(sendTodayFullLogToTelegramTapped)];
    sendFileBtn.backgroundColor = [UIColor colorWithRed:0.42 green:0.32 blue:0.74 alpha:1.0];
    [tgActionRow addArrangedSubview:testTgBtn];
    [tgActionRow addArrangedSubview:sendFileBtn];
    [tgGrp addArrangedSubview:tgActionRow];

    _tgConfigGroup = tgGrp;
    [sec6 addArrangedSubview:tgGrp];
}

#pragma mark - Sync UI

- (NSString *)formatVND:(NSInteger)vnd {
    NSNumberFormatter *nf = [[NSNumberFormatter alloc] init];
    nf.numberStyle = NSNumberFormatterDecimalStyle;
    nf.groupingSeparator = @".";
    return [NSString stringWithFormat:@"%@đ", [nf stringFromNumber:@(vnd)]];
}

- (void)syncUIFromConfig {
    _swMaster.on        = _cfg.masterEnabled;
    _swSmartCool.on     = _cfg.smartCoolMode;
    _swStatusPillHUD.on = _cfg.statusPillHUDEnabled;
    _swAutoBike.on      = _cfg.autoAcceptBike;
    _swFilterBike.on    = _cfg.filterBikeEnabled;
    _swRejectAllBike.on = _cfg.rejectAllBike;
    _swFilterExp2HNormal.on     = _cfg.filterExpress2HNormalEnabled;
    _swRejectAllExp2HNormal.on  = _cfg.rejectAllExpress2HNormal;
    _swFilterExp2HShopee.on     = _cfg.filterExpress2HShopeeEnabled;
    _swRejectAllExp2HShopee.on  = _cfg.rejectAllExpress2HShopee;
    _swExp2HShopeeNightBlock.on = _cfg.express2HShopeeNightAutoBlock;
    _swExpressBlockLongChau.on    = _cfg.expressBlockLongChau;
    _swExpressCloserDropoff.on    = _cfg.expressRejectCloserDropoff;
    _swExpressCloserApplyGroup.on = _cfg.expressCloserApplyToGroup;
    _swRejectAllFood.on = _cfg.rejectAllFood;
    _swHaptic.on        = _cfg.hapticEnabled;
    _swDryRun.on        = _cfg.dryRunMode;

    _swBlockMall.on          = _cfg.foodBlockMallAndBasement;
    _swBlockChains.on        = _cfg.foodBlockCrowdedChains;
    _slMaxMerchantOrders.value = (float)MIN(20000, MAX(0, _cfg.foodMaxMerchantOrders));
    _swAcceptLongDist.on     = _cfg.foodAcceptLongDistance;
    _slMinFoodDistKm.value   = (float)fmin(10.0, fmax(1.0, _cfg.minFoodDistanceKm));

    _swARGuard.on            = _cfg.arGuardEnabled;
    _slAREnterPct.value      = (float)MIN(75, MAX(50, _cfg.arEnterPct));
    _slARExitPct.value       = (float)MIN(85, MAX(54, _cfg.arExitPct));
    _slARCritPct.value       = (float)MIN(65, MAX(48, _cfg.arCriticalPct));
    _slARMaxBikeKm.value     = (float)fmin(15.0, fmax(0.0, _cfg.arRecoveryMaxBikeKm));
    _swARAntiStreak.on       = _cfg.arAntiStreakOfflineEnabled;
    _slARAntiStreakSec.value = (float)MIN(240, MAX(30, _cfg.arAntiStreakPauseSec));
    _swARHardFloor50.on      = _cfg.arHardFloor50Protect;
    _swARAutoResetDaily.on   = _cfg.arAutoResetDaily;

    _swPauseFood.on     = _cfg.pauseAfterRejectFood;
    _slPauseSec.value   = (float)_cfg.pauseDurationSec;
    _swAutoKill.on      = _cfg.autoKillAndRelaunchApp;
    _slRelaunchSec.value= (float)_cfg.relaunchLeadSec;

    _swMapRelay.on      = _cfg.mapRelayEnabled;
    _swMapReturn.on     = _cfg.mapRelayReturnToDriver;
    _swAutoPhoneBark.on = _cfg.autoRelayPhoneToBark;
    _swTelegramLog.on   = _cfg.telegramLogEnabled;
    _segTelegramMode.selectedSegmentIndex = (_cfg.telegramLogMode == 0) ? 0 : 1;
    _swTelegramAutoDailyFile.on = _cfg.telegramAutoSendDailyFile;

    _segCoordMode.selectedSegmentIndex = (_cfg.coordMode == CoordModeFixedManual) ? 1 : 0;

    _slCloseRatio.value = (float)_cfg.closeXRatio;
    _slCloseOffX.value  = (float)_cfg.closeOffsetX;
    _slCloseOffY.value  = (float)_cfg.closeOffsetY;
    _slAcceptOffX.value = (float)_cfg.acceptOffsetX;
    _slAcceptOffY.value = (float)_cfg.acceptOffsetY;
    _slOnlineOffX.value = (float)_cfg.onlineOffsetX;
    _slOnlineOffY.value = (float)_cfg.onlineOffsetY;

    _slManCloseX.value   = (float)_cfg.manualCloseX;
    _slManCloseY.value   = (float)_cfg.manualCloseY;
    _slManAcceptX.value  = (float)_cfg.manualAcceptX;
    _slManAcceptY.value  = (float)_cfg.manualAcceptY;
    _slManOfflineX.value = (float)_cfg.manualOfflineX;
    _slManOfflineY.value = (float)_cfg.manualOfflineY;
    _slManOnlineX.value  = (float)_cfg.manualOnlineX;
    _slManOnlineY.value  = (float)_cfg.manualOnlineY;

    _slTapRetries.value = (float)_cfg.tapVerifyRetries;
    _slScanMs.value   = (float)_cfg.scanIntervalMs;
    _slAccMinMs.value = (float)_cfg.acceptDelayMinMs;
    _slAccMaxMs.value = (float)_cfg.acceptDelayMaxMs;
    _slRejMinMs.value = (float)_cfg.rejectDelayMinMs;
    _slRejMaxMs.value = (float)_cfg.rejectDelayMaxMs;
    _slJitter.value   = (float)_cfg.jitterRadiusPt;
    _slHoldMin.value  = (float)_cfg.holdMinMs;
    _slHoldMax.value  = (float)_cfg.holdMaxMs;
    _slCooldown.value = (float)_cfg.cooldownMs;

    [self updateValueLabels];
}

- (void)renderMapRelayQRIfNeeded {
    NSString *topic = sanitizeMapRelayTopic(_cfg.mapRelayTopic);
    if (topic.length < 4) {
        topic = generateRandomMapRelayTopic();
        _cfg.mapRelayTopic = topic;
    } else if (![topic isEqualToString:_cfg.mapRelayTopic]) {
        _cfg.mapRelayTopic = topic;
    }
    NSString *viewerUrl = buildMapRelayViewerURLString(topic);
    _lblMapTopic.text = [NSString stringWithFormat:@"Mã kênh riêng: %@\nQuét QR bằng Cam máy thứ 2 để ghép đôi 1 lần", topic];

    if (_qrImageView.image && [_lastRenderedQRTopic isEqualToString:topic]) {
        return;
    }
    _lastRenderedQRTopic = [topic copy];

    const char *utf8 = [viewerUrl UTF8String];
    if (!utf8) return;
    int len = (int)strlen(utf8);
    uint8_t modules[37][37];
    memset(modules, 0, sizeof(modules));
    int dim = PureQR_EncodeUTF8((const uint8_t *)utf8, len, modules);
    if (dim <= 0) return;

    const int quiet = 3;
    const int scale = 8;
    const int pxSize = (dim + quiet * 2) * scale;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    if (!cs) return;
    CGContextRef ctx = CGBitmapContextCreate(NULL,
                                             (size_t)pxSize,
                                             (size_t)pxSize,
                                             8,
                                             (size_t)(pxSize * 4),
                                             cs,
                                             (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return;

    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextFillRect(ctx, CGRectMake(0, 0, pxSize, pxSize));

    CGContextSetRGBFillColor(ctx, 0.0, 0.0, 0.0, 1.0);
    for (int r = 0; r < dim; r++) {
        CGFloat y = (CGFloat)(pxSize - (quiet + r + 1) * scale);
        for (int c = 0; c < dim; c++) {
            if (modules[r][c]) {
                CGFloat x = (CGFloat)((quiet + c) * scale);
                CGContextFillRect(ctx, CGRectMake(x, y, scale, scale));
            }
        }
    }

    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (cgImg) {
        _qrImageView.image = [UIImage imageWithCGImage:cgImg];
        CGImageRelease(cgImg);
    }
}

- (void)updateValueLabels {
    _bikeFilterGroup.hidden = !_cfg.filterBikeEnabled;
    _bikePriceControlRow.alpha = _cfg.rejectAllBike ? 0.35 : 1.0;
    _bikePriceControlRow.userInteractionEnabled = !_cfg.rejectAllBike;
    _lblMinBikePrice.text = [NSString stringWithFormat:@"Giá tối thiểu nhận đơn Bike (Chở người): %@\n(Đơn Bike >= mức này vẫn tự Nhận; thấp hơn tự bấm [X], Express vẫn nhận mọi giá)",
                             [self formatVND:_cfg.minBikePriceVND]];

    _exp2HNormalGroup.hidden = !_cfg.filterExpress2HNormalEnabled;
    _exp2HNormalPriceRow.alpha = _cfg.rejectAllExpress2HNormal ? 0.35 : 1.0;
    _exp2HNormalPriceRow.userInteractionEnabled = !_cfg.rejectAllExpress2HNormal;
    _lblMinExp2HNormalPrice.text = [NSString stringWithFormat:@"Giá tối thiểu Express 2H (Người thường): %@\n(Cước gốc >= mức này tự Nhận; thấp hơn tự bấm [X], không nghỉ 2p • Chạm để nhập)",
                                    [self formatVND:_cfg.minExpress2HNormalPriceVND]];

    _exp2HShopeeGroup.hidden = !_cfg.filterExpress2HShopeeEnabled;
    _exp2HShopeePriceRow.alpha = _cfg.rejectAllExpress2HShopee ? 0.35 : 1.0;
    _exp2HShopeePriceRow.userInteractionEnabled = !_cfg.rejectAllExpress2HShopee;
    _lblMinExp2HShopeePrice.text = [NSString stringWithFormat:@"Giá tối thiểu Express 2H Shopee: %@\n(Cước gốc >= mức này tự Nhận; thấp hơn tự bấm [X], không nghỉ 2p • Chạm để nhập)",
                                    [self formatVND:_cfg.minExpress2HShopeePriceVND]];
    _exp2HShopeeNightRow.hidden = !_cfg.express2HShopeeNightAutoBlock;
    if (_cfg.express2HShopeeNightAutoBlock) {
        BOOL inNightNow = IsLocalTimeWithinNightWindow(0.0,
                                                       _cfg.express2HShopeeNightStartMin,
                                                       _cfg.express2HShopeeNightEndMin,
                                                       nil);
        _lblExp2HShopeeNightWindow.text = [NSString stringWithFormat:@"Khung giờ tối chặn 100%% Shopee 2H: %@ → %@ (%@)",
                                           FormatMinutesOfDayHHMM(_cfg.express2HShopeeNightStartMin),
                                           FormatMinutesOfDayHHMM(_cfg.express2HShopeeNightEndMin),
                                           inNightNow ? @"ĐANG TRONG GIỜ CHẶN 100%" : @"Ngoài giờ tối — đang lọc theo mức tiền"];
    }

    _expressCloserGroup.hidden = !_cfg.expressRejectCloserDropoff;
    if (_cfg.expressCloserExemptFareVND <= 0) {
        _lblExpressCloserExempt.text = @"Miễn trừ Express giá cao: ĐANG TẮT (0đ — Hủy mọi giá nếu Giao < Nhận)";
    } else {
        _lblExpressCloserExempt.text = [NSString stringWithFormat:@"Miễn trừ Express giá cao >= %@ (Đơn to từ mức này vẫn nhận dù Giao < Nhận; đặt 0đ = hủy mọi giá)",
                                        [self formatVND:_cfg.expressCloserExemptFareVND]];
    }

    _priceControlRow.alpha = _cfg.rejectAllFood ? 0.35 : 1.0;
    _priceControlRow.userInteractionEnabled = !_cfg.rejectAllFood;
    _foodSmartFilterCardBody.alpha = _cfg.rejectAllFood ? 0.35 : 1.0;
    _foodSmartFilterCardBody.userInteractionEnabled = !_cfg.rejectAllFood;
    _lblMinFoodPrice.text = [NSString stringWithFormat:@"Giá tối thiểu nhận Green Food: %@\n(Quán sạch: Giá >= mức này tự Nhận ngay 0ms; thấp hơn sẽ xét tiếp Km)",
                             [self formatVND:_cfg.minFoodPriceVND]];

    NSString *tok = _cfg.telegramBotToken ?: @"";
    NSString *cid = _cfg.telegramChatId ?: @"";
    NSString *tokDisp = (tok.length >= 15)
        ? [NSString stringWithFormat:@"Đã lưu (...%@)", [tok substringFromIndex:(tok.length - 6)]]
        : @"Chưa nhập";
    NSString *cidDisp = (cid.length >= 2) ? cid : @"Chưa nhập";
    _lblTelegramCreds.text = [NSString stringWithFormat:@"Bot Token: %@  |  Chat ID: %@", tokDisp, cidDisp];

    if (_cfg.foodMaxMerchantOrders <= 0) {
        _lblMaxMerchantOrders.text = @"Lọc Điểm Đông Liên Sàn (Xanh + Grab + Shopee): ĐANG TẮT (0)";
    } else {
        NSInteger v = _cfg.foodMaxMerchantOrders;
        NSInteger grabEq   = (NSInteger)llround((double)v / 3.2);
        NSInteger shopeeEq = (NSInteger)llround((double)v / 3.0);
        _lblMaxMerchantOrders.text = [NSString stringWithFormat:@"Chặn quán quá tải liên sàn: >= %ld điểm đông\n(~%ld đơn Xanh | ~%ld vote Grab | ~%ld điểm Shopee)",
                                      (long)v, (long)v, (long)grabEq, (long)shopeeEq];
    }

    _distSliderWrap.alpha = _cfg.foodAcceptLongDistance ? 1.0 : 0.35;
    _distSliderWrap.userInteractionEnabled = _cfg.foodAcceptLongDistance;
    _lblMinFoodDistKm.text = [NSString stringWithFormat:@"Ngưỡng khoảng cách Điểm nhận -> Điểm giao: > %.1f km\n(Đo xe máy Hà Nội 123.757 tọa độ Offline 0ms — Tiết kiệm >95%% 4G)",
                              _cfg.minFoodDistanceKm];

    _arGuardBodyGroup.alpha = _cfg.arGuardEnabled ? 1.0 : 0.35;
    _arGuardBodyGroup.userInteractionEnabled = _cfg.arGuardEnabled;
    _lblAREnterPct.text = [NSString stringWithFormat:@"Bắt đầu Cứu AR (Bậc 1 - Nới Bike trước) khi AR <= %ld%%",
                           (long)_cfg.arEnterPct];
    _lblARExitPct.text  = [NSString stringWithFormat:@"Thoát Cứu AR (Khóa chặt lại) khi kéo lên >= %ld%% (Vùng trễ chống giật)",
                           (long)_cfg.arExitPct];
    _lblARCritPct.text  = [NSString stringWithFormat:@"Mức Cứu Gấp (Bậc 2 - Nới thêm Food quán sạch) khi AR <= %ld%%",
                           (long)_cfg.arCriticalPct];
    if (_cfg.arRecoveryMaxBikeKm <= 0.1) {
        _lblARMaxBikeKm.text = @"Giới hạn Km Bike Cứu AR (Bậc 1): Không giới hạn (Nhận mọi Km Bike)";
    } else {
        _lblARMaxBikeKm.text = [NSString stringWithFormat:@"Giới hạn Km Bike Cứu AR (Bậc 1): <= %.1f km (Chạy nhanh 7-10p kéo AR; > %.1f km vẫn [X])",
                                _cfg.arRecoveryMaxBikeKm, _cfg.arRecoveryMaxBikeKm];
    }
    _arAntiStreakSliderWrap.alpha = _cfg.arAntiStreakOfflineEnabled ? 1.0 : 0.35;
    _arAntiStreakSliderWrap.userInteractionEnabled = _cfg.arAntiStreakOfflineEnabled;
    _lblARAntiStreakSec.text = [NSString stringWithFormat:@"Thời gian nghỉ cắt chuỗi [X]: %ld giây (%.1f phút)",
                                (long)_cfg.arAntiStreakPauseSec, _cfg.arAntiStreakPauseSec / 60.0];

    _lblPauseSec.text    = [NSString stringWithFormat:@"Thời gian tắt nhận chuyến: %ld giây (%.1f phút)",
                            (long)_cfg.pauseDurationSec, _cfg.pauseDurationSec / 60.0];
    _lblRelaunchSec.text = [NSString stringWithFormat:@"Mở lại App Tài xế sớm trước khi hết giờ: %ld giây",
                            (long)_cfg.relaunchLeadSec];
    _lblDriverApp.text   = [NSString stringWithFormat:@"App Tài xế mục tiêu: %@ (%@)",
                            _cfg.driverAppDisplayName.length ? _cfg.driverAppDisplayName : @"Chưa chọn",
                            _cfg.driverAppBundleID.length ? _cfg.driverAppBundleID : @"Tự động dò"];

    [self renderMapRelayQRIfNeeded];

    NSString *cleanBark = sanitizeBarkKeyOrURL(_cfg.mapRelayBarkKey);
    if (cleanBark.length >= 6) {
        NSString *phoneRelayHint = _cfg.autoRelayPhoneToBark
            ? @"Bật tự đẩy SĐT khách (tel://) khi Cache có số!"
            : @"Đang chỉ đẩy Map (Tự đẩy SĐT khách đang TẮT)";
        _lblBarkStatus.text = [NSString stringWithFormat:@"● BARK IPHONE (NỔ 0.2 GIÂY): ĐÃ BẬT\nKey/Endpoint: %@ — %@\nChạm thông báo Bark trên iPhone 16 để mở Map hoặc Gọi ngay!", cleanBark, phoneRelayHint];
        _lblBarkStatus.textColor = [UIColor systemGreenColor];
    } else {
        _lblBarkStatus.text = @"○ Bark iPhone (Thông báo nổ 0.2s): Chưa gắn Key\n(Nếu máy nhận Map là iPhone: Cài app 'Bark' trên App Store -> Copy link trong Bark -> Dán vào đây hoặc gửi từ trang Map Máy 2 sang)";
        _lblBarkStatus.textColor = [UIColor colorWithRed:0.98 green:0.78 blue:0.32 alpha:1.0];
    }

    BOOL isManual = (_cfg.coordMode == CoordModeFixedManual);
    _autoCoordGroup.hidden   = isManual;
    _manualCoordGroup.hidden = !isManual;

    _lblCloseRatio.text = [NSString stringWithFormat:@"1. Tỉ lệ ngang nút [X]: %.1f%% (~%.0fpt)", _cfg.closeXRatio * 100.0, 375.0 * _cfg.closeXRatio];
    _lblCloseOffX.text  = [NSString stringWithFormat:@"1. Bù lệch ngang nút [X] (ΔX): %+.0f pt", _cfg.closeOffsetX];
    _lblCloseOffY.text  = [NSString stringWithFormat:@"1. Bù lệch dọc nút [X] (ΔY): %+.0f pt", _cfg.closeOffsetY];
    _lblAcceptOffX.text = [NSString stringWithFormat:@"2. Bù lệch ngang [Nhận chuyến] (ΔX): %+.0f pt", _cfg.acceptOffsetX];
    _lblAcceptOffY.text = [NSString stringWithFormat:@"2. Bù lệch dọc [Nhận chuyến] (ΔY): %+.0f pt", _cfg.acceptOffsetY];
    _lblOnlineOffX.text = [NSString stringWithFormat:@"4. Bù lệch ngang [Mở nhận chuyến] (ΔX): %+.0f pt", _cfg.onlineOffsetX];
    _lblOnlineOffY.text = [NSString stringWithFormat:@"4. Bù lệch dọc [Mở nhận chuyến] (ΔY): %+.0f pt", _cfg.onlineOffsetY];

    _lblManCloseX.text   = [NSString stringWithFormat:@"1. Tọa độ X nút [X]: %.0f pt", _cfg.manualCloseX];
    _lblManCloseY.text   = [NSString stringWithFormat:@"1. Tọa độ Y nút [X]: %.0f pt", _cfg.manualCloseY];
    _lblManAcceptX.text  = [NSString stringWithFormat:@"2. Tọa độ X [Nhận chuyến]: %.0f pt", _cfg.manualAcceptX];
    _lblManAcceptY.text  = [NSString stringWithFormat:@"2. Tọa độ Y [Nhận chuyến]: %.0f pt", _cfg.manualAcceptY];
    _lblManOnlineX.text  = [NSString stringWithFormat:@"4. Tọa độ X [Mở nhận chuyến]: %.0f pt", _cfg.manualOnlineX];
    _lblManOnlineY.text  = [NSString stringWithFormat:@"4. Tọa độ Y [Mở nhận chuyến]: %.0f pt", _cfg.manualOnlineY];

    _lblManOfflineX.text = [NSString stringWithFormat:@"3. Tọa độ X nút tròn [⏻ Tắt trực tuyến]: %.0f pt", _cfg.manualOfflineX];
    _lblManOfflineY.text = [NSString stringWithFormat:@"3. Tọa độ Y nút tròn [⏻ Tắt trực tuyến]: %.0f pt", _cfg.manualOfflineY];

    _lblTapRetries.text = [NSString stringWithFormat:@"Số lần chạm bồi kiểm chứng chống trượt đơn: %ld lần", (long)_cfg.tapVerifyRetries];
    _lblScanMs.text   = [NSString stringWithFormat:@"Chu kỳ quét màn hình: %ld ms", (long)_cfg.scanIntervalMs];
    _lblAccMinMs.text = [NSString stringWithFormat:@"Delay bấm [Nhận] Min: %ld ms", (long)_cfg.acceptDelayMinMs];
    _lblAccMaxMs.text = [NSString stringWithFormat:@"Delay bấm [Nhận] Max: %ld ms", (long)_cfg.acceptDelayMaxMs];
    _lblRejMinMs.text = [NSString stringWithFormat:@"Delay bấm [X] Min: %ld ms", (long)_cfg.rejectDelayMinMs];
    _lblRejMaxMs.text = [NSString stringWithFormat:@"Delay bấm [X] Max: %ld ms", (long)_cfg.rejectDelayMaxMs];
    _lblJitter.text   = [NSString stringWithFormat:@"Bán kính lệch ngón tay (Jitter): ±%.1f pt", _cfg.jitterRadiusPt];
    _lblHoldMin.text  = [NSString stringWithFormat:@"Nhấn giữ ngón tay Min: %ld ms", (long)_cfg.holdMinMs];
    _lblHoldMax.text  = [NSString stringWithFormat:@"Nhấn giữ ngón tay Max: %ld ms", (long)_cfg.holdMaxMs];
    _lblCooldown.text = [NSString stringWithFormat:@"Nghỉ sau khi bấm đơn (Cooldown): %.1f giây", _cfg.cooldownMs / 1000.0];
}

#pragma mark - Actions

- (void)masterSwitchChanged:(UISwitch *)sender {
    BOOL wantOn = sender.isOn;
    _cfg.masterEnabled = wantOn;
    [_cfg saveToDiskAndNotify:YES];
    sender.enabled = NO;
    _lastAutoHealEpoch = [[NSDate date] timeIntervalSince1970];

    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        if (wantOn) {
            BOOL ok = startFilterDaemonIfNeeded();
            dispatch_async(dispatch_get_main_queue(), ^{
                sender.enabled = YES;
                if (!ok) {
                    sender.on = NO;
                    self->_cfg.masterEnabled = NO;
                    [self->_cfg saveToDiskAndNotify:NO];
                }
                [self refreshStatusAndLogs];
            });
        } else {
            stopFilterDaemon();
            dispatch_async(dispatch_get_main_queue(), ^{
                sender.enabled = YES;
                [self refreshStatusAndLogs];
            });
        }
    });
}

- (void)generalControlChanged {
    _cfg.smartCoolMode          = _swSmartCool.isOn;
    _cfg.statusPillHUDEnabled   = _swStatusPillHUD.isOn;
    _cfg.autoAcceptBike         = _swAutoBike.isOn;
    _cfg.filterBikeEnabled      = _swFilterBike.isOn;
    _cfg.rejectAllBike          = _swRejectAllBike.isOn;
    _cfg.filterExpress2HNormalEnabled  = _swFilterExp2HNormal.isOn;
    _cfg.rejectAllExpress2HNormal      = _swRejectAllExp2HNormal.isOn;
    _cfg.filterExpress2HShopeeEnabled  = _swFilterExp2HShopee.isOn;
    _cfg.rejectAllExpress2HShopee      = _swRejectAllExp2HShopee.isOn;
    _cfg.express2HShopeeNightAutoBlock = _swExp2HShopeeNightBlock.isOn;
    _cfg.expressBlockLongChau       = _swExpressBlockLongChau.isOn;
    _cfg.expressRejectCloserDropoff = _swExpressCloserDropoff.isOn;
    _cfg.expressCloserApplyToGroup  = _swExpressCloserApplyGroup.isOn;
    _cfg.rejectAllFood          = _swRejectAllFood.isOn;
    _cfg.foodBlockMallAndBasement = _swBlockMall.isOn;
    _cfg.foodBlockCrowdedChains   = _swBlockChains.isOn;
    _cfg.foodAcceptLongDistance   = _swAcceptLongDist.isOn;
    _cfg.arGuardEnabled             = _swARGuard.isOn;
    _cfg.arAntiStreakOfflineEnabled = _swARAntiStreak.isOn;
    _cfg.arHardFloor50Protect       = _swARHardFloor50.isOn;
    _cfg.arAutoResetDaily           = _swARAutoResetDaily.isOn;
    _cfg.hapticEnabled          = _swHaptic.isOn;
    _cfg.dryRunMode             = _swDryRun.isOn;
    _cfg.pauseAfterRejectFood   = _swPauseFood.isOn;
    _cfg.autoKillAndRelaunchApp = _swAutoKill.isOn;
    _cfg.mapRelayEnabled        = _swMapRelay.isOn;
    _cfg.mapRelayReturnToDriver = _swMapReturn.isOn;
    _cfg.autoRelayPhoneToBark   = _swAutoPhoneBark.isOn;
    _cfg.telegramLogEnabled        = _swTelegramLog.isOn;
    _cfg.telegramLogMode           = (_segTelegramMode.selectedSegmentIndex == 0) ? 0 : 1;
    _cfg.telegramAutoSendDailyFile = _swTelegramAutoDailyFile.isOn;
    _cfg.coordMode              = (CoordMode)_segCoordMode.selectedSegmentIndex;

    [self updateValueLabels];
    [_cfg saveToDiskAndNotify:YES];
    _lastGmapsCheckEpoch = 0.0;
    [self refreshStatusAndLogs];
}

- (void)sliderChanged {
    _cfg.foodMaxMerchantOrders = (NSInteger)(roundf(_slMaxMerchantOrders.value / 500.0f) * 500);
    _cfg.minFoodDistanceKm     = roundf(_slMinFoodDistKm.value * 10.0f) / 10.0f;

    _cfg.arEnterPct            = (NSInteger)roundf(_slAREnterPct.value);
    _cfg.arExitPct             = MAX(_cfg.arEnterPct + 2, (NSInteger)roundf(_slARExitPct.value));
    _cfg.arCriticalPct         = MIN(_cfg.arEnterPct, (NSInteger)roundf(_slARCritPct.value));
    _cfg.arRecoveryMaxBikeKm   = roundf(_slARMaxBikeKm.value * 2.0f) / 2.0f;
    _cfg.arAntiStreakPauseSec  = (NSInteger)(roundf(_slARAntiStreakSec.value / 10.0f) * 10);

    _slARExitPct.value         = (float)_cfg.arExitPct;
    _slARCritPct.value         = (float)_cfg.arCriticalPct;

    _cfg.pauseDurationSec = (NSInteger)(roundf(_slPauseSec.value / 10.0f) * 10);
    _cfg.relaunchLeadSec  = (NSInteger)roundf(_slRelaunchSec.value);

    _cfg.closeXRatio   = _slCloseRatio.value;
    _cfg.closeOffsetX  = roundf(_slCloseOffX.value);
    _cfg.closeOffsetY  = roundf(_slCloseOffY.value);
    _cfg.acceptOffsetX = roundf(_slAcceptOffX.value);
    _cfg.acceptOffsetY = roundf(_slAcceptOffY.value);
    _cfg.onlineOffsetX = roundf(_slOnlineOffX.value);
    _cfg.onlineOffsetY = roundf(_slOnlineOffY.value);

    _cfg.manualCloseX   = roundf(_slManCloseX.value);
    _cfg.manualCloseY   = roundf(_slManCloseY.value);
    _cfg.manualAcceptX  = roundf(_slManAcceptX.value);
    _cfg.manualAcceptY  = roundf(_slManAcceptY.value);
    _cfg.manualOfflineX = roundf(_slManOfflineX.value);
    _cfg.manualOfflineY = roundf(_slManOfflineY.value);
    _cfg.manualOnlineX  = roundf(_slManOnlineX.value);
    _cfg.manualOnlineY  = roundf(_slManOnlineY.value);

    _cfg.tapVerifyRetries = (NSInteger)roundf(_slTapRetries.value);
    _cfg.scanIntervalMs   = (NSInteger)(roundf(_slScanMs.value / 10.0f) * 10);
    _cfg.acceptDelayMinMs = (NSInteger)(roundf(_slAccMinMs.value / 10.0f) * 10);
    _cfg.acceptDelayMaxMs = MAX(_cfg.acceptDelayMinMs + 30, (NSInteger)(roundf(_slAccMaxMs.value / 10.0f) * 10));
    _cfg.rejectDelayMinMs = (NSInteger)(roundf(_slRejMinMs.value / 10.0f) * 10);
    _cfg.rejectDelayMaxMs = MAX(_cfg.rejectDelayMinMs + 30, (NSInteger)(roundf(_slRejMaxMs.value / 10.0f) * 10));
    _cfg.jitterRadiusPt   = roundf(_slJitter.value * 2.0f) / 2.0f;
    _cfg.holdMinMs        = (NSInteger)roundf(_slHoldMin.value);
    _cfg.holdMaxMs        = MAX(_cfg.holdMinMs + 10, (NSInteger)roundf(_slHoldMax.value));
    _cfg.cooldownMs       = (NSInteger)(roundf(_slCooldown.value / 100.0f) * 100);

    _slAccMaxMs.value = (float)_cfg.acceptDelayMaxMs;
    _slRejMaxMs.value = (float)_cfg.rejectDelayMaxMs;
    _slHoldMax.value  = (float)_cfg.holdMaxMs;

    [self updateValueLabels];
    _hasPendingSliderSave = YES;
    [_sliderSaveTimer invalidate];
    _sliderSaveTimer = [NSTimer scheduledTimerWithTimeInterval:0.18
                                                        target:self
                                                      selector:@selector(flushPendingSliderSave)
                                                      userInfo:nil
                                                       repeats:NO];
}

- (void)flushPendingSliderSave {
    _sliderSaveTimer = nil;
    if (_hasPendingSliderSave) {
        _hasPendingSliderSave = NO;
        [_cfg saveToDiskAndNotify:YES];
    }
}

- (void)stepBikePrice:(UIButton *)sender {
    NSInteger next = _cfg.minBikePriceVND + sender.tag;
    _cfg.minBikePriceVND = MAX(5000, MIN(500000, next));
    [self updateValueLabels];
    [_cfg saveToDiskAndNotify:YES];
    _lastGmapsCheckEpoch = 0.0;
    [self refreshStatusAndLogs];
}

- (void)stepExp2HNormalPrice:(UIButton *)sender {
    NSInteger next = _cfg.minExpress2HNormalPriceVND + sender.tag;
    _cfg.minExpress2HNormalPriceVND = MAX(5000, MIN(1000000, next));
    [self updateValueLabels];
    [_cfg saveToDiskAndNotify:YES];
    _lastGmapsCheckEpoch = 0.0;
    [self refreshStatusAndLogs];
}

- (void)promptExactExp2HNormalPrice {
    if (!_cfg.filterExpress2HNormalEnabled || _cfg.rejectAllExpress2HNormal) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Giá Tối Thiểu Express 2H (Người Thường)"
                                                                message:@"Ví dụ gõ 35000 (hoặc gõ tắt 35): Express 2H người thường >= 35.000đ vẫn tự Nhận, dưới mức này sẽ tự bấm [X]"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%ld", (long)self->_cfg.minExpress2HNormalPriceVND];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSInteger val = [ac.textFields.firstObject.text integerValue];
        if (val > 0 && val < 1000) val *= 1000;
        if (val >= 5000 && val <= 1000000) {
            self->_cfg.minExpress2HNormalPriceVND = val;
            [self updateValueLabels];
            [self->_cfg saveToDiskAndNotify:YES];
        }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)stepExp2HShopeePrice:(UIButton *)sender {
    NSInteger next = _cfg.minExpress2HShopeePriceVND + sender.tag;
    _cfg.minExpress2HShopeePriceVND = MAX(5000, MIN(1000000, next));
    [self updateValueLabels];
    [_cfg saveToDiskAndNotify:YES];
    _lastGmapsCheckEpoch = 0.0;
    [self refreshStatusAndLogs];
}

- (void)promptExactExp2HShopeePrice {
    if (!_cfg.filterExpress2HShopeeEnabled || _cfg.rejectAllExpress2HShopee) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Giá Tối Thiểu Express 2H Shopee"
                                                                message:@"Ví dụ gõ 35000 (hoặc gõ tắt 35): Express 2H Shopee >= 35.000đ vẫn tự Nhận (ngoài giờ tối), dưới mức này sẽ tự bấm [X]"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%ld", (long)self->_cfg.minExpress2HShopeePriceVND];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSInteger val = [ac.textFields.firstObject.text integerValue];
        if (val > 0 && val < 1000) val *= 1000;
        if (val >= 5000 && val <= 1000000) {
            self->_cfg.minExpress2HShopeePriceVND = val;
            [self updateValueLabels];
            [self->_cfg saveToDiskAndNotify:YES];
        }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)stepExp2HShopeeNightStart:(UIButton *)sender {
    NSInteger next = ((_cfg.express2HShopeeNightStartMin + sender.tag) % 1440 + 1440) % 1440;
    _cfg.express2HShopeeNightStartMin = next;
    [self updateValueLabels];
    [_cfg saveToDiskAndNotify:YES];
    [self refreshStatusAndLogs];
}

- (void)stepExp2HShopeeNightEnd:(UIButton *)sender {
    NSInteger next = ((_cfg.express2HShopeeNightEndMin + sender.tag) % 1440 + 1440) % 1440;
    _cfg.express2HShopeeNightEndMin = next;
    [self updateValueLabels];
    [_cfg saveToDiskAndNotify:YES];
    [self refreshStatusAndLogs];
}

- (void)stepExpressExemptPrice:(UIButton *)sender {
    NSInteger next = (sender.tag <= -999999) ? 0 : (_cfg.expressCloserExemptFareVND + sender.tag);
    _cfg.expressCloserExemptFareVND = MAX(0, MIN(500000, next));
    [self updateValueLabels];
    [_cfg saveToDiskAndNotify:YES];
    _lastGmapsCheckEpoch = 0.0;
    [self refreshStatusAndLogs];
}

- (void)promptExactExpressExemptPrice {
    if (!_cfg.expressRejectCloserDropoff) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Mức Miễn Trừ Đơn Express Giá Cao"
                                                                message:@"Đơn Express có cước gốc >= mức này vẫn được Nhận dù Giao < Nhận. Gõ 0 để hủy mọi giá (VD: 50 hoặc 50000)."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%ld", (long)self->_cfg.expressCloserExemptFareVND];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSInteger val = [ac.textFields.firstObject.text integerValue];
        if (val > 0 && val < 1000) val *= 1000;
        if (val >= 0 && val <= 1000000) {
            self->_cfg.expressCloserExemptFareVND = val;
            [self updateValueLabels];
            [self->_cfg saveToDiskAndNotify:YES];
        }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)promptExactBikePrice {
    if (!_cfg.filterBikeEnabled || _cfg.rejectAllBike) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Mức Giá Tối Thiểu Đơn Bike"
                                                                message:@"Ví dụ gõ 50000 (hoặc gõ tắt 50): Đơn Bike từ 50.000đ trở lên vẫn tự Nhận, dưới 50.000đ sẽ tự bấm [X]"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%ld", (long)self->_cfg.minBikePriceVND];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSInteger val = [ac.textFields.firstObject.text integerValue];
        if (val > 0 && val < 1000) val *= 1000;
        if (val >= 5000 && val <= 1000000) {
            self->_cfg.minBikePriceVND = val;
            [self updateValueLabels];
            [self->_cfg saveToDiskAndNotify:YES];
        }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)stepFoodPrice:(UIButton *)sender {
    NSInteger next = _cfg.minFoodPriceVND + sender.tag;
    _cfg.minFoodPriceVND = MAX(5000, MIN(500000, next));
    [self updateValueLabels];
    [_cfg saveToDiskAndNotify:YES];
    _lastGmapsCheckEpoch = 0.0;
    [self refreshStatusAndLogs];
}

- (void)promptExactFoodPrice {
    if (_cfg.rejectAllFood) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Mức Giá Tối Thiểu Green Food"
                                                                message:@"Ví dụ gõ 25000 (hoặc gõ tắt 25): Đơn từ 25.000đ trở lên sẽ tự Nhận, dưới 25.000đ sẽ tự bấm X"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.text = [NSString stringWithFormat:@"%ld", (long)self->_cfg.minFoodPriceVND];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSInteger val = [ac.textFields.firstObject.text integerValue];
        if (val > 0 && val < 1000) val *= 1000;
        if (val >= 5000 && val <= 1000000) {
            self->_cfg.minFoodPriceVND = val;
            [self updateValueLabels];
            [self->_cfg saveToDiskAndNotify:YES];
        }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)openKeywordEditorTapped:(UIButton *)sender {
    NSInteger modeTag = sender.tag; // 1 = Mall, 2 = Chain, 3 = Express Note
    UIViewController *editorVC = [[UIViewController alloc] init];
    if (modeTag == 1) {
        editorVC.title = @"Từ Khóa TTTM / Tầng Hầm";
    } else if (modeTag == 2) {
        editorVC.title = @"Từ Khóa Chuỗi Quán Đông";
    } else {
        editorVC.title = @"Ghi Chú Cấm Đơn Gửi Hàng";
    }
    editorVC.view.backgroundColor = [UIColor colorWithRed:0.08 green:0.09 blue:0.12 alpha:1.0];

    UILabel *hint = [[UILabel alloc] init];
    hint.translatesAutoresizingMaskIntoConstraints = NO;
    hint.numberOfLines = 0;
    hint.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightRegular];
    hint.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    hint.text = (modeTag == 3)
        ? @"Ngăn cách các cụm từ bằng dấu phẩy (,). Không phân biệt chữ hoa/thường hay có dấu/không dấu. CHỈ quét trong phần Ghi chú đơn hàng (address_note), tuyệt đối KHÔNG quét tên điểm nhận/gửi:"
        : @"Ngăn cách các từ khóa bằng dấu phẩy (,). Không phân biệt chữ hoa/thường hay có dấu/không dấu. Chỉ quét trên Điểm nhận:";
    [editorVC.view addSubview:hint];

    UITextView *tv = [[UITextView alloc] init];
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    tv.backgroundColor = [UIColor colorWithRed:0.14 green:0.15 blue:0.19 alpha:1.0];
    tv.textColor = [UIColor whiteColor];
    tv.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
    tv.layer.cornerRadius = 10;
    tv.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tv.autocorrectionType = UITextAutocorrectionTypeNo;
    if (modeTag == 1) {
        tv.text = _cfg.foodMallKeywords ?: kDefaultFoodMallKeywords;
    } else if (modeTag == 2) {
        tv.text = _cfg.foodChainKeywords ?: kDefaultFoodChainKeywords;
    } else {
        tv.text = _cfg.expressBlockedNoteKeywords ?: kDefaultExpressBlockedNotes;
    }
    [editorVC.view addSubview:tv];

    UIButton *resetDefaultBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    resetDefaultBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [resetDefaultBtn setTitle:@"Khôi Phục Danh Sách Gốc Mặc Định" forState:UIControlStateNormal];
    [resetDefaultBtn setTitleColor:[UIColor systemOrangeColor] forState:UIControlStateNormal];
    resetDefaultBtn.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
    [self configureResponsiveButton:resetDefaultBtn];
    [editorVC.view addSubview:resetDefaultBtn];

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:editorVC];
    nav.navigationBar.barStyle = UIBarStyleBlack;
    nav.navigationBar.tintColor = [UIColor systemTealColor];

    __weak typeof(self) weakSelf = self;
    UIAction *cancelAct = [UIAction actionWithTitle:@"Hủy" image:nil identifier:nil handler:^(__kindof UIAction *action) {
        [nav dismissViewControllerAnimated:YES completion:nil];
    }];
    UIAction *saveAct = [UIAction actionWithTitle:@"Lưu" image:nil identifier:nil handler:^(__kindof UIAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf) {
            NSString *cleaned = [tv.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (modeTag == 1) {
                strongSelf->_cfg.foodMallKeywords = cleaned;
            } else if (modeTag == 2) {
                strongSelf->_cfg.foodChainKeywords = cleaned;
            } else {
                strongSelf->_cfg.expressBlockedNoteKeywords = (cleaned.length > 0) ? cleaned : kDefaultExpressBlockedNotes;
            }
            [strongSelf->_cfg saveToDiskAndNotify:YES];
        }
        [nav dismissViewControllerAnimated:YES completion:nil];
    }];
    NSString *defaultTextForMode = (modeTag == 1)
        ? kDefaultFoodMallKeywords
        : ((modeTag == 2) ? kDefaultFoodChainKeywords : kDefaultExpressBlockedNotes);
    UIAction *resetAct = [UIAction actionWithTitle:@"Mặc định gốc" image:nil identifier:nil handler:^(__kindof UIAction *action) {
        tv.text = defaultTextForMode;
    }];
    UIAction *resetBtnAct = [UIAction actionWithHandler:^(__kindof UIAction *action) {
        tv.text = defaultTextForMode;
    }];
    UIAction *hideKbAct = [UIAction actionWithTitle:@"Ẩn bàn phím" image:nil identifier:nil handler:^(__kindof UIAction *action) {
        [tv resignFirstResponder];
    }];
    [resetDefaultBtn addAction:resetBtnAct forControlEvents:UIControlEventTouchUpInside];

    UIToolbar *kbBar = [[UIToolbar alloc] initWithFrame:CGRectMake(0, 0, 375, 42)];
    kbBar.barStyle = UIBarStyleBlack;
    kbBar.tintColor = [UIColor systemTealColor];
    kbBar.items = @[
        [[UIBarButtonItem alloc] initWithPrimaryAction:resetAct],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemFlexibleSpace target:nil action:nil],
        [[UIBarButtonItem alloc] initWithPrimaryAction:hideKbAct]
    ];
    tv.inputAccessoryView = kbBar;

    editorVC.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithPrimaryAction:cancelAct];
    editorVC.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithPrimaryAction:saveAct];

    UILayoutGuide *g = editorVC.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [hint.topAnchor constraintEqualToAnchor:g.topAnchor constant:10],
        [hint.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:14],
        [hint.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-14],
        [tv.topAnchor constraintEqualToAnchor:hint.bottomAnchor constant:8],
        [tv.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:14],
        [tv.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-14],
        [tv.heightAnchor constraintEqualToConstant:168],
        [resetDefaultBtn.topAnchor constraintEqualToAnchor:tv.bottomAnchor constant:10],
        [resetDefaultBtn.leadingAnchor constraintGreaterThanOrEqualToAnchor:g.leadingAnchor constant:14],
        [resetDefaultBtn.trailingAnchor constraintLessThanOrEqualToAnchor:g.trailingAnchor constant:-14],
        [resetDefaultBtn.centerXAnchor constraintEqualToAnchor:g.centerXAnchor]
    ]];

    [self presentViewController:nav animated:YES completion:^{
        [tv becomeFirstResponder];
    }];
}

#pragma mark - Driver App Picker & Kill/Relaunch Test

- (void)pickDriverAppTapped:(UIButton *)sender {
    sender.enabled = NO;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSArray<InstalledAppInfo *> *apps = listInstalledUserApps();
        dispatch_async(dispatch_get_main_queue(), ^{
            sender.enabled = YES;
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.presentedViewController) return;

            UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Chọn App Tài Xế Trên Máy"
                                                                           message:@"Chọn đúng ứng dụng Xanh SM Bác Tài để dùng cho tính năng Tự động Kill & Mở lại"
                                                                    preferredStyle:UIAlertControllerStyleActionSheet];
            for (InstalledAppInfo *app in apps) {
                NSString *title = [NSString stringWithFormat:@"%@ (%@)", app.displayName, app.bundleID];
                [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                    __strong typeof(weakSelf) innerSelf = weakSelf;
                    if (!innerSelf) return;
                    innerSelf->_cfg.driverAppBundleID    = app.bundleID;
                    innerSelf->_cfg.driverAppExecName    = app.executableName;
                    innerSelf->_cfg.driverAppDisplayName = app.displayName;
                    [innerSelf updateValueLabels];
                    [innerSelf->_cfg saveToDiskAndNotify:YES];
                }]];
            }
            [sheet addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];
            UIPopoverPresentationController *pop = sheet.popoverPresentationController;
            if (pop) {
                pop.sourceView = sender ?: strongSelf.view;
                pop.sourceRect = sender ? sender.bounds : CGRectMake(CGRectGetMidX(strongSelf.view.bounds), CGRectGetMidY(strongSelf.view.bounds), 1, 1);
            }
            [strongSelf presentViewController:sheet animated:YES completion:nil];
        });
    });
}

- (void)testKillAndRelaunchTapped {
    NSString *bid  = _cfg.driverAppBundleID;
    NSString *exec = _cfg.driverAppExecName;
    NSString *name = _cfg.driverAppDisplayName ?: @"Xanh SM";
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        BOOL killed = killAppByBundleIDAndExec(bid, exec);
        appendDaemonLog(@"[TEST] %@ App Tài xế (%@), sẽ tự mở lại sau 3 giây...",
                        killed ? @"Đã Kill sạch" : @"Đã gửi lệnh đóng", name);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshStatusAndLogs];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            BOOL launched = launchAppByBundleID(bid);
            appendDaemonLog(@"[TEST] %@ lại App Tài xế (%@).",
                            launched ? @"Đã tự mở" : @"Không mở được", name);
        });
    });
}

#pragma mark - Navigation Relay Bridge Actions (Card 3)

- (void)showQuickAlert:(NSString *)title message:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title
                                                                message:msg
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)restoreGoogleMapsIconTapped:(UIButton *)sender {
    sender.enabled = NO;
    triggerHapticFeedback(NO);
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0), ^{
        BOOL ok = forceRestoreGoogleMapsIconNow();
        NSString *gmapsPath = findLocalGoogleMapsBundlePath();
        dispatch_async(dispatch_get_main_queue(), ^{
            sender.enabled = YES;
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf->_lastGmapsCheckEpoch = 0.0;
            [strongSelf refreshStatusAndLogs];
            if (gmapsPath.length > 0) {
                triggerHapticFeedback(YES);
                [strongSelf showQuickAlert:@"Đã Khôi Phục Icon Google Maps!"
                                   message:[NSString stringWithFormat:@"Đã đăng ký lại nguyên vẹn Google Maps (%@) lên màn hình chính iPhone 8 (trạng thái: %@).\nTừ bản v5.0.7 trở đi, icon Google Maps sẽ luôn hiển thị 100%% trên màn hình chính mà không bao giờ bị ẩn nữa!",
                                            [gmapsPath lastPathComponent],
                                            ok ? @"Thành công" : @"Đã làm mới LaunchServices"]];
            } else {
                [strongSelf showQuickAlert:@"Không Tìm Thấy Bộ Cài Google Maps"
                                   message:@"Không tìm thấy thư mục Maps.app trong /var/containers/Bundle/Application. Nếu bạn đã xóa hẳn Google Maps trước đó, hãy tải lại từ App Store."];
            }
        });
    });
}

- (void)copyMapViewerLinkTapped {
    NSString *url = buildMapRelayViewerURLString(_cfg.mapRelayTopic);
    [UIPasteboard generalPasteboard].string = url;
    triggerHapticFeedback(NO);
    [self showQuickAlert:@"Đã Copy Link Màn Phụ"
                 message:[NSString stringWithFormat:@"Đã chép:\n%@\n\nDán link này vào trình duyệt trên máy thứ 2 (hoặc đưa Cam máy thứ 2 quét thẳng mã QR ở trên) là xong!", url]];
}

- (void)editMapTopicTapped {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Mã Kênh Bắn Map Riêng"
                                                                message:@"Đặt mã bí mật riêng (chữ, số, gạch ngang) hoặc bấm Tạo Mã Mới để đổi kênh khác:"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.text = self->_cfg.mapRelayTopic;
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Tạo Mã Ngẫu Nhiên" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        self->_cfg.mapRelayTopic = generateRandomMapRelayTopic();
        [self updateValueLabels];
        [self->_cfg saveToDiskAndNotify:YES];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu Mã" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        self->_cfg.mapRelayTopic = sanitizeMapRelayTopic(ac.textFields.firstObject.text);
        [self updateValueLabels];
        [self->_cfg saveToDiskAndNotify:YES];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)testMapRelayTapped {
    triggerHapticFeedback(NO);
    __weak typeof(self) weakSelf = self;
    enqueueAndTriggerMapRelayFromURLString(@"comgooglemaps://?daddr=21.028511,105.804817&directionsmode=driving",
                                           @"TestUI",
                                           NO,
                                           ^(BOOL ok, NSString *detail) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf refreshStatusAndLogs];
        [strongSelf showQuickAlert:(ok ? @"Đã Bắn Thử Thành Công!" : @"Chưa Bắn Được Map")
                           message:(ok
                                    ? [NSString stringWithFormat:@"Tọa độ mẫu (%@) đã nổ sang kênh %@.\nNhìn sang màn máy thứ 2 kiểm tra Google Maps nhảy luôn!", detail ?: @"21.028511,105.804817", strongSelf->_cfg.mapRelayTopic]
                                    : [NSString stringWithFormat:@"Chi tiết: %@", detail ?: @"Kiểm tra lại kết nối mạng"])];
    });
}

- (void)relayClipboardTapped {
    NSString *clip = [[UIPasteboard generalPasteboard].string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clip.length < 3) {
        [self showQuickAlert:@"Clipboard Đang Trống"
                     message:@"Hãy copy địa chỉ hoặc tọa độ trước rồi bấm nút này để bắn sang máy thứ 2."];
        return;
    }
    triggerHapticFeedback(NO);
    NSString *wrapped = clip;
    if ([clip rangeOfString:@"://"].location == NSNotFound) {
        NSMutableCharacterSet *cs = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
        [cs removeCharactersInString:@":/?#[]@!$&'()*+,;="];
        NSString *enc = [clip stringByAddingPercentEncodingWithAllowedCharacters:cs] ?: clip;
        wrapped = [NSString stringWithFormat:@"comgooglemaps://?daddr=%@&directionsmode=driving", enc];
    }
    __weak typeof(self) weakSelf = self;
    enqueueAndTriggerMapRelayFromURLString(wrapped, @"Clipboard", NO, ^(BOOL ok, NSString *detail) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf refreshStatusAndLogs];
        [strongSelf showQuickAlert:(ok ? @"Đã Bắn Từ Clipboard!" : @"Lỗi Bắn Clipboard")
                           message:(detail ?: clip)];
    });
}

- (void)editBarkKeyTapped {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Cấu Hình Bark (iPhone Nhận Map 0.2s)"
                                                                message:@"Dán nguyên đường link copy từ app Bark (ví dụ https://api.day.app/AbCdEf.../...) hoặc chỉ mã Key 22 ký tự đều được — App sẽ tự tách chuẩn:"
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.placeholder = @"https://api.day.app/Key... hoặc mã Key";
        tf.text = self->_cfg.mapRelayBarkKey ?: @"";
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Dán Từ Clipboard & Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *clip = [UIPasteboard generalPasteboard].string ?: @"";
        NSString *clean = sanitizeBarkKeyOrURL(clip);
        if (clean.length < 6) {
            [self showQuickAlert:@"Clipboard Chưa Có Key Bark"
                         message:@"Hãy copy link hoặc mã Key từ app Bark trước khi bấm Dán."];
            return;
        }
        self->_cfg.mapRelayBarkKey = clean;
        [self updateValueLabels];
        [self->_cfg saveToDiskAndNotify:YES];
        triggerHapticFeedback(YES);
        [self showQuickAlert:@"Đã Lưu Key Bark!"
                     message:[NSString stringWithFormat:@"Đã gắn Key Bark: %@\nTừ giờ bấm 'Điều hướng' sẽ nổ thông báo Bark sang iPhone 2 trong 0.2 giây!", clean]];
    }]];
    if (_cfg.mapRelayBarkKey.length > 0) {
        [ac addAction:[UIAlertAction actionWithTitle:@"Xóa Key Bark" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            self->_cfg.mapRelayBarkKey = @"";
            [self updateValueLabels];
            [self->_cfg saveToDiskAndNotify:YES];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu Key" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *raw = ac.textFields.firstObject.text ?: @"";
        NSString *clean = sanitizeBarkKeyOrURL(raw);
        self->_cfg.mapRelayBarkKey = clean;
        [self updateValueLabels];
        [self->_cfg saveToDiskAndNotify:YES];
        if (clean.length >= 6) {
            triggerHapticFeedback(YES);
        }
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)pullBarkKeyFromPeerTapped:(UIButton *)sender {
    sender.enabled = NO;
    triggerHapticFeedback(NO);
    NSString *topic = _cfg.mapRelayTopic;
    __weak typeof(self) weakSelf = self;
    fetchBarkKeyFromNtfyTopicAsync(topic, ^(NSString *foundBarkKey, NSString *detail) {
        sender.enabled = YES;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (foundBarkKey.length >= 6) {
            strongSelf->_cfg.mapRelayBarkKey = foundBarkKey;
            [strongSelf updateValueLabels];
            [strongSelf->_cfg saveToDiskAndNotify:YES];
            triggerHapticFeedback(YES);
            [strongSelf showQuickAlert:@"Đã Hút Key Bark Thành Công!"
                               message:[NSString stringWithFormat:@"Đã tự động lấy Key Bark (%@) từ iPhone 2 gửi sang!\nBấm 'Bắn Thử Map Ngay' để test nổ 0.2s.", foundBarkKey]];
        } else {
            [strongSelf showQuickAlert:@"Chưa Tìm Thấy Key Bark"
                               message:(detail ?: @"Chưa thấy Key Bark trên kênh này.")];
        }
    });
}

#pragma mark - Screenshot Coordinate Picker (4 Pins)

- (void)openScreenshotPicker {
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypePhotoLibrary]) {
        [self showQuickAlert:@"Không Mở Được Thư Viện Ảnh"
                     message:@"Thiết bị hiện không cho phép truy cập Thư viện ảnh."];
        return;
    }
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.sourceType = UIImagePickerControllerSourceTypePhotoLibrary;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey,id> *)info {
    UIImage *img = info[UIImagePickerControllerOriginalImage];
    [picker dismissViewControllerAnimated:YES completion:^{
        if (!img) return;
        CoordinatePickerViewController *vc = [[CoordinatePickerViewController alloc] initWithScreenshot:img
                                                                                                 config:self->_cfg
                                                                                                 onSave:^(CGPoint closePt, CGPoint acceptPt, CGPoint offlinePt, CGPoint onlinePt) {
            self->_cfg.coordMode      = CoordModeFixedManual;
            self->_cfg.manualCloseX   = round(closePt.x);
            self->_cfg.manualCloseY   = round(closePt.y);
            self->_cfg.manualAcceptX  = round(acceptPt.x);
            self->_cfg.manualAcceptY  = round(acceptPt.y);
            self->_cfg.manualOfflineX = round(offlinePt.x);
            self->_cfg.manualOfflineY = round(offlinePt.y);
            self->_cfg.manualOnlineX  = round(onlinePt.x);
            self->_cfg.manualOnlineY  = round(onlinePt.y);
            [self syncUIFromConfig];
            [self->_cfg saveToDiskAndNotify:YES];
        }];
        [self presentViewController:vc animated:YES completion:nil];
    }];
}

#pragma mark - Live Status, Map Relay & Logs

- (void)skipPauseTapped {
    notify_post(kNotifySkipPause);
}

- (void)diagCaptureTapped {
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        if (getRunningDaemonPID() <= 0) {
            startFilterDaemonIfNeeded();
        }
        notify_post(kNotifyDiagCapture);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshStatusAndLogs];
        });
    });
}

- (void)forceRestartDaemonTapped {
    _cfg.masterEnabled = YES;
    _swMaster.on = YES;
    [_cfg saveToDiskAndNotify:NO];
    _lastAutoHealEpoch = [[NSDate date] timeIntervalSince1970];
    triggerHapticFeedback(NO);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        forceRestartFilterDaemon();
        appendDaemonLog(@"[HỆ THỐNG] Đã khởi động làm mới sạch Lõi Ngầm v%@!", kCurrentDaemonVersion);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshStatusAndLogs];
        });
    });
}

- (void)promptSyncARCountsTapped {
    RuntimeDaemonState *st = [RuntimeDaemonState loadState];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Khớp Số Tỉ Lệ Nhận (AR)"
                                                                message:@"Nhập số đơn Đã Nhận và Đã Hủy [X] thực tế trong ngày (hoặc chu kỳ hiện tại trên Xanh SM) để AR Guard bám chuẩn 100%."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.placeholder = @"Số đơn đã Nhận (VD: 12)";
        tf.text = [NSString stringWithFormat:@"%ld", (long)st.statAcceptedCount];
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.keyboardType = UIKeyboardTypeNumberPad;
        tf.placeholder = @"Số đơn đã Hủy [X] (VD: 6)";
        tf.text = [NSString stringWithFormat:@"%ld", (long)st.statRejectedCount];
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Khớp ngay" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSInteger acc = MAX(0, [ac.textFields[0].text integerValue]);
        NSInteger rej = MAX(0, [ac.textFields[1].text integerValue]);
        RuntimeDaemonState *cur = [RuntimeDaemonState loadState];
        cur.statAcceptedCount     = acc;
        cur.statRejectedCount     = rej;
        cur.arRecoveryActive      = NO;
        cur.arServerPct           = -1.0;
        cur.arServerSyncEpoch     = 0.0;
        cur.arServerRank          = @"";
        cur.arUnlockNotifiedToday = (acc >= 3);
        cur.arTrackingDateYMD     = LocalCalendarDateYMDForEpoch([[NSDate date] timeIntervalSince1970], nil);
        [cur saveStateAndNotify:NO];
        notify_post(kNotifySyncARStats);
        [self refreshStatusAndLogs];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)resetStatsTapped {
    RuntimeDaemonState *st = [RuntimeDaemonState loadState];
    st.statAcceptedCount     = 0;
    st.statRejectedCount     = 0;
    st.arRecoveryActive      = NO;
    st.arRecoveryTier        = ARRecoveryTierNormal;
    st.arEffectivePct        = -1.0;
    st.arServerPct           = -1.0;
    st.arServerSyncEpoch     = 0.0;
    st.arServerRank          = @"";
    st.arUnlockNotifiedToday = NO;
    st.arTrackingDateYMD     = LocalCalendarDateYMDForEpoch([[NSDate date] timeIntervalSince1970], nil);
    [st saveStateAndNotify:NO];
    notify_post(kNotifyResetCounters);
    [self refreshStatusAndLogs];
}

- (void)openFullLogViewer {
    FullLogViewerViewController *vc = [[FullLogViewerViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    nav.navigationBar.barStyle = UIBarStyleBlack;
    nav.navigationBar.tintColor = [UIColor systemTealColor];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)promptTelegramCredentials {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Cấu Hình Bot Telegram"
                                                                message:@"Nhập Bot Token lấy từ @BotFather và Chat ID (DM cá nhân hoặc ID Group có dấu trừ phía trước)."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Bot Token (VD: 7123456:AAH...)";
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.text = self->_cfg.telegramBotToken ?: @"";
    }];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.placeholder = @"Chat ID (VD: 123456789 hoặc -100123...)";
        tf.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        tf.text = self->_cfg.telegramChatId ?: @"";
    }];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Lưu" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *t = [ac.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *c = [ac.textFields[1].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        self->_cfg.telegramBotToken = t ?: @"";
        self->_cfg.telegramChatId   = c ?: @"";
        [self updateValueLabels];
        [self->_cfg saveToDiskAndNotify:YES];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)testTelegramTapped {
    NSString *html = [NSString stringWithFormat:@"✅ <b>PinNhietDo v%@</b> kết nối Telegram thành công!\nChế độ: <b>%@</b> • Pacing >= 3.5s/tin (0%% rate limit).",
                      kCurrentDaemonVersion,
                      (_cfg.telegramLogMode == 0 ? @"Chỉ Thẻ Đơn" : @"Full Mọi Thứ (Gom 6s)")];
    [[TelegramLogRelay sharedRelay] sendOneShotHTML:html config:_cfg completion:^(BOOL ok, NSString *detail) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertController *res = [UIAlertController alertControllerWithTitle:(ok ? @"Test Thành Công!" : @"Test Thất Bại")
                                                                         message:(detail ?: @"")
                                                                  preferredStyle:UIAlertControllerStyleAlert];
            [res addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:res animated:YES completion:nil];
        });
    }];
}

- (void)sendTodayFullLogToTelegramTapped {
    NSString *today = LocalCalendarDateYMDForEpoch(0.0, nil);
    [[TelegramLogRelay sharedRelay] sendDailyLogsForDateYMD:today
                                                summaryLine:[NSString stringWithFormat:@"Xuất tay từ PinNhietDo v%@", kCurrentDaemonVersion]
                                                     config:_cfg
                                                 completion:^(BOOL ok, NSString *detail) {
        dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertController *res = [UIAlertController alertControllerWithTitle:(ok ? @"Đã Gửi File Full Log!" : @"Gửi File Thất Bại")
                                                                         message:(detail ?: @"")
                                                                  preferredStyle:UIAlertControllerStyleAlert];
            [res addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
            [self presentViewController:res animated:YES completion:nil];
        });
    }];
}

- (void)clearLogsTapped {
    clearDaemonLogs();
    _lastLogMtimeSec = 0;
    _lastLogMtimeNsec = 0;
    _lastLogFileSize = -1;
    [self refreshStatusAndLogs];
}

- (void)refreshStatusAndLogs {
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) {
        return;
    }
    pid_t wkPid = getRunningDaemonPID();
    pid_t wdPid = getRunningWatchdogPID();
    RuntimeDaemonState *st = [RuntimeDaemonState loadState];
    double now = [[NSDate date] timeIntervalSince1970];

    NSString *midnightResetMsg = nil;
    if (ApplyDailyMidnightResetToState(st, _cfg, now, nil, &midnightResetMsg)) {
        if (midnightResetMsg.length > 0) {
            appendDaemonLog(@"%@", midnightResetMsg);
        }
        [st saveStateAndNotify:NO];
        if (wkPid > 0) {
            notify_post(kNotifyResetCounters);
        }
    }

    BOOL heartbeatStale = (st.workerHeartbeatEpoch > 0.0 && fabs(now - st.workerHeartbeatEpoch) > 24.0);
    BOOL versionMismatch = (st.daemonVersion.length > 0 && ![st.daemonVersion isEqualToString:kCurrentDaemonVersion]);
    BOOL needsAutoHeal = (wkPid <= 0 || wdPid <= 0 || heartbeatStale || versionMismatch);

    if (_cfg.masterEnabled && needsAutoHeal && (now - _lastAutoHealEpoch) > 5.0) {
        _lastAutoHealEpoch = now;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            startFilterDaemonIfNeeded();
            dispatch_async(dispatch_get_main_queue(), ^{
                [self refreshStatusAndLogs];
            });
        });
    }

    if (wkPid > 0 && _cfg.masterEnabled && !heartbeatStale) {
        _daemonStatusLabel.text = [NSString stringWithFormat:@"● BẤT TỬ v%@ (WD:%d | WK:%d)%@%@",
                                   kCurrentDaemonVersion, wdPid, wkPid,
                                   _cfg.smartCoolMode ? @" [MÁT-2GB]" : @"",
                                   _cfg.dryRunMode ? @" [THỬ]" : @""];
        _daemonStatusLabel.textColor = [UIColor systemGreenColor];
    } else if (_cfg.masterEnabled) {
        _daemonStatusLabel.text = [NSString stringWithFormat:@"● ĐANG TỰ CHỮA LÀNH LÕI NGẦM v%@ (WD:%d | WK:%d)...", kCurrentDaemonVersion, wdPid, wkPid];
        _daemonStatusLabel.textColor = [UIColor systemYellowColor];
    } else {
        _daemonStatusLabel.text = @"○ LÕI NGẦM ĐANG TẮT";
        _daemonStatusLabel.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    }

    if (st.pauseEndEpoch > now && (wkPid > 0 || wdPid > 0) && _cfg.masterEnabled) {
        int rem = (int)ceil(st.pauseEndEpoch - now);
        _phaseLabel.text = [NSString stringWithFormat:@"ĐANG NGHỈ XẢ ĐƠN FOOD — Tự bật lại sau: %02d:%02d", rem / 60, rem % 60];
        _skipPauseBtn.hidden = NO;
    } else {
        _phaseLabel.text = [NSString stringWithFormat:@"Trạng thái: %@", st.phaseDescription ?: @"Đang canh đơn"];
        _skipPauseBtn.hidden = YES;
    }

    if (st.lastRelayedEpoch > 0.0 && st.lastRelayedSummary.length > 0) {
        int ago = MAX(0, (int)llround(now - st.lastRelayedEpoch));
        NSString *agoStr = (ago < 60)
            ? [NSString stringWithFormat:@"%ds trước", ago]
            : [NSString stringWithFormat:@"%dp trước", ago / 60];
        _lastMapRelayLabel.text = [NSString stringWithFormat:@"Bắn Map gần nhất (%@): %@", agoStr, st.lastRelayedSummary];
        _lastMapRelayLabel.textColor = [UIColor colorWithRed:0.35 green:0.95 blue:0.78 alpha:1.0];
    } else {
        _lastMapRelayLabel.text = @"Bắn Map: Sẵn sàng hứng nút 'Điều hướng' từ Xanh SM";
        _lastMapRelayLabel.textColor = [UIColor colorWithWhite:0.72 alpha:1.0];
    }

    if (!_gmapsCheckInFlight && (_lastGmapsCheckEpoch == 0.0 || (now - _lastGmapsCheckEpoch) >= 5.0)) {
        _gmapsCheckInFlight = YES;
        _lastGmapsCheckEpoch = now;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
            BOOL installed = isGoogleMapsInstalledOnDevice();
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf->_cachedGmapsInstalled = installed;
                strongSelf->_gmapsCheckInFlight = NO;
                BOOL relayActive = (strongSelf->_cfg.masterEnabled && strongSelf->_cfg.mapRelayEnabled);
                if (relayActive) {
                    if (installed) {
                        strongSelf->_lblGmapsStatus.text = @"CHẾ ĐỘ BẮN MAP SANG MÁY 2 ĐANG BẬT:\nIcon Google Maps vẫn hiển thị 100% ngoài màn hình chính iPhone 8 để mở tay bất cứ lúc nào. Khi bấm 'Điều hướng' trong Green SM (vn.gsm.md), tọa độ sẽ bắn thẳng sang máy thứ 2 trong 0.2s!";
                    } else {
                        strongSelf->_lblGmapsStatus.text = @"CHẾ ĐỘ BẮN MAP SANG MÁY 2 ĐANG BẬT:\nBấm 'Điều hướng' trong Green SM (vn.gsm.md) sẽ bắn thẳng tọa độ sang máy thứ 2 trong 0.2s!";
                    }
                    strongSelf->_lblGmapsStatus.textColor = [UIColor systemGreenColor];
                } else {
                    if (installed) {
                        strongSelf->_lblGmapsStatus.text = @"ĐANG DÙNG GOOGLE MAPS TRỰC TIẾP TRÊN IPHONE 8:\nIcon Google Maps hiển thị bình thường ngoài màn hình chính & bấm 'Điều hướng' trong Green SM sẽ mở thẳng Google Maps ngay trên chiếc iPhone 8 này!";
                        strongSelf->_lblGmapsStatus.textColor = [UIColor colorWithRed:0.35 green:0.88 blue:1.0 alpha:1.0];
                    } else {
                        strongSelf->_lblGmapsStatus.text = @"Đang TẮT Bắn Map (Máy này hiện chưa cài app Google Maps).";
                        strongSelf->_lblGmapsStatus.textColor = [UIColor systemOrangeColor];
                    }
                }
            });
        });
    } else if (_lblGmapsStatus.text.length == 0) {
        _lblGmapsStatus.text = @"Đang kiểm tra trạng thái app Google Maps trên máy...";
        _lblGmapsStatus.textColor = [UIColor colorWithWhite:0.75 alpha:1.0];
    }

    NSInteger totOrders = MAX(0, st.statAcceptedCount) + MAX(0, st.statRejectedCount);
    double dispAR = (st.arEffectivePct >= 0.0)
        ? st.arEffectivePct
        : (totOrders > 0 ? (100.0 * (double)MAX(0, st.statAcceptedCount) / (double)totOrders) : -1.0);
    NSString *arBadge = @"";
    if (_cfg.arGuardEnabled) {
        if (st.arRecoveryTier == ARRecoveryTierSoftAllClean) {
            arBadge = @" [CỨU AR GẤP]";
            _statsLabel.textColor = [UIColor colorWithRed:1.0 green:0.42 blue:0.35 alpha:1.0];
        } else if (st.arRecoveryTier == ARRecoveryTierSoftBike) {
            arBadge = @" [CỨU AR BIKE]";
            _statsLabel.textColor = [UIColor systemYellowColor];
        } else {
            arBadge = @" [AR AN TOÀN]";
            _statsLabel.textColor = [UIColor colorWithRed:0.42 green:0.95 blue:0.65 alpha:1.0];
        }
    } else {
        _statsLabel.textColor = [UIColor colorWithWhite:0.88 alpha:1.0];
    }
    NSString *arPctStr = (dispAR >= 0.0) ? [NSString stringWithFormat:@"%.1f%%", dispAR] : @"--";
    BOOL on50Cliff = (_cfg.arGuardEnabled && _cfg.arHardFloor50Protect &&
                      MAX(0, st.statAcceptedCount) < (MAX(0, st.statRejectedCount) + 1));
    NSString *cliffTag = (on50Cliff && totOrders > 0) ? @" [VÁCH 50%]" : @"";
    NSString *unlockNote = (st.statAcceptedCount < 3)
        ? [NSString stringWithFormat:@"\nMở khóa tắt Tự động nhận: %ld/3 đơn%@",
           (long)MAX(0, st.statAcceptedCount),
           (st.arTrackingDateYMD.length == 10 ? [NSString stringWithFormat:@" (%@)", st.arTrackingDateYMD] : @"")]
        : [NSString stringWithFormat:@"\nĐủ 3đ mở tắt Tự động nhận%@",
           (st.arTrackingDateYMD.length == 10 ? [NSString stringWithFormat:@" (%@)", st.arTrackingDateYMD] : @"")];
    NSString *srvNote = (st.arServerPct >= 0.0)
        ? [NSString stringWithFormat:@" • GSM 3.20: %.1f%%%@",
           st.arServerPct,
           st.arServerRank.length > 0 ? [NSString stringWithFormat:@" (%@)", st.arServerRank] : @""]
        : @"";
    _statsLabel.text = [NSString stringWithFormat:@"Nhận: %ld | Hủy [X]: %ld | AR: %@%@%@%@%@",
                        (long)st.statAcceptedCount,
                        (long)st.statRejectedCount,
                        arPctStr,
                        arBadge,
                        cliffTag,
                        unlockNote,
                        srvNote];

    struct stat logStat;
    BOOL logChanged = YES;
    if (stat([kDaemonLogPath fileSystemRepresentation], &logStat) == 0) {
        if (logStat.st_mtimespec.tv_sec == _lastLogMtimeSec &&
            logStat.st_mtimespec.tv_nsec == _lastLogMtimeNsec &&
            logStat.st_size == _lastLogFileSize &&
            _logTextView.text.length > 0) {
            logChanged = NO;
        } else {
            _lastLogMtimeSec  = logStat.st_mtimespec.tv_sec;
            _lastLogMtimeNsec = logStat.st_mtimespec.tv_nsec;
            _lastLogFileSize  = logStat.st_size;
        }
    }

    if (logChanged) {
        NSString *logs = readDaemonLogs();
        if (![_logTextView.text isEqualToString:logs]) {
            _logTextView.text = logs;
            if (_logTextView.text.length > 10) {
                [_logTextView scrollRangeToVisible:NSMakeRange(_logTextView.text.length - 1, 1)];
            }
        }
    }
}

@end
