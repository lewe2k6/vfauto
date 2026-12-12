#import "FullLogViewerViewController.h"
#import "SharedConfig.h"
#import "TelegramLogRelay.h"

typedef NS_ENUM(NSInteger, LogOrderChipFilter) {
    LogChipAll = 0,
    LogChipAccept,
    LogChipReject,
    LogChipShopee2H,
    LogChipExp2H,
    LogChipBike,
    LogChipFood,
    LogChipCliff50
};

@interface OrderLogCardCell : UITableViewCell
@property (nonatomic, strong) UIView  *cardBox;
@property (nonatomic, strong) UIView  *accentBar;
@property (nonatomic, strong) UILabel *lblTop;
@property (nonatomic, strong) UILabel *lblFare;
@property (nonatomic, strong) UILabel *lblRoute;
@property (nonatomic, strong) UILabel *lblReason;
@end

@implementation OrderLogCardCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];
        self.selectionStyle = UITableViewCellSelectionStyleNone;

        _cardBox = [[UIView alloc] init];
        _cardBox.translatesAutoresizingMaskIntoConstraints = NO;
        _cardBox.backgroundColor = [UIColor colorWithRed:0.09 green:0.12 blue:0.18 alpha:1.0];
        _cardBox.layer.cornerRadius = 11.0;
        _cardBox.layer.borderWidth = 1.0;
        _cardBox.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
        _cardBox.clipsToBounds = YES;
        [self.contentView addSubview:_cardBox];

        _accentBar = [[UIView alloc] init];
        _accentBar.translatesAutoresizingMaskIntoConstraints = NO;
        [_cardBox addSubview:_accentBar];

        UIStackView *st = [[UIStackView alloc] init];
        st.translatesAutoresizingMaskIntoConstraints = NO;
        st.axis = UILayoutConstraintAxisVertical;
        st.spacing = 4.0;
        [_cardBox addSubview:st];

        _lblTop = [[UILabel alloc] init];
        _lblTop.font = [UIFont monospacedDigitSystemFontOfSize:12.0 weight:UIFontWeightBold];
        _lblTop.numberOfLines = 1;
        _lblTop.lineBreakMode = NSLineBreakByTruncatingTail;
        [st addArrangedSubview:_lblTop];

        _lblFare = [[UILabel alloc] init];
        _lblFare.font = [UIFont monospacedDigitSystemFontOfSize:15.5 weight:UIFontWeightHeavy];
        _lblFare.textColor = [UIColor whiteColor];
        _lblFare.numberOfLines = 1;
        _lblFare.adjustsFontSizeToFitWidth = YES;
        _lblFare.minimumScaleFactor = 0.8;
        [st addArrangedSubview:_lblFare];

        _lblRoute = [[UILabel alloc] init];
        _lblRoute.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightRegular];
        _lblRoute.textColor = [UIColor colorWithRed:0.84 green:0.89 blue:0.95 alpha:1.0];
        _lblRoute.numberOfLines = 3;
        [st addArrangedSubview:_lblRoute];

        _lblReason = [[UILabel alloc] init];
        _lblReason.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium];
        _lblReason.numberOfLines = 2;
        [st addArrangedSubview:_lblReason];

        [NSLayoutConstraint activateConstraints:@[
            [_cardBox.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:4.0],
            [_cardBox.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-4.0],
            [_cardBox.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:10.0],
            [_cardBox.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-10.0],

            [_accentBar.topAnchor constraintEqualToAnchor:_cardBox.topAnchor],
            [_accentBar.bottomAnchor constraintEqualToAnchor:_cardBox.bottomAnchor],
            [_accentBar.leadingAnchor constraintEqualToAnchor:_cardBox.leadingAnchor],
            [_accentBar.widthAnchor constraintEqualToConstant:4.5],

            [st.topAnchor constraintEqualToAnchor:_cardBox.topAnchor constant:8.0],
            [st.bottomAnchor constraintEqualToAnchor:_cardBox.bottomAnchor constant:-8.0],
            [st.leadingAnchor constraintEqualToAnchor:_accentBar.trailingAnchor constant:9.0],
            [st.trailingAnchor constraintEqualToAnchor:_cardBox.trailingAnchor constant:-9.0],
        ]];
    }
    return self;
}

@end

@interface FullLogViewerViewController () <UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate>
@end

