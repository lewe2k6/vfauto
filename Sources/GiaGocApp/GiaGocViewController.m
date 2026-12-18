#import "GiaGocViewController.h"
#import "GiaGocConfig.h"
#import <notify.h>

@interface GiaGocViewController () <UITableViewDataSource, UITableViewDelegate>
@end

@implementation GiaGocViewController {
    GiaGocConfig *_cfg;
    NSArray<NSDictionary *> *_history;
    int _statsNotifyToken;

    UILabel *_lblStatus;
    UILabel *_lblCount;
    UISwitch *_swMaster;
    UISwitch *_swPill;
    UISwitch *_swPopup;
    UILabel *_lblDuration;
    UISlider *_slDuration;
    UISegmentedControl *_segPos;
    UITableView *_tableView;
    UILabel *_lblEmpty;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _cfg = [GiaGocConfig loadFromDisk];
    _history = @[];

    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.06 blue:0.10 alpha:1.0];
    self.title = @"Soi Giá Gốc v1.1.1 (iPhone 6s Lite)";

    [self buildUI];
    [self syncUIFromConfig];
    [self refreshLiveStatusAndHistory];

    if (_cfg.masterEnabled) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            startGiaGocDaemonIfNeeded();
        });
    }

    __weak typeof(self) ws = self;
    notify_register_dispatch(kGiaGocNotifyStats, &_statsNotifyToken, dispatch_get_main_queue(), ^(int token) {
        (void)token;
        [ws refreshLiveStatusAndHistory];
    });
}

- (void)dealloc {
    if (_statsNotifyToken > 0) {
        notify_cancel(_statsNotifyToken);
        _statsNotifyToken = 0;
    }
}

- (void)buildUI {
    UIView *headerCard = [[UIView alloc] init];
    headerCard.translatesAutoresizingMaskIntoConstraints = NO;
    headerCard.backgroundColor = [UIColor colorWithRed:0.08 green:0.12 blue:0.18 alpha:1.0];
    headerCard.layer.cornerRadius = 12.0;
    headerCard.layer.borderWidth = 1.0;
    headerCard.layer.borderColor = [UIColor colorWithRed:0.16 green:0.86 blue:0.56 alpha:0.32].CGColor;
    [self.view addSubview:headerCard];

    UIStackView *st = [[UIStackView alloc] init];
    st.translatesAutoresizingMaskIntoConstraints = NO;
    st.axis = UILayoutConstraintAxisVertical;
    st.spacing = 9.0;
    [headerCard addSubview:st];

    _lblStatus = [[UILabel alloc] init];
    _lblStatus.font = [UIFont monospacedDigitSystemFontOfSize:13.0 weight:UIFontWeightBold];
    _lblStatus.textColor = [UIColor colorWithRed:0.25 green:0.95 blue:0.65 alpha:1.0];
    _lblStatus.numberOfLines = 2;
    [st addArrangedSubview:_lblStatus];

    _lblCount = [[UILabel alloc] init];
    _lblCount.font = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightMedium];
    _lblCount.textColor = [UIColor colorWithWhite:0.78 alpha:1.0];
    _lblCount.numberOfLines = 2;
    [st addArrangedSubview:_lblCount];

    _swMaster = [self addSwitchRowTo:st
                               title:@"Bật Soi Giá Gốc 24/7 (Chạy ngầm)"
                            subtitle:@"Canh FULL đơn (cả Tự động nhận chuyến) • Watchdog 24/7 (~4MB RAM)"
                              action:@selector(masterSwitchChanged)];

    _swPill = [self addSwitchRowTo:st
                             title:@"Hiện Cục Viên Thuốc trên thanh trạng thái"
                          subtitle:@"Góc trên (SOI • N) — 0% CPU, nhìn phát biết app đang hoạt động"
                            action:@selector(optionChanged)];

    _swPopup = [self addSwitchRowTo:st
                              title:@"Bật Popup Giá Gốc TO khi nổ đơn"
                           subtitle:@"Chữ 36pt siêu rõ + mã giảm giá, không chặn tay bấm Nhận/[X]"
                             action:@selector(optionChanged)];

    _lblDuration = [[UILabel alloc] init];
    _lblDuration.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightBold];
    _lblDuration.textColor = [UIColor colorWithRed:1.0 green:0.82 blue:0.30 alpha:1.0];
    [st addArrangedSubview:_lblDuration];

    _slDuration = [[UISlider alloc] init];
    _slDuration.minimumValue = 1.5f;
    _slDuration.maximumValue = 6.0f;
    _slDuration.minimumTrackTintColor = [UIColor colorWithRed:0.15 green:0.84 blue:0.55 alpha:1.0];
    [_slDuration addTarget:self action:@selector(sliderChanged) forControlEvents:UIControlEventValueChanged];
    [_slDuration addTarget:self action:@selector(sliderTouchUp) forControlEvents:(UIControlEventTouchUpInside | UIControlEventTouchUpOutside)];
    [st addArrangedSubview:_slDuration];

    _segPos = [[UISegmentedControl alloc] initWithItems:@[@"Popup Trên", @"Popup Giữa", @"Popup Dưới"]];
    [_segPos addTarget:self action:@selector(optionChanged) forControlEvents:UIControlEventValueChanged];
    [st addArrangedSubview:_segPos];

    UIStackView *btnRow = [[UIStackView alloc] init];
    btnRow.axis = UILayoutConstraintAxisHorizontal;
    btnRow.distribution = UIStackViewDistributionFillEqually;
    btnRow.spacing = 8.0;

    UIButton *testBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [testBtn setTitle:@"Test Popup 3s Ngay" forState:UIControlStateNormal];
    [testBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    testBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
    testBtn.backgroundColor = [UIColor colorWithRed:0.08 green:0.56 blue:0.42 alpha:1.0];
    testBtn.layer.cornerRadius = 9.0;
    [testBtn.heightAnchor constraintEqualToConstant:36.0].active = YES;
    [testBtn addTarget:self action:@selector(testPopupTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton *clearBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    [clearBtn setTitle:@"Xóa Lịch Sử" forState:UIControlStateNormal];
    [clearBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    clearBtn.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightBold];
    clearBtn.backgroundColor = [UIColor colorWithRed:0.48 green:0.18 blue:0.20 alpha:1.0];
    clearBtn.layer.cornerRadius = 9.0;
    [clearBtn.heightAnchor constraintEqualToConstant:36.0].active = YES;
    [clearBtn addTarget:self action:@selector(clearHistoryTapped) forControlEvents:UIControlEventTouchUpInside];

    [btnRow addArrangedSubview:testBtn];
    [btnRow addArrangedSubview:clearBtn];
    [st addArrangedSubview:btnRow];

    UILabel *histHdr = [[UILabel alloc] init];
    histHdr.translatesAutoresizingMaskIntoConstraints = NO;
    histHdr.text = @"LỊCH SỬ ĐƠN VỪA NỔ (50 ĐƠN GẦN NHẤT — CHẠM ĐỂ COPY)";
    histHdr.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightBold];
    histHdr.textColor = [UIColor colorWithWhite:0.58 alpha:1.0];
    [self.view addSubview:histHdr];

    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.backgroundColor = [UIColor clearColor];
    _tableView.separatorColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.rowHeight = 58.0;
    [self.view addSubview:_tableView];

    _lblEmpty = [[UILabel alloc] init];
    _lblEmpty.translatesAutoresizingMaskIntoConstraints = NO;
    _lblEmpty.text = @"Chưa có đơn nào nổ. Bật công tắc trên rồi mở Xanh SM Driver!";
    _lblEmpty.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightMedium];
    _lblEmpty.textColor = [UIColor colorWithWhite:0.55 alpha:1.0];
    _lblEmpty.textAlignment = NSTextAlignmentCenter;
    _lblEmpty.numberOfLines = 2;
    [self.view addSubview:_lblEmpty];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [headerCard.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8.0],
        [headerCard.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:10.0],
        [headerCard.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-10.0],

        [st.topAnchor constraintEqualToAnchor:headerCard.topAnchor constant:10.0],
        [st.bottomAnchor constraintEqualToAnchor:headerCard.bottomAnchor constant:-10.0],
        [st.leadingAnchor constraintEqualToAnchor:headerCard.leadingAnchor constant:11.0],
        [st.trailingAnchor constraintEqualToAnchor:headerCard.trailingAnchor constant:-11.0],

        [histHdr.topAnchor constraintEqualToAnchor:headerCard.bottomAnchor constant:10.0],
        [histHdr.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:14.0],
        [histHdr.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-14.0],

        [_tableView.topAnchor constraintEqualToAnchor:histHdr.bottomAnchor constant:4.0],
        [_tableView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [_lblEmpty.centerXAnchor constraintEqualToAnchor:_tableView.centerXAnchor],
        [_lblEmpty.centerYAnchor constraintEqualToAnchor:_tableView.centerYAnchor constant:-10.0],
        [_lblEmpty.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24.0],
        [_lblEmpty.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24.0],
    ]];
}