@implementation FullLogViewerViewController {
    FilterConfig *_cfg;
    NSArray<NSString *> *_availableDates;
    NSString *_selectedDateYMD;

    NSArray<NSDictionary *> *_allOrders;       // Newest first
    NSArray<NSDictionary *> *_filteredOrders;
    NSArray<NSString *> *_allRawLines;         // Chronological
    NSArray<NSString *> *_filteredRawLines;

    NSInteger _activeTab; // 0 = Thẻ Đơn, 1 = Log Thô Full
    LogOrderChipFilter _chipFilter;
    NSString *_searchQueryNorm;

    UIScrollView *_dateScroll;
    UIStackView *_dateStack;
    UILabel *_statsBannerLabel;
    UISegmentedControl *_tabSegment;
    UISearchBar *_searchBar;
    UIScrollView *_chipScroll;
    UIStackView *_chipStack;
    UIStackView *_rawToolbar;
    UITableView *_tableView;
    UILabel *_emptyLabel;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _cfg = [FilterConfig loadFromDisk];
    _activeTab = 0;
    _chipFilter = LogChipAll;
    _searchQueryNorm = @"";

    self.view.backgroundColor = [UIColor colorWithRed:0.04 green:0.06 blue:0.10 alpha:1.0];
    self.title = @"Sổ Nhật Ký Full";

    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"Đóng" style:UIBarButtonItemStyleDone target:self action:@selector(closeTapped)];
    UIBarButtonItem *tgBtn =
        [[UIBarButtonItem alloc] initWithTitle:@"Telegram" style:UIBarButtonItemStylePlain target:self action:@selector(sendSelectedDayToTelegram)];
    UIBarButtonItem *shareBtn =
        [[UIBarButtonItem alloc] initWithTitle:@"Xuất" style:UIBarButtonItemStylePlain target:self action:@selector(shareSelectedDayFile)];
    self.navigationItem.rightBarButtonItems = @[shareBtn, tgBtn];

    [self buildUI];
    [self reloadDatesAndCurrentDay];
}