- (UISwitch *)addSwitchRowTo:(UIStackView *)stack title:(NSString *)title subtitle:(NSString *)subtitle action:(SEL)action {
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8.0;

    UIStackView *txt = [[UIStackView alloc] init];
    txt.axis = UILayoutConstraintAxisVertical;
    txt.spacing = 2.0;

    UILabel *t = [[UILabel alloc] init];
    t.text = title;
    t.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightBold];
    t.textColor = [UIColor whiteColor];
    t.numberOfLines = 0;

    UILabel *s = [[UILabel alloc] init];
    s.text = subtitle;
    s.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightRegular];
    s.textColor = [UIColor colorWithWhite:0.68 alpha:1.0];
    s.numberOfLines = 0;

    [txt addArrangedSubview:t];
    [txt addArrangedSubview:s];

    UISwitch *sw = [[UISwitch alloc] init];
    sw.onTintColor = [UIColor colorWithRed:0.12 green:0.80 blue:0.52 alpha:1.0];
    [sw setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [sw addTarget:self action:action forControlEvents:UIControlEventValueChanged];

    [row addArrangedSubview:txt];
    [row addArrangedSubview:sw];
    [stack addArrangedSubview:row];
    return sw;
}

- (void)syncUIFromConfig {
    _swMaster.on = _cfg.masterEnabled;
    _swPill.on   = _cfg.statusPillEnabled;
    _swPopup.on  = _cfg.farePopupEnabled;
    _slDuration.value = (float)_cfg.popupDurationSec;
    _segPos.selectedSegmentIndex = (NSInteger)_cfg.popupPosition;
    [self updateDurationLabel];
}

- (void)updateDurationLabel {
    _lblDuration.text = [NSString stringWithFormat:@"Thời gian tự tắt Popup Giá Gốc: %.1f giây", _cfg.popupDurationSec];
}

- (void)refreshLiveStatusAndHistory {
    pid_t wd = getRunningGiaGocWatchdogPID();
    pid_t wk = getRunningGiaGocWorkerPID();
    GiaGocRuntimeState *st = [GiaGocRuntimeState loadState];

    if (_cfg.masterEnabled && wk > 1) {
        _lblStatus.textColor = [UIColor colorWithRed:0.25 green:0.95 blue:0.65 alpha:1.0];
        _lblStatus.text = [NSString stringWithFormat:@"● ĐANG CHẠY 24/7  (Worker PID %d • Watchdog %d)", (int)wk, (int)wd];
    } else if (_cfg.masterEnabled) {
        _lblStatus.textColor = [UIColor systemOrangeColor];
        _lblStatus.text = @"● ĐANG KHỞI ĐỘNG DAEMON 24/7...";
    } else {
        _lblStatus.textColor = [UIColor colorWithWhite:0.62 alpha:1.0];
        _lblStatus.text = @"○ ĐANG TẮT (0 MB RAM)";
    }
    NSString *contLine = (st.containerStatus.length > 0) ? st.containerStatus : @"Đang kiểm tra kết nối Xanh SM Driver...";
    _lblCount.text = [NSString stringWithFormat:@"Đơn đã soi hôm nay (%@): %ld đơn  •  100%% Read-Only\n%@",
                      st.trackingDateYMD ?: @"", (long)st.seenCountToday, contLine];

    _history = loadGiaGocHistoryRecords();
    _lblEmpty.hidden = (_history.count > 0);
    [_tableView reloadData];
}