- (void)closeTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)formatVND:(NSInteger)vnd {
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

- (void)buildUI {
    UIStackView *topStack = [[UIStackView alloc] init];
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    topStack.axis = UILayoutConstraintAxisVertical;
    topStack.spacing = 6.0;
    [self.view addSubview:topStack];

    // 1. Date selector scroll bar
    _dateScroll = [[UIScrollView alloc] init];
    _dateScroll.showsHorizontalScrollIndicator = NO;
    [_dateScroll.heightAnchor constraintEqualToConstant:32.0].active = YES;
    _dateStack = [[UIStackView alloc] init];
    _dateStack.translatesAutoresizingMaskIntoConstraints = NO;
    _dateStack.axis = UILayoutConstraintAxisHorizontal;
    _dateStack.spacing = 6.0;
    [_dateScroll addSubview:_dateStack];
    [NSLayoutConstraint activateConstraints:@[
        [_dateStack.topAnchor constraintEqualToAnchor:_dateScroll.topAnchor],
        [_dateStack.bottomAnchor constraintEqualToAnchor:_dateScroll.bottomAnchor],
        [_dateStack.leadingAnchor constraintEqualToAnchor:_dateScroll.leadingAnchor constant:10.0],
        [_dateStack.trailingAnchor constraintEqualToAnchor:_dateScroll.trailingAnchor constant:-10.0],
        [_dateStack.heightAnchor constraintEqualToAnchor:_dateScroll.heightAnchor]
    ]];
    [topStack addArrangedSubview:_dateScroll];

    // 2. Daily Summary Banner
    UIView *statWrap = [[UIView alloc] init];
    statWrap.backgroundColor = [UIColor colorWithRed:0.08 green:0.13 blue:0.20 alpha:1.0];
    statWrap.layer.cornerRadius = 9.0;
    statWrap.layer.borderWidth = 1.0;
    statWrap.layer.borderColor = [UIColor colorWithRed:0.20 green:0.75 blue:0.60 alpha:0.30].CGColor;
    _statsBannerLabel = [[UILabel alloc] init];
    _statsBannerLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _statsBannerLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.8 weight:UIFontWeightSemibold];
    _statsBannerLabel.textColor = [UIColor colorWithRed:0.78 green:0.95 blue:0.90 alpha:1.0];
    _statsBannerLabel.numberOfLines = 2;
    [statWrap addSubview:_statsBannerLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_statsBannerLabel.topAnchor constraintEqualToAnchor:statWrap.topAnchor constant:6.0],
        [_statsBannerLabel.bottomAnchor constraintEqualToAnchor:statWrap.bottomAnchor constant:-6.0],
        [_statsBannerLabel.leadingAnchor constraintEqualToAnchor:statWrap.leadingAnchor constant:10.0],
        [_statsBannerLabel.trailingAnchor constraintEqualToAnchor:statWrap.trailingAnchor constant:-10.0],
    ]];
    UIView *statPad = [[UIView alloc] init];
    statWrap.translatesAutoresizingMaskIntoConstraints = NO;
    [statPad addSubview:statWrap];
    [NSLayoutConstraint activateConstraints:@[
        [statWrap.topAnchor constraintEqualToAnchor:statPad.topAnchor],
        [statWrap.bottomAnchor constraintEqualToAnchor:statPad.bottomAnchor],
        [statWrap.leadingAnchor constraintEqualToAnchor:statPad.leadingAnchor constant:10.0],
        [statWrap.trailingAnchor constraintEqualToAnchor:statPad.trailingAnchor constant:-10.0],
    ]];
    [topStack addArrangedSubview:statPad];

    // 3. Mode Tabs (Thẻ Đơn vs Log Thô Full)
    UIView *segWrap = [[UIView alloc] init];
    _tabSegment = [[UISegmentedControl alloc] initWithItems:@[@"Thẻ Đơn (0)", @"Log Thô Full (0)"]];
    _tabSegment.translatesAutoresizingMaskIntoConstraints = NO;
    _tabSegment.selectedSegmentIndex = 0;
    [_tabSegment addTarget:self action:@selector(tabChanged) forControlEvents:UIControlEventValueChanged];
    [segWrap addSubview:_tabSegment];
    [NSLayoutConstraint activateConstraints:@[
        [_tabSegment.topAnchor constraintEqualToAnchor:segWrap.topAnchor],
        [_tabSegment.bottomAnchor constraintEqualToAnchor:segWrap.bottomAnchor],
        [_tabSegment.leadingAnchor constraintEqualToAnchor:segWrap.leadingAnchor constant:10.0],
        [_tabSegment.trailingAnchor constraintEqualToAnchor:segWrap.trailingAnchor constant:-10.0],
    ]];
    [topStack addArrangedSubview:segWrap];

    // 4. Search Bar
    _searchBar = [[UISearchBar alloc] init];
    _searchBar.searchBarStyle = UISearchBarStyleMinimal;
    _searchBar.barStyle = UIBarStyleBlack;
    _searchBar.placeholder = @"Tìm Shopee, Long Châu, 19000, tên đường, ID...";
    _searchBar.delegate = self;
    [_searchBar.heightAnchor constraintEqualToConstant:40.0].active = YES;
    [topStack addArrangedSubview:_searchBar];

    // 5. Tab 1 Filter Chips
    _chipScroll = [[UIScrollView alloc] init];
    _chipScroll.showsHorizontalScrollIndicator = NO;
    [_chipScroll.heightAnchor constraintEqualToConstant:30.0].active = YES;
    _chipStack = [[UIStackView alloc] init];
    _chipStack.translatesAutoresizingMaskIntoConstraints = NO;
    _chipStack.axis = UILayoutConstraintAxisHorizontal;
    _chipStack.spacing = 6.0;
    [_chipScroll addSubview:_chipStack];
    [NSLayoutConstraint activateConstraints:@[
        [_chipStack.topAnchor constraintEqualToAnchor:_chipScroll.topAnchor],
        [_chipStack.bottomAnchor constraintEqualToAnchor:_chipScroll.bottomAnchor],
        [_chipStack.leadingAnchor constraintEqualToAnchor:_chipScroll.leadingAnchor constant:10.0],
        [_chipStack.trailingAnchor constraintEqualToAnchor:_chipScroll.trailingAnchor constant:-10.0],
        [_chipStack.heightAnchor constraintEqualToAnchor:_chipScroll.heightAnchor],
    ]];
    [self rebuildChipButtons];
    [topStack addArrangedSubview:_chipScroll];

    // 6. Tab 2 Quick Toolbar
    _rawToolbar = [[UIStackView alloc] init];
    _rawToolbar.axis = UILayoutConstraintAxisHorizontal;
    _rawToolbar.distribution = UIStackViewDistributionFillEqually;
    _rawToolbar.spacing = 6.0;
    _rawToolbar.layoutMargins = UIEdgeInsetsMake(0, 10, 0, 10);
    _rawToolbar.layoutMarginsRelativeArrangement = YES;
    _rawToolbar.hidden = YES;
    [_rawToolbar.heightAnchor constraintEqualToConstant:30.0].active = YES;
    [_rawToolbar addArrangedSubview:[self makeMiniBtn:@"Lên đầu"   bg:[UIColor colorWithWhite:0.20 alpha:1.0] act:@selector(scrollRawTop)]];
    [_rawToolbar addArrangedSubview:[self makeMiniBtn:@"Mới nhất"  bg:[UIColor colorWithRed:0.10 green:0.42 blue:0.55 alpha:1.0] act:@selector(scrollRawBottom)]];
    [_rawToolbar addArrangedSubview:[self makeMiniBtn:@"Copy Full" bg:[UIColor colorWithRed:0.14 green:0.48 blue:0.35 alpha:1.0] act:@selector(copyFullRawLog)]];
    [_rawToolbar addArrangedSubview:[self makeMiniBtn:@"Xóa ngày"  bg:[UIColor colorWithRed:0.55 green:0.16 blue:0.18 alpha:1.0] act:@selector(confirmClearSelectedDay)]];
    [topStack addArrangedSubview:_rawToolbar];

    // 7. TableView
    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.translatesAutoresizingMaskIntoConstraints = NO;
    _tableView.backgroundColor = [UIColor clearColor];
    _tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    _tableView.dataSource = self;
    _tableView.delegate = self;
    _tableView.estimatedRowHeight = 96.0;
    _tableView.rowHeight = UITableViewAutomaticDimension;
    [_tableView registerClass:[OrderLogCardCell class] forCellReuseIdentifier:@"OrderCard"];
    [_tableView registerClass:[UITableViewCell class] forCellReuseIdentifier:@"RawLine"];
    [self.view addSubview:_tableView];

    _emptyLabel = [[UILabel alloc] init];
    _emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _emptyLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightMedium];
    _emptyLabel.textColor = [UIColor colorWithWhite:0.58 alpha:1.0];
    _emptyLabel.textAlignment = NSTextAlignmentCenter;
    _emptyLabel.numberOfLines = 0;
    _emptyLabel.hidden = YES;
    [self.view addSubview:_emptyLabel];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6.0],
        [topStack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [topStack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],

        [_tableView.topAnchor constraintEqualToAnchor:topStack.bottomAnchor constant:4.0],
        [_tableView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],

        [_emptyLabel.centerXAnchor constraintEqualToAnchor:_tableView.centerXAnchor],
        [_emptyLabel.centerYAnchor constraintEqualToAnchor:_tableView.centerYAnchor constant:-20.0],
        [_emptyLabel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:24.0],
        [_emptyLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-24.0],
    ]];
}