- (void)masterSwitchChanged {
    _cfg.masterEnabled = _swMaster.isOn;
    [_cfg saveToDiskAndNotify:YES];
    if (_cfg.masterEnabled) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            startGiaGocDaemonIfNeeded();
            usleep(450000);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self refreshLiveStatusAndHistory];
            });
        });
    } else {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            stopGiaGocDaemon();
            usleep(350000);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self refreshLiveStatusAndHistory];
            });
        });
    }
}

- (void)optionChanged {
    _cfg.statusPillEnabled = _swPill.isOn;
    _cfg.farePopupEnabled  = _swPopup.isOn;
    _cfg.popupPosition     = (GiaGocPopupPosition)_segPos.selectedSegmentIndex;
    [_cfg saveToDiskAndNotify:YES];
}

- (void)sliderChanged {
    _cfg.popupDurationSec = roundf(_slDuration.value * 2.0f) / 2.0f;
    [self updateDurationLabel];
}

- (void)sliderTouchUp {
    [_cfg saveToDiskAndNotify:YES];
}

- (void)testPopupTapped {
    if (!_cfg.masterEnabled) {
        _cfg.masterEnabled = YES;
        _swMaster.on = YES;
        [_cfg saveToDiskAndNotify:YES];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            startGiaGocDaemonIfNeeded();
            usleep(600000);
            notify_post(kGiaGocNotifyTestPopup);
            dispatch_async(dispatch_get_main_queue(), ^{
                [self refreshLiveStatusAndHistory];
            });
        });
    } else {
        notify_post(kGiaGocNotifyTestPopup);
    }
}

- (void)clearHistoryTapped {
    clearGiaGocHistoryRecords();
    [self refreshLiveStatusAndHistory];
}

#pragma mark - UITableViewDataSource / Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_history.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"HistCell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"HistCell"];
        cell.backgroundColor = [UIColor clearColor];
        cell.textLabel.font = [UIFont monospacedDigitSystemFontOfSize:13.5 weight:UIFontWeightBold];
        cell.detailTextLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = [UIColor colorWithWhite:0.70 alpha:1.0];
    }
    NSDictionary *r = _history[(NSUInteger)indexPath.row];
    NSInteger orig = [r[@"origFare"] integerValue];
    NSInteger pay  = [r[@"payFare"] integerValue];
    NSInteger disc = [r[@"discount"] integerValue];
    NSString *tStr = r[@"timeStr"] ?: @"--:--";
    NSString *svc  = r[@"service"] ?: @"Xanh SM";
    NSString *det  = r[@"detail"] ?: @"";
    double pKm = [r[@"pickupKm"] doubleValue];
    double dKm = [r[@"deliveryKm"] doubleValue];

    cell.textLabel.textColor = (disc >= 1000)
        ? [UIColor colorWithRed:1.0 green:0.82 blue:0.25 alpha:1.0]
        : [UIColor colorWithRed:0.30 green:0.95 blue:0.65 alpha:1.0];
    cell.textLabel.text = (disc >= 1000)
        ? [NSString stringWithFormat:@"[%@] GỐC %@ (Trả %@ • -%@)", tStr, formatGiaGocVND(orig), formatGiaGocVND(pay), formatGiaGocVND(disc)]
        : [NSString stringWithFormat:@"[%@] GIÁ GỐC: %@  •  %@", tStr, formatGiaGocVND(orig), svc];

    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ | Đón %.1fkm → Giao %.1fkm | %@",
                                 svc, pKm, dKm, det];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *r = _history[(NSUInteger)indexPath.row];
    NSString *clip = [NSString stringWithFormat:@"[%@] %@ | Giá gốc: %@ (Khách trả: %@, Mã: -%@) | Đón %.1fkm -> Giao %.1fkm | %@ | ID: %@",
                      r[@"timeStr"] ?: @"", r[@"service"] ?: @"",
                      formatGiaGocVND([r[@"origFare"] integerValue]),
                      formatGiaGocVND([r[@"payFare"] integerValue]),
                      formatGiaGocVND([r[@"discount"] integerValue]),
                      [r[@"pickupKm"] doubleValue], [r[@"deliveryKm"] doubleValue],
                      r[@"detail"] ?: @"", r[@"orderId"] ?: @""];
    [UIPasteboard generalPasteboard].string = clip;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Đã Copy Chi Tiết Đơn" message:clip preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