- (UIButton *)makeMiniBtn:(NSString *)title bg:(UIColor *)bg act:(SEL)act {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
    b.backgroundColor = bg;
    b.layer.cornerRadius = 7.0;
    [b addTarget:self action:act forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)rebuildChipButtons {
    for (UIView *v in _chipStack.arrangedSubviews) {
        [_chipStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    NSArray<NSString *> *titles = @[@"Tất cả", @"Nhận", @"Hủy [X]", @"Shopee 2H", @"Exp 2H", @"Bike", @"Food", @"Vách 50%"];
    for (NSInteger i = 0; i < (NSInteger)titles.count; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = i;
        [b setTitle:titles[(NSUInteger)i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightBold];
        b.contentEdgeInsets = UIEdgeInsetsMake(4, 10, 4, 10);
        b.layer.cornerRadius = 14.0;
        BOOL sel = (i == _chipFilter);
        b.backgroundColor = sel
            ? [UIColor colorWithRed:0.08 green:0.65 blue:0.50 alpha:1.0]
            : [UIColor colorWithRed:0.13 green:0.17 blue:0.24 alpha:1.0];
        [b setTitleColor:(sel ? [UIColor whiteColor] : [UIColor colorWithWhite:0.78 alpha:1.0]) forState:UIControlStateNormal];
        [b addTarget:self action:@selector(chipTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_chipStack addArrangedSubview:b];
    }
}

- (void)rebuildDateButtons {
    for (UIView *v in _dateStack.arrangedSubviews) {
        [_dateStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    NSString *today = LocalCalendarDateYMDForEpoch(0.0, nil);
    NSString *yesterday = LocalCalendarDateYMDForEpoch([[NSDate date] timeIntervalSince1970] - 86400.0, nil);

    for (NSInteger i = 0; i < (NSInteger)_availableDates.count; i++) {
        NSString *ymd = _availableDates[(NSUInteger)i];
        NSString *label = ymd;
        if ([ymd isEqualToString:today]) label = [NSString stringWithFormat:@"Hôm nay (%@)", [ymd substringFromIndex:5]];
        else if ([ymd isEqualToString:yesterday]) label = [NSString stringWithFormat:@"Hôm qua (%@)", [ymd substringFromIndex:5]];
        else if (ymd.length == 10) label = [ymd substringFromIndex:5];

        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.tag = i;
        [b setTitle:label forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont monospacedDigitSystemFontOfSize:11.5 weight:UIFontWeightBold];
        b.contentEdgeInsets = UIEdgeInsetsMake(4, 10, 4, 10);
        b.layer.cornerRadius = 8.0;
        BOOL sel = [ymd isEqualToString:_selectedDateYMD];
        b.backgroundColor = sel
            ? [UIColor colorWithRed:0.12 green:0.48 blue:0.85 alpha:1.0]
            : [UIColor colorWithRed:0.12 green:0.16 blue:0.22 alpha:1.0];
        [b setTitleColor:(sel ? [UIColor whiteColor] : [UIColor colorWithWhite:0.76 alpha:1.0]) forState:UIControlStateNormal];
        [b addTarget:self action:@selector(dateButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [_dateStack addArrangedSubview:b];
    }
}

- (void)reloadDatesAndCurrentDay {
    _availableDates = listAvailableDailyLogDateYMDs();
    if (_availableDates.count == 0) {
        _availableDates = @[LocalCalendarDateYMDForEpoch(0.0, nil)];
    }
    if (!_selectedDateYMD || ![_availableDates containsObject:_selectedDateYMD]) {
        _selectedDateYMD = _availableDates.firstObject;
    }
    [self rebuildDateButtons];
    [self loadLogsForSelectedDay];
}

- (void)loadLogsForSelectedDay {
    NSArray<NSDictionary *> *rawOrders = loadStructuredOrderLogsForDateYMD(_selectedDateYMD);
    _allOrders = [[rawOrders reverseObjectEnumerator] allObjects]; // Newest first
    _allRawLines = loadRawFullLogLinesForDateYMD(_selectedDateYMD);

    [self updateDailyStatsBanner];
    [self applyFiltersAndReloadTable];
}

- (void)updateDailyStatsBanner {
    NSInteger acc = 0, rej = 0, hold = 0, shpRej = 0, foodRej = 0, totalFareAcc = 0;
    for (NSDictionary *rec in _allOrders) {
        NSString *act = rec[@"action"] ?: @"";
        NSInteger orig = [rec[@"origFare"] integerValue];
        BOOL isShp = [rec[@"isShopee2H"] boolValue];
        BOOL isFd  = [rec[@"isFood"] boolValue];
        if ([act isEqualToString:@"ACCEPT"] || [act isEqualToString:@"AR_ACCEPT"]) {
            acc++;
            if (orig > 0) totalFareAcc += orig;
        } else if ([act isEqualToString:@"REJECT"]) {
            rej++;
            if (isShp) shpRej++;
            if (isFd) foodRej++;
        } else if ([act isEqualToString:@"HOLD_50"]) {
            hold++;
        }
    }
    NSInteger tot = acc + rej;
    NSString *arStr = (tot > 0) ? [NSString stringWithFormat:@"%.1f%%", (100.0 * acc / (double)tot)] : @"--";
    _statsBannerLabel.text = [NSString stringWithFormat:@"%@: %ld Nhận • %ld Hủy (AR %@) • Cước nhận: %@\nShopee 2H hủy: %ld • Food hủy: %ld • Vách 50%%: %ld • Tổng: %lu dòng log",
                              _selectedDateYMD ?: @"", (long)acc, (long)rej, arStr, [self formatVND:totalFareAcc],
                              (long)shpRej, (long)foodRej, (long)hold, (unsigned long)_allRawLines.count];
    [_tabSegment setTitle:[NSString stringWithFormat:@"Thẻ Đơn (%lu)", (unsigned long)_allOrders.count] forSegmentAtIndex:0];
    [_tabSegment setTitle:[NSString stringWithFormat:@"Log Thô Full (%lu)", (unsigned long)_allRawLines.count] forSegmentAtIndex:1];
}

- (void)applyFiltersAndReloadTable {
    NSString *q = _searchQueryNorm ?: @"";

    // Filter Tab 1 orders
    NSMutableArray<NSDictionary *> *fOrd = [NSMutableArray arrayWithCapacity:_allOrders.count];
    for (NSDictionary *rec in _allOrders) {
        NSString *act = rec[@"action"] ?: @"";
        BOOL isAcc = ([act isEqualToString:@"ACCEPT"] || [act isEqualToString:@"AR_ACCEPT"]);
        BOOL isRej = [act isEqualToString:@"REJECT"];
        BOOL isHold = [act isEqualToString:@"HOLD_50"];
        BOOL isShp = [rec[@"isShopee2H"] boolValue];
        BOOL isE2H = [rec[@"isExp2H"] boolValue];
        BOOL isBk  = [rec[@"isBike"] boolValue];
        BOOL isFd  = [rec[@"isFood"] boolValue];

        if (_chipFilter == LogChipAccept   && !isAcc)  continue;
        if (_chipFilter == LogChipReject   && !isRej)  continue;
        if (_chipFilter == LogChipShopee2H && !isShp)  continue;
        if (_chipFilter == LogChipExp2H    && !isE2H)  continue;
        if (_chipFilter == LogChipBike     && !isBk)   continue;
        if (_chipFilter == LogChipFood     && !isFd)   continue;
        if (_chipFilter == LogChipCliff50  && !isHold) continue;

        if (q.length > 0) {
            NSString *hay = NormalizeVNText([NSString stringWithFormat:@"%@ %@ %@ %@ %@ %@ %@ %@ %@ %ld",
                                             rec[@"service"] ?: @"",
                                             rec[@"pickupName"] ?: @"",
                                             rec[@"pickupAddr"] ?: @"",
                                             rec[@"dropoffName"] ?: @"",
                                             rec[@"dropoffAddr"] ?: @"",
                                             rec[@"notes"] ?: @"",
                                             rec[@"partnerId"] ?: @"",
                                             rec[@"orderId"] ?: @"",
                                             rec[@"reason"] ?: @"",
                                             (long)[rec[@"origFare"] integerValue]]);
            if (![hay containsString:q]) continue;
        }
        [fOrd addObject:rec];
    }
    _filteredOrders = [fOrd copy];

    // Filter Tab 2 raw lines
    if (q.length == 0) {
        _filteredRawLines = _allRawLines;
    } else {
        NSMutableArray<NSString *> *fRaw = [NSMutableArray arrayWithCapacity:_allRawLines.count];
        for (NSString *ln in _allRawLines) {
            if ([NormalizeVNText(ln) containsString:q]) {
                [fRaw addObject:ln];
            }
        }
        _filteredRawLines = [fRaw copy];
    }

    NSUInteger count = (_activeTab == 0) ? _filteredOrders.count : _filteredRawLines.count;
    _emptyLabel.hidden = (count > 0);
    if (count == 0) {
        _emptyLabel.text = (_activeTab == 0)
            ? @"Chưa có Thẻ Đơn nào khớp bộ lọc trong ngày này.\n(Đơn mới từ v5.6.4 trở đi sẽ tự hiện thẻ màu rõ ràng tại đây; xem các dòng cũ hơn ở tab Log Thô Full!)"
            : @"Không có dòng log thô nào khớp từ khóa trong ngày này.";
    }
    [_tableView reloadData];
}

#pragma mark - Actions

- (void)dateButtonTapped:(UIButton *)sender {
    if (sender.tag < 0 || sender.tag >= (NSInteger)_availableDates.count) return;
    _selectedDateYMD = _availableDates[(NSUInteger)sender.tag];
    [self rebuildDateButtons];
    [self loadLogsForSelectedDay];
}

- (void)tabChanged {
    _activeTab = _tabSegment.selectedSegmentIndex;
    _chipScroll.hidden = (_activeTab != 0);
    _rawToolbar.hidden = (_activeTab != 1);
    [self applyFiltersAndReloadTable];
    if (_activeTab == 1 && _filteredRawLines.count > 0) {
        [self scrollRawBottom];
    }
}

- (void)chipTapped:(UIButton *)sender {
    _chipFilter = (LogOrderChipFilter)sender.tag;
    [self rebuildChipButtons];
    [self applyFiltersAndReloadTable];
}

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    _searchQueryNorm = NormalizeVNText(searchText ?: @"");
    [self applyFiltersAndReloadTable];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

- (void)scrollRawTop {
    if (_filteredRawLines.count == 0) return;
    [_tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]
                      atScrollPosition:UITableViewScrollPositionTop
                              animated:YES];
}

- (void)scrollRawBottom {
    if (_filteredRawLines.count == 0) return;
    [_tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:(_filteredRawLines.count - 1) inSection:0]
                      atScrollPosition:UITableViewScrollPositionBottom
                              animated:YES];
}

- (void)copyFullRawLog {
    NSString *joined = [_filteredRawLines componentsJoinedByString:@"\n"];
    [UIPasteboard generalPasteboard].string = joined ?: @"";
    [self showToastTitle:@"Đã Copy" message:[NSString stringWithFormat:@"Đã copy %lu dòng log ngày %@ vào bộ nhớ tạm.", (unsigned long)_filteredRawLines.count, _selectedDateYMD]];
}

- (void)confirmClearSelectedDay {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Xóa nhật ký ngày %@?", _selectedDateYMD]
                                                                message:@"Thao tác này sẽ xóa file .log và sổ đơn .jsonl của ngày đang chọn."
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Hủy" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Xóa" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        clearDailyLogsForDateYMD(self->_selectedDateYMD);
        [self reloadDatesAndCurrentDay];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)sendSelectedDayToTelegram {
    _cfg = [FilterConfig loadFromDisk];
    if (_cfg.telegramBotToken.length < 15 || _cfg.telegramChatId.length < 2) {
        [self showToastTitle:@"Chưa cấu hình Telegram" message:@"Anh nhập Bot Token và Chat ID ở mục Đồng Bộ Telegram trong Cài đặt trước nhé!"];
        return;
    }
    NSString *summary = _statsBannerLabel.text ?: @"";
    [[TelegramLogRelay sharedRelay] sendDailyLogsForDateYMD:_selectedDateYMD
                                                summaryLine:summary
                                                     config:_cfg
                                                 completion:^(BOOL ok, NSString *detail) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showToastTitle:(ok ? @"Đã Gửi Telegram" : @"Gửi Telegram Lỗi") message:(detail ?: @"")];
        });
    }];
}

- (void)shareSelectedDayFile {
    NSString *logPath = dailyFullLogFilePathForDateYMD(_selectedDateYMD);
    NSString *jsonlPath = dailyOrderJSONLFilePathForDateYMD(_selectedDateYMD);
    NSMutableArray *items = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:logPath])   [items addObject:[NSURL fileURLWithPath:logPath]];
    if ([fm fileExistsAtPath:jsonlPath]) [items addObject:[NSURL fileURLWithPath:jsonlPath]];
    if (items.count == 0) {
        [self showToastTitle:@"Trống" message:@"Ngày này chưa có file log để xuất."];
        return;
    }
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    [self presentViewController:avc animated:YES completion:nil];
}

- (void)showToastTitle:(NSString *)title message:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#pragma mark - UITableViewDataSource / Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (_activeTab == 0) ? (NSInteger)_filteredOrders.count : (NSInteger)_filteredRawLines.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_activeTab == 0) {
        OrderLogCardCell *cell = [tableView dequeueReusableCellWithIdentifier:@"OrderCard" forIndexPath:indexPath];
        NSDictionary *rec = _filteredOrders[(NSUInteger)indexPath.row];
        NSString *act = rec[@"action"] ?: @"";
        NSString *timeStr = rec[@"timeStr"] ?: @"--:--:--";
        NSString *svc = rec[@"service"] ?: @"Xanh SM";
        NSString *src = rec[@"source"] ?: @"";
        NSInteger orig = [rec[@"origFare"] integerValue];
        NSInteger pay  = [rec[@"payFare"] integerValue];
        NSInteger disc = [rec[@"discount"] integerValue];
        double pKm = [rec[@"pickupKm"] doubleValue];
        double dKm = [rec[@"deliveryKm"] doubleValue];
        NSString *pName = rec[@"pickupName"] ?: @"";
        NSString *pAddr = rec[@"pickupAddr"] ?: @"";
        NSString *dName = rec[@"dropoffName"] ?: @"";
        NSString *dAddr = rec[@"dropoffAddr"] ?: @"";
        NSString *reason = rec[@"reason"] ?: @"";

        UIColor *accent = [UIColor systemBlueColor];
        NSString *badge = @"INFO";
        if ([act isEqualToString:@"ACCEPT"]) {
            accent = [UIColor colorWithRed:0.15 green:0.84 blue:0.52 alpha:1.0];
            badge = @"ĐỚP";
        } else if ([act isEqualToString:@"AR_ACCEPT"]) {
            accent = [UIColor colorWithRed:1.0 green:0.74 blue:0.18 alpha:1.0];
            badge = @"CỨU AR";
        } else if ([act isEqualToString:@"REJECT"]) {
            accent = [UIColor colorWithRed:0.96 green:0.32 blue:0.34 alpha:1.0];
            badge = @"HỦY [X]";
        } else if ([act isEqualToString:@"HOLD_50"]) {
            accent = [UIColor colorWithRed:0.86 green:0.42 blue:0.98 alpha:1.0];
            badge = @"VÁCH 50%";
        } else {
            accent = [UIColor colorWithWhite:0.55 alpha:1.0];
            badge = @"BỎ QUA";
        }

        cell.accentBar.backgroundColor = accent;
        cell.lblTop.textColor = accent;
        cell.lblTop.text = [NSString stringWithFormat:@"[%@]  %@  •  %@  (%@)", timeStr, badge, svc, src];

        if (orig > 0) {
            if (disc >= 1000 && pay > 0 && pay < orig) {
                cell.lblFare.text = [NSString stringWithFormat:@"Gốc %@  (Trả %@ • Mã -%@)",
                                     [self formatVND:orig], [self formatVND:pay], [self formatVND:disc]];
            } else {
                cell.lblFare.text = [NSString stringWithFormat:@"Giá gốc: %@", [self formatVND:orig]];
            }
        } else {
            cell.lblFare.text = @"Giá gốc: --";
        }

        NSMutableArray<NSString *> *routeLines = [NSMutableArray arrayWithCapacity:2];
        NSString *pLead = (pKm > 0.05) ? [NSString stringWithFormat:@"Nhận (%.1fkm): ", pKm] : @"Nhận: ";
        NSString *pBody = (pName.length > 0 && pAddr.length > 0)
            ? [NSString stringWithFormat:@"%@ — %@", pName, pAddr]
            : (pName.length > 0 ? pName : (pAddr.length > 0 ? pAddr : @"-"));
        [routeLines addObject:[pLead stringByAppendingString:pBody]];

        NSString *dLead = (dKm > 0.05) ? [NSString stringWithFormat:@"Giao (%.1fkm): ", dKm] : @"Giao: ";
        NSString *dBody = (dName.length > 0 && dAddr.length > 0)
            ? [NSString stringWithFormat:@"%@ — %@", dName, dAddr]
            : (dName.length > 0 ? dName : (dAddr.length > 0 ? dAddr : @"-"));
        [routeLines addObject:[dLead stringByAppendingString:dBody]];
        cell.lblRoute.text = [routeLines componentsJoinedByString:@"\n"];

        cell.lblReason.textColor = [accent colorWithAlphaComponent:0.92];
        cell.lblReason.text = reason;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"RawLine" forIndexPath:indexPath];
    cell.backgroundColor = (indexPath.row % 2 == 0)
        ? [UIColor colorWithRed:0.05 green:0.07 blue:0.11 alpha:1.0]
        : [UIColor colorWithRed:0.07 green:0.09 blue:0.14 alpha:1.0];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;

    NSString *line = _filteredRawLines[(NSUInteger)indexPath.row];
    NSString *norm = NormalizeVNText(line);
    UIColor *txtCol = [UIColor colorWithRed:0.78 green:0.84 blue:0.90 alpha:1.0];
    if ([norm containsString:@"nhan chuyen"] || [norm containsString:@"nhan keo ti le"] || [norm containsString:@"dop"]) {
        txtCol = [UIColor colorWithRed:0.30 green:0.92 blue:0.58 alpha:1.0];
    } else if ([norm containsString:@"bam [x]"] || [norm containsString:@"huy"]) {
        txtCol = [UIColor colorWithRed:1.0 green:0.46 blue:0.46 alpha:1.0];
    } else if ([norm containsString:@"vach 50"]) {
        txtCol = [UIColor colorWithRed:0.95 green:0.60 blue:1.0 alpha:1.0];
    } else if ([norm containsString:@"[exp-ma]"]) {
        txtCol = [UIColor colorWithRed:1.0 green:0.80 blue:0.35 alpha:1.0];
    } else if ([norm containsString:@"[ar-sync]"] || [norm containsString:@"[ar]"]) {
        txtCol = [UIColor colorWithRed:0.45 green:0.82 blue:1.0 alpha:1.0];
    } else if ([norm containsString:@"00:00 reset"]) {
        txtCol = [UIColor colorWithRed:0.75 green:0.65 blue:1.0 alpha:1.0];
    }

    cell.textLabel.font = [UIFont monospacedSystemFontOfSize:11.0 weight:UIFontWeightRegular];
    cell.textLabel.textColor = txtCol;
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.text = line;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_activeTab == 1) {
        NSString *ln = _filteredRawLines[(NSUInteger)indexPath.row];
        [UIPasteboard generalPasteboard].string = ln;
        [self showToastTitle:@"Đã copy dòng log" message:ln];
        return;
    }
    NSDictionary *rec = _filteredOrders[(NSUInteger)indexPath.row];
    NSMutableString *detail = [NSMutableString string];
    [detail appendFormat:@"Giờ: %@ (%@)\n", rec[@"timeStr"] ?: @"", rec[@"dateYMD"] ?: @""];
    [detail appendFormat:@"Hành động: %@ (%@)\n", rec[@"action"] ?: @"", rec[@"source"] ?: @""];
    [detail appendFormat:@"Dịch vụ: %@ [%@]\n", rec[@"service"] ?: @"", rec[@"serviceType"] ?: @""];
    [detail appendFormat:@"Giá gốc: %@ | Khách trả: %@ | Mã giảm: %@\n",
     [self formatVND:[rec[@"origFare"] integerValue]],
     [self formatVND:[rec[@"payFare"] integerValue]],
     [self formatVND:[rec[@"discount"] integerValue]]];
    [detail appendFormat:@"Khoảng cách: Đón %.1f km → Giao %.1f km\n",
     [rec[@"pickupKm"] doubleValue], [rec[@"deliveryKm"] doubleValue]];
    if ([(rec[@"pickupName"] ?: @"") length] > 0)  [detail appendFormat:@"Người gửi: %@\n", rec[@"pickupName"]];
    if ([(rec[@"pickupAddr"] ?: @"") length] > 0)  [detail appendFormat:@"Địa chỉ nhận: %@\n", rec[@"pickupAddr"]];
    if ([(rec[@"dropoffName"] ?: @"") length] > 0) [detail appendFormat:@"Người nhận: %@\n", rec[@"dropoffName"]];
    if ([(rec[@"dropoffAddr"] ?: @"") length] > 0) [detail appendFormat:@"Địa chỉ giao: %@\n", rec[@"dropoffAddr"]];
    if ([(rec[@"notes"] ?: @"") length] > 0)       [detail appendFormat:@"Ghi chú: %@\n", rec[@"notes"]];
    if ([(rec[@"partnerId"] ?: @"") length] > 0)   [detail appendFormat:@"Partner UUID: %@\n", rec[@"partnerId"]];
    if ([(rec[@"partnerTripId"] ?: @"") length] > 0) [detail appendFormat:@"Mã đối tác: %@\n", rec[@"partnerTripId"]];
    if ([(rec[@"orderId"] ?: @"") length] > 0)     [detail appendFormat:@"Order ID: %@\n", rec[@"orderId"]];
    if ([(rec[@"reason"] ?: @"") length] > 0)      [detail appendFormat:@"Lý do: %@\n", rec[@"reason"]];
    if ([(rec[@"ocrSummary"] ?: @"") length] > 0)  [detail appendFormat:@"OCR: %@", rec[@"ocrSummary"]];

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"Chi Tiết Đơn Hàng (100% Full)"
                                                                message:detail
                                                         preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"Copy toàn bộ" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [UIPasteboard generalPasteboard].string = detail;
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Gửi đơn này lên Telegram" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        self->_cfg = [FilterConfig loadFromDisk];
        NSString *html = [TelegramLogRelay formatOrderCardHTMLFromRecord:rec];
        [[TelegramLogRelay sharedRelay] sendOneShotHTML:html config:self->_cfg completion:^(BOOL ok, NSString *msg) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self showToastTitle:(ok ? @"Đã gửi đơn lên Telegram" : @"Lỗi gửi Telegram") message:(msg ?: @"")];
            });
        }];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"Đóng" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

@end
