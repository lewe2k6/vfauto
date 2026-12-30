#import "OrderScanner.h"
#import "HanoiFoodFilterEngine.h"
#import "GSMOrderPayloadSniffer.h"
#import <Vision/Vision.h>

@implementation ScreenAnalysis
@end

@interface OCRTextBlock : NSObject
@property (nonatomic, copy) NSString *rawText;
@property (nonatomic, copy) NSString *normText;
@property (nonatomic, assign) CGRect uiRect;
@property (nonatomic, assign) CGPoint uiCenter;
@end

@implementation OCRTextBlock
@end

@interface OCRMergedRouteLine : NSObject
@property (nonatomic, copy) NSString *rawText;
@property (nonatomic, copy) NSString *normText;
@property (nonatomic, assign) CGFloat minY;
@property (nonatomic, assign) CGFloat maxY;
@property (nonatomic, assign) CGFloat centerY;
@end

@implementation OCRMergedRouteLine
@end

@interface PreEvaluatedOrderEntry : NSObject
@property (nonatomic, copy)   NSString *orderId;
@property (nonatomic, strong) GSMSniffedOrder *sniffedOrder;
@property (nonatomic, assign) BOOL isGreenFood;
@property (nonatomic, assign) BOOL isPassengerBike;
@property (nonatomic, assign) BOOL isExpress2H;
@property (nonatomic, assign) BOOL isShopeeExpress2H;
@property (nonatomic, assign) OrderActionType orderAction;
@property (nonatomic, copy)   NSString *orderReason;
@property (nonatomic, assign) double estimatedDistanceKm;
@property (nonatomic, copy)   NSString *pickupTitle;
@property (nonatomic, copy)   NSString *pickupSubtitle;
@property (nonatomic, copy)   NSString *dropoffTitle;
@property (nonatomic, copy)   NSString *dropoffSubtitle;
@property (nonatomic, copy)   NSString *orderFingerprint;
@property (nonatomic, copy)   NSString *configSignature;
@property (nonatomic, assign) BOOL isARRecoveryOverride;
@property (nonatomic, assign) BOOL isAR50CliffHold;
@end

@implementation PreEvaluatedOrderEntry
@end

@implementation OrderScanner {
    CIContext *_ciContext;
    NSRegularExpression *_thousandsFareRegex;
    NSRegularExpression *_plainFareRegex;
    NSRegularExpression *_bareThousandsRegex;
    NSRegularExpression *_distanceRegex;
    NSRegularExpression *_nonFoodHeaderRegex;
    NSRegularExpression *_foodHeaderRegex;
    NSLock *_preEvalLock;
    NSMutableDictionary<NSString *, PreEvaluatedOrderEntry *> *_preEvalCache;
    NSMutableArray<NSString *> *_preEvalLRU;
    NSString *_cachedExpressNoteKwSource;
    NSArray<NSString *> *_cachedExpressNoteKwNorms;
    NSArray<NSString *> *_cachedExpressNoteKwDisplays;
    ARRecoveryTier _activeARTier;
    double _activeARPct;
    BOOL _liveCountersArmed;
    NSInteger _liveAcceptedCount;
    NSInteger _liveRejectedCount;
}

+ (instancetype)sharedScanner {
    static OrderScanner *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[OrderScanner alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _ciContext = [CIContext contextWithOptions:@{
            kCIContextCacheIntermediates: @NO,
            kCIContextUseSoftwareRenderer: @NO
        }];
        _preEvalLock  = [[NSLock alloc] init];
        _preEvalCache = [[NSMutableDictionary alloc] initWithCapacity:16];
        _preEvalLRU   = [[NSMutableArray alloc] initWithCapacity:16];
        _activeARTier = ARRecoveryTierNormal;
        _activeARPct  = -1.0;
        _liveCountersArmed = NO;
        _liveAcceptedCount = 0;
        _liveRejectedCount = 0;
        _thousandsFareRegex = [NSRegularExpression regularExpressionWithPattern:@"(?:^|[^0-9])([1-9][0-9]{0,2})[., ]([0-9]{3})"
                                                                        options:0
                                                                          error:nil];
        _plainFareRegex = [NSRegularExpression regularExpressionWithPattern:@"\\b([1-9][0-9]{1,2}000)\\s*[dđ₫]"
                                                                    options:NSRegularExpressionCaseInsensitive
                                                                      error:nil];
        _bareThousandsRegex = [NSRegularExpression regularExpressionWithPattern:@"\\b([1-9][0-9]{1,2}000)\\b"
                                                                        options:0
                                                                          error:nil];
        _distanceRegex = [NSRegularExpression regularExpressionWithPattern:@"\\b([0-9]{1,4}(?:[.,][0-9]{1,2})?)\\s*(km|m)\\b"
                                                                   options:NSRegularExpressionCaseInsensitive
                                                                     error:nil];
        _foodHeaderRegex = [NSRegularExpression regularExpressionWithPattern:
            @"\\b(green\\s*f[o0]{1,2}d|greenf[o0]{1,2}d|xanh\\s*f[o0]{1,2}d|sm\\s*f[o0]{1,2}d|f[o0]{2}d|focd|foad|sm\\s*ngon|smngon|xanh\\s*ngon|do\\s*an|giao\\s*do\\s*an)\\b|green\\s*fo"
                                                                     options:0
                                                                       error:nil];
        _nonFoodHeaderRegex = [NSRegularExpression regularExpressionWithPattern:
            @"\\b(green\\s*bike|greenbike|xanh\\s*sm\\s*bike|xanh\\s*bike|sm\\s*bike|bike\\s*plus|bike|b1ke|blke|tiet\\s*kiem|tietkiem|uu\\s*tien|uutien|cho\\s*khach|xe\\s*may|green\\s*express|greenexpress|xanh\\s*express|sm\\s*express|express|expres|expre|sameday|same\\s*day|trong\\s*ngay|1\\s*h|2\\s*h|4\\s*h|sieu\\s*toc|sieutoc|hoa\\s*toc|hoatoc|giao\\s*nhanh|giaonhanh|giao\\s*hang|giaohang|gui\\s*hang|guihang|chuyen\\s*phat|chuyenphat|dong\\s*gia|donggia|don\\s*ghep|donghep|ghep\\s*don|ghepdon|gom\\s*don|gomdon|chuyen\\s*ghep|chuyenghep|combo|shopee|spx|green\\s*car|greencar|taxi)\\b|(?:express|expres|expre|giao|xanh|nhanh|combo|sm)[\\s\\-]*[124]h"
                                                                        options:0
                                                                          error:nil];
    }
    return self;
}

- (NSInteger)extractFareVNDFromString:(NSString *)str {
    if (!str || str.length < 4) return 0;

    NSString *trimmed = [str stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 4) return 0;
    // Reject GSM 3.20.0 PopupNetIncomeView labelIncentive / promo / bonus deltas like "+50.000đ" or "-15.000đ"
    unichar firstCh = [trimmed characterAtIndex:0];
    if (firstCh == '+' || firstCh == '-') {
        return 0;
    }

    NSString *norm = NormalizeVNText(trimmed);
    if ([norm containsString:@"km"] ||
        [norm containsString:@"diem"] ||
        [norm containsString:@"phut"] ||
        [norm containsString:@"giay"] ||
        [norm containsString:@"thuong"] ||
        [norm containsString:@"nhiem vu"] ||
        [norm containsString:@"khuyen mai"] ||
        [norm containsString:@"ho tro"] ||
        [norm containsString:@"voucher"] ||
        [norm containsString:@"giam gia"] ||
        [norm containsString:@"tich diem"] ||
        [norm containsString:@"hoan tien"] ||
        [norm containsString:@"bonus"] ||
        [norm containsString:@"incentive"]) {
        return 0;
    }

    NSTextCheckingResult *m = [_thousandsFareRegex firstMatchInString:str options:0 range:NSMakeRange(0, str.length)];
    if (m && m.numberOfRanges >= 3) {
        NSString *g1 = [str substringWithRange:[m rangeAtIndex:1]];
        NSString *g2 = [str substringWithRange:[m rangeAtIndex:2]];
        NSInteger val = [g1 integerValue] * 1000 + [g2 integerValue];
        if (val >= 5000 && val <= 2000000) {
            return val;
        }
    }

    NSTextCheckingResult *m2 = [_plainFareRegex firstMatchInString:str options:0 range:NSMakeRange(0, str.length)];
    if (m2 && m2.numberOfRanges >= 2) {
        NSInteger val = [[str substringWithRange:[m2 rangeAtIndex:1]] integerValue];
        if (val >= 5000 && val <= 2000000) {
            return val;
        }
    }

    NSTextCheckingResult *m3 = [_bareThousandsRegex firstMatchInString:str options:0 range:NSMakeRange(0, str.length)];
    if (m3 && m3.numberOfRanges >= 2) {
        NSInteger val = [[str substringWithRange:[m3 rangeAtIndex:1]] integerValue];
        if (val >= 8000 && val <= 999000) {
            return val;
        }
    }

    return 0;
}

- (double)extractDistanceKmFromString:(NSString *)str {
    if (!str || str.length < 2 || !_distanceRegex) return 0.0;
    NSString *norm = NormalizeVNText(str);
    if (norm.length < 2) return 0.0;

    NSArray<NSTextCheckingResult *> *matches = [_distanceRegex matchesInString:norm
                                                                       options:0
                                                                         range:NSMakeRange(0, norm.length)];
    for (NSTextCheckingResult *m in matches) {
        if (m.numberOfRanges < 3) continue;
        NSRange fullR = m.range;
        // Skip area units like "50 m2" or "50m2"
        if (NSMaxRange(fullR) < norm.length) {
            unichar nextCh = [norm characterAtIndex:NSMaxRange(fullR)];
            if (nextCh == '2' || nextCh == '3') continue;
        }
        NSString *numStr = [[norm substringWithRange:[m rangeAtIndex:1]] stringByReplacingOccurrencesOfString:@"," withString:@"."];
        NSString *unit   = [[norm substringWithRange:[m rangeAtIndex:2]] lowercaseString];
        double val = [numStr doubleValue];
        if (!isfinite(val) || val <= 0.0) continue;

        if ([unit isEqualToString:@"km"]) {
            if (val >= 0.01 && val <= 200.0) {
                return val;
            }
        } else if ([unit isEqualToString:@"m"]) {
            // GSM displays sub-1km distances in meters (e.g. "50 m" .. "990 m")
            if (val >= 10.0 && val <= 999.0) {
                return val / 1000.0;
            }
        }
    }
    return 0.0;
}

- (CGPoint)computeClosePointWithHeaderBlock:(OCRTextBlock *)headerBlock
                               cuocPhiBlock:(OCRTextBlock *)cuocPhiBlock
                                 screenSize:(CGSize)screenSize
                                     config:(FilterConfig *)config {
    if (config.coordMode == CoordModeFixedManual) {
        return CGPointMake(config.manualCloseX, config.manualCloseY);
    }
    double anchorY = 52.0;
    if (headerBlock && headerBlock.uiCenter.y >= 24.0 && headerBlock.uiCenter.y <= screenSize.height * 0.42) {
        anchorY = headerBlock.uiCenter.y;
    } else if (cuocPhiBlock) {
        anchorY = MAX(28.0, cuocPhiBlock.uiCenter.y - 49.0);
    }
    double x = (screenSize.width * config.closeXRatio) + config.closeOffsetX;
    double y = anchorY + config.closeOffsetY;
    return CGPointMake(x, y);
}

- (CGPoint)computeAcceptPointWithAcceptBlock:(OCRTextBlock *)acceptBlock
                                  screenSize:(CGSize)screenSize
                                      config:(FilterConfig *)config {
    if (config.coordMode == CoordModeFixedManual) {
        return CGPointMake(config.manualAcceptX, config.manualAcceptY);
    }
    double baseX = screenSize.width * 0.5;
    double baseY = acceptBlock ? acceptBlock.uiCenter.y : 640.0;
    return CGPointMake(baseX + config.acceptOffsetX, baseY + config.acceptOffsetY);
}

- (BOOL)headerNormMatchesFood:(NSString *)hNorm {
    if (!hNorm || hNorm.length == 0 || !_foodHeaderRegex) return NO;
    return ([_foodHeaderRegex firstMatchInString:hNorm options:0 range:NSMakeRange(0, hNorm.length)] != nil);
}

- (BOOL)headerNormMatchesNonFoodService:(NSString *)hNorm {
    if (!hNorm || hNorm.length == 0 || !_nonFoodHeaderRegex) return NO;
    // Guard against in-trip collapsible header "Điểm giao hàng v Mở rộng" / "Điểm nhận hàng v Mở rộng" matching "giao hang",
    // WITHOUT letting a SameDay combo subtitle ("1 điểm nhận • 4 điểm giao") cancel an explicit service header ("Express 2H")!
    if ([hNorm containsString:@"mo rong"] ||
        [hNorm containsString:@"morong"] ||
        [hNorm containsString:@"thu gon"] ||
        [hNorm containsString:@"thugon"]) {
        return NO;
    }
    BOOL hasStopLabelNoise = ([hNorm containsString:@"diem giao"] ||
                              [hNorm containsString:@"diemgiao"] ||
                              [hNorm containsString:@"diem nhan"] ||
                              [hNorm containsString:@"diemnhan"] ||
                              [hNorm containsString:@"diem don"] ||
                              [hNorm containsString:@"diem den"]);
    if (hasStopLabelNoise) {
        BOOL hasStrongServiceToken = ([hNorm containsString:@"express"] ||
                                      [hNorm containsString:@"expres"] ||
                                      [hNorm containsString:@"expre"] ||
                                      [hNorm containsString:@"2h"] ||
                                      [hNorm containsString:@"1h"] ||
                                      [hNorm containsString:@"4h"] ||
                                      [hNorm containsString:@"sieu toc"] ||
                                      [hNorm containsString:@"hoa toc"] ||
                                      [hNorm containsString:@"trong ngay"] ||
                                      [hNorm containsString:@"sameday"] ||
                                      [hNorm containsString:@"combo"] ||
                                      [hNorm containsString:@"shopee"] ||
                                      [hNorm containsString:@"bike"] ||
                                      [hNorm containsString:@"taxi"] ||
                                      [hNorm containsString:@"car"]);
        if (!hasStrongServiceToken) {
            return NO;
        }
    }
    return ([_nonFoodHeaderRegex firstMatchInString:hNorm options:0 range:NSMakeRange(0, hNorm.length)] != nil);
}

- (BOOL)headerNormIndicatesExpress:(NSString *)hNorm {
    if (!hNorm || hNorm.length == 0) return NO;
    return ([hNorm containsString:@"express"] ||
            [hNorm containsString:@"expres"] ||
            [hNorm containsString:@"expre"] ||
            [hNorm containsString:@"sameday"] ||
            [hNorm containsString:@"same day"] ||
            [hNorm containsString:@"trong ngay"] ||
            [hNorm containsString:@"giao hang"] ||
            [hNorm containsString:@"giaohang"] ||
            [hNorm containsString:@"giao nhanh"] ||
            [hNorm containsString:@"giaonhanh"] ||
            [hNorm containsString:@"gui hang"] ||
            [hNorm containsString:@"guihang"] ||
            [hNorm containsString:@"chuyen phat"] ||
            [hNorm containsString:@"sieu toc"] ||
            [hNorm containsString:@"sieutoc"] ||
            [hNorm containsString:@"hoa toc"] ||
            [hNorm containsString:@"hoatoc"] ||
            [hNorm containsString:@"1h"] ||
            [hNorm containsString:@"2h"] ||
            [hNorm containsString:@"4h"] ||
            [hNorm containsString:@"combo"] ||
            [hNorm containsString:@"shopee"] ||
            [hNorm containsString:@"spx"] ||
            [hNorm containsString:@"don ghep"] ||
            [hNorm containsString:@"donghep"] ||
            [hNorm containsString:@"ghep don"] ||
            [hNorm containsString:@"ghepdon"] ||
            [hNorm containsString:@"gom don"] ||
            [hNorm containsString:@"gomdon"] ||
            [hNorm containsString:@"chuyen ghep"] ||
            [hNorm containsString:@"chuyenghep"] ||
            [hNorm containsString:@"dong gia"] ||
            [hNorm containsString:@"donggia"]);
}

- (BOOL)headerNormIndicatesExpress2H:(NSString *)hNorm {
    if (!hNorm || hNorm.length == 0) return NO;
    if ([self headerNormMatchesFood:hNorm]) return NO;
    static NSRegularExpression *reHeader14h = nil;
    static NSRegularExpression *reHeader2h = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        reHeader14h = [NSRegularExpression regularExpressionWithPattern:
                       @"(?:^|[^0-9a-z])[14]\\s*h(?:$|[^0-9a-z])|(?:express|expres|expre|giao|xanh|nhanh|combo|sm)[\\s\\-_]*[14]\\s*h(?:$|[^0-9a-z])"
                                                                options:0
                                                                  error:nil];
        reHeader2h = [NSRegularExpression regularExpressionWithPattern:
                      @"(?:^|[^0-9a-z])2\\s*h(?:$|[^0-9a-z])|(?:express|expres|expre|giao|xanh|nhanh|combo|sm)[\\s\\-_]*2\\s*h(?:$|[^0-9a-z])"
                                                               options:0
                                                                 error:nil];
    });
    if ([reHeader14h firstMatchInString:hNorm options:0 range:NSMakeRange(0, hNorm.length)] != nil) {
        return NO;
    }
    if ([reHeader2h firstMatchInString:hNorm options:0 range:NSMakeRange(0, hNorm.length)] != nil) {
        return YES;
    }
    return ([hNorm containsString:@"2 gio"] ||
            [hNorm containsString:@"2gio"] ||
            [hNorm containsString:@"sameday"] ||
            [hNorm containsString:@"same day"] ||
            [hNorm containsString:@"trong ngay"]);
}

- (BOOL)isNightShopee2HBlockActiveAtEpoch:(double)epoch
                                   config:(FilterConfig *)config
                               tzOverride:(NSTimeZone *)tzOverride {
    if (!config || !config.filterExpress2HShopeeEnabled || !config.express2HShopeeNightAutoBlock) {
        return NO;
    }
    return IsLocalTimeWithinNightWindow(epoch,
                                        config.express2HShopeeNightStartMin,
                                        config.express2HShopeeNightEndMin,
                                        tzOverride);
}

- (BOOL)headerNormIndicatesPassengerBike:(NSString *)hNorm {
    if (!hNorm || hNorm.length == 0) return NO;
    if ([self headerNormIndicatesExpress:hNorm]) return NO;
    return ([hNorm containsString:@"bike"] ||
            [hNorm containsString:@"b1ke"] ||
            [hNorm containsString:@"blke"] ||
            [hNorm containsString:@"tiet kiem"] ||
            [hNorm containsString:@"tietkiem"] ||
            [hNorm containsString:@"uu tien"] ||
            [hNorm containsString:@"uutien"] ||
            [hNorm containsString:@"cho khach"] ||
            [hNorm containsString:@"xe may"] ||
            [hNorm containsString:@"green car"] ||
            [hNorm containsString:@"greencar"] ||
            [hNorm containsString:@"taxi"]);
}

- (void)splitStopLines:(NSArray<OCRMergedRouteLine *> *)lines
              outTitle:(NSString * __strong *)outTitle
           outSubtitle:(NSString * __strong *)outSubtitle {
    if (!lines || lines.count == 0) {
        if (outTitle) *outTitle = @"";
        if (outSubtitle) *outSubtitle = @"";
        return;
    }
    if (lines.count == 1) {
        if (outTitle) *outTitle = lines[0].rawText ?: @"";
        if (outSubtitle) *outSubtitle = lines[0].rawText ?: @"";
        return;
    }

    NSUInteger splitIdx = NSNotFound;
    for (NSUInteger i = 1; i < lines.count; i++) {
        OCRMergedRouteLine *prev = lines[i - 1];
        OCRMergedRouteLine *cur  = lines[i];
        CGFloat vGap = cur.minY - prev.maxY;
        BOOL prevEndsCountry = ([prev.normText hasSuffix:@"viet nam"] ||
                                [prev.normText hasSuffix:@"vietnam"] ||
                                [prev.normText hasSuffix:@"vnm"]);
        if (vGap >= 9.5 || prevEndsCountry) {
            splitIdx = i;
            break;
        }
    }

    if (splitIdx == NSNotFound) {
        NSMutableArray<NSString *> *allRaw = [NSMutableArray arrayWithCapacity:lines.count];
        for (OCRMergedRouteLine *ln in lines) {
            [allRaw addObject:ln.rawText];
        }
        NSString *joined = [allRaw componentsJoinedByString:@" "];
        if (outTitle) *outTitle = joined;
        if (outSubtitle) *outSubtitle = joined;
        return;
    }

    NSMutableArray<NSString *> *titleParts = [NSMutableArray arrayWithCapacity:splitIdx];
    NSMutableArray<NSString *> *subParts   = [NSMutableArray arrayWithCapacity:lines.count - splitIdx];
    for (NSUInteger i = 0; i < lines.count; i++) {
        if (i < splitIdx) {
            [titleParts addObject:lines[i].rawText];
        } else {
            [subParts addObject:lines[i].rawText];
        }
    }
    if (outTitle) *outTitle = [titleParts componentsJoinedByString:@" "];
    if (outSubtitle) *outSubtitle = [subParts componentsJoinedByString:@" "];
}

- (NSString *)buildOrderFingerprintForFood:(BOOL)isFood
                                  priceVND:(NSInteger)priceVND
                               pickupTitle:(NSString *)pickupTitle
                              dropoffTitle:(NSString *)dropoffTitle {
    NSString *normP = NormalizeVNText(pickupTitle ?: @"");
    NSString *normD = NormalizeVNText(dropoffTitle ?: @"");
    NSMutableString *alnumP = [NSMutableString stringWithCapacity:38];
    for (NSUInteger i = 0; i < normP.length && alnumP.length < 34; i++) {
        unichar c = [normP characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [alnumP appendFormat:@"%C", c];
        }
    }
    NSMutableString *alnumD = [NSMutableString stringWithCapacity:16];
    for (NSUInteger i = 0; i < normD.length && alnumD.length < 14; i++) {
        unichar c = [normD characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [alnumD appendFormat:@"%C", c];
        }
    }
    NSString *comb = (alnumD.length > 0)
        ? [NSString stringWithFormat:@"%@_%@", alnumP, alnumD]
        : alnumP;
    return [NSString stringWithFormat:@"%@|%ld|%@", isFood ? @"FOOD" : @"RIDE", (long)priceVND, comb];
}

- (NSArray<OCRTextBlock *> *)buildRowMergedBlocksFrom:(NSArray<OCRTextBlock *> *)rawBlocks {
    if (rawBlocks.count < 2) return @[];
    NSArray<OCRTextBlock *> *sorted = [rawBlocks sortedArrayUsingComparator:^NSComparisonResult(OCRTextBlock *a, OCRTextBlock *b) {
        if (fabs(a.uiCenter.y - b.uiCenter.y) <= 8.0) {
            if (a.uiRect.origin.x < b.uiRect.origin.x) return NSOrderedAscending;
            if (a.uiRect.origin.x > b.uiRect.origin.x) return NSOrderedDescending;
            return NSOrderedSame;
        }
        return (a.uiCenter.y < b.uiCenter.y) ? NSOrderedAscending : NSOrderedDescending;
    }];

    NSMutableArray<OCRTextBlock *> *merged = [NSMutableArray array];
    OCRTextBlock *acc = nil;
    BOOL accMerged = NO;

    for (OCRTextBlock *b in sorted) {
        if (acc &&
            fabs(b.uiCenter.y - acc.uiCenter.y) <= 8.0 &&
            (CGRectGetMinX(b.uiRect) - CGRectGetMaxX(acc.uiRect)) <= 46.0) {
            CGRect uRect = CGRectUnion(acc.uiRect, b.uiRect);
            acc.rawText  = [NSString stringWithFormat:@"%@ %@", acc.rawText ?: @"", b.rawText ?: @""];
            acc.normText = [NSString stringWithFormat:@"%@ %@", acc.normText ?: @"", b.normText ?: @""];
            acc.uiRect   = uRect;
            acc.uiCenter = CGPointMake(CGRectGetMidX(uRect), CGRectGetMidY(uRect));
            accMerged    = YES;
        } else {
            if (acc && accMerged) {
                [merged addObject:acc];
            }
            acc = [[OCRTextBlock alloc] init];
            acc.rawText  = b.rawText;
            acc.normText = b.normText;
            acc.uiRect   = b.uiRect;
            acc.uiCenter = b.uiCenter;
            accMerged    = NO;
        }
    }
    if (acc && accMerged) {
        [merged addObject:acc];
    }
    return merged;
}

#pragma mark - Pre-Evaluation Decision Cache & Dual-Strip Micro-OCR (~15ms, 5 Anti-Mis-Tap Locks)

#pragma mark - Acceptance-Rate (AR > 50%) Guard State Machine

+ (BOOL)computeARRecoveryWithAccepted:(NSInteger)accepted
                             rejected:(NSInteger)rejected
                          serverARPct:(double)serverARPct
                         serverAgeSec:(double)serverAgeSec
                    wasRecoveryActive:(BOOL)wasRecoveryActive
                               config:(FilterConfig *)config
                      outEffectivePct:(double *)outEffectivePct
                              outTier:(ARRecoveryTier *)outTier {
    NSInteger acc   = MAX(0, accepted);
    NSInteger rej   = MAX(0, rejected);
    NSInteger total = acc + rej;
    double localPct = (total > 0) ? (100.0 * (double)acc / (double)total) : -1.0;

    BOOL hasFreshServer = (isfinite(serverARPct) &&
                           serverARPct >= 0.0 && serverARPct <= 100.0 &&
                           serverAgeSec >= 0.0 && serverAgeSec <= 1800.0);

    double effPct = localPct;
    if (hasFreshServer) {
        if (total == 0) {
            effPct = serverARPct;
        } else if (serverARPct + 3.0 < localPct) {
            // Protective bias: if GSM 3.20.0 server reports a meaningfully lower AR than our local counter
            // (e.g. rejects happened before daemon started), use server AR immediately so we don't breach 50%!
            effPct = serverARPct;
        }
    }

    if (outEffectivePct) *outEffectivePct = effPct;

    if (!config || !config.arGuardEnabled) {
        if (outTier) *outTier = ARRecoveryTierNormal;
        return NO;
    }

    if (total == 0 && !hasFreshServer) {
        if (outTier) *outTier = ARRecoveryTierNormal;
        return NO;
    }

    NSInteger enterPct = MAX(50, MIN(85, config.arEnterPct > 0 ? config.arEnterPct : 55));
    NSInteger exitPct  = MAX(enterPct + 2, MIN(95, config.arExitPct > 0 ? config.arExitPct : 60));
    NSInteger critPct  = MAX(45, MIN(enterPct, config.arCriticalPct > 0 ? config.arCriticalPct : 52));

    // Cold-start & balance protection:
    // - At 0/1 (first order rejected), rej > acc -> enters Recovery so 2nd order pulls back up.
    // - Exits Recovery ONLY when effPct >= exitPct AND (total == 0 || acc > rej).
    BOOL deficitBalance = (total > 0 && rej > acc);
    BOOL nonPositiveBal = (total > 0 && acc <= rej);

    BOOL recoveryActive = NO;
    if (wasRecoveryActive) {
        recoveryActive = (effPct < (double)exitPct) || nonPositiveBal;
    } else {
        recoveryActive = (effPct <= (double)enterPct) || deficitBalance;
    }

    ARRecoveryTier tier = ARRecoveryTierNormal;
    if (recoveryActive) {
        if (effPct <= (double)critPct) {
            tier = ARRecoveryTierSoftAllClean;
        } else if (config.filterBikeEnabled) {
            // Tier 1: relax short Passenger Bike first (7-10 min rides recover AR 3x faster than Food!)
            tier = ARRecoveryTierSoftBike;
        } else {
            // Passenger Bike is already unfiltered -> relax clean Food shops (Tier 1 Hard Rejects remain LOCKED!)
            tier = ARRecoveryTierSoftAllClean;
        }
    }

    if (outTier) *outTier = tier;
    return recoveryActive;
}

+ (BOOL)wouldRejectBreach50FloorWithAccepted:(NSInteger)accepted
                                    rejected:(NSInteger)rejected
                                      config:(FilterConfig *)config
                                   outNextAR:(double *)outNextAR {
    NSInteger acc = MAX(0, accepted);
    NSInteger rej = MAX(0, rejected);
    NSInteger nextTotal = acc + rej + 1;
    double nextAR = 100.0 * (double)acc / (double)nextTotal;
    if (outNextAR) *outNextAR = nextAR;
    if (!config || !config.arGuardEnabled || !config.arHardFloor50Protect) {
        return NO;
    }
    // Exact integer check for acc / (acc + rej + 1) < 0.50 <=> acc < rej + 1
    return (acc < (rej + 1));
}

- (void)setActiveARRecoveryTier:(ARRecoveryTier)tier effectiveARPct:(double)effectivePct {
    [_preEvalLock lock];
    if (_activeARTier != tier) {
        _activeARTier = tier;
        [_preEvalCache removeAllObjects];
        [_preEvalLRU removeAllObjects];
    }
    _activeARPct = effectivePct;
    [_preEvalLock unlock];
}

- (void)setActiveARRecoveryTier:(ARRecoveryTier)tier
                 effectiveARPct:(double)effectivePct
                       accepted:(NSInteger)accepted
                       rejected:(NSInteger)rejected {
    NSInteger safeAcc = MAX(0, accepted);
    NSInteger safeRej = MAX(0, rejected);
    [_preEvalLock lock];
    BOOL oldCliff = (_liveCountersArmed && _liveAcceptedCount < (_liveRejectedCount + 1));
    BOOL newCliff = (safeAcc < (safeRej + 1));
    if (_activeARTier != tier || oldCliff != newCliff) {
        [_preEvalCache removeAllObjects];
        [_preEvalLRU removeAllObjects];
    }
    _activeARTier      = tier;
    _activeARPct       = effectivePct;
    _liveCountersArmed = YES;
    _liveAcceptedCount = safeAcc;
    _liveRejectedCount = safeRej;
    [_preEvalLock unlock];
}

- (void)disarmLiveARCounters {
    [_preEvalLock lock];
    if (_liveCountersArmed) {
        _liveCountersArmed = NO;
        _liveAcceptedCount = 0;
        _liveRejectedCount = 0;
        [_preEvalCache removeAllObjects];
        [_preEvalLRU removeAllObjects];
    }
    [_preEvalLock unlock];
}

- (BOOL)activeWouldRejectBreach50FloorWithConfig:(FilterConfig *)config outNextAR:(double *)outNextAR {
    [_preEvalLock lock];
    BOOL armed    = _liveCountersArmed;
    NSInteger acc = _liveAcceptedCount;
    NSInteger rej = _liveRejectedCount;
    [_preEvalLock unlock];
    if (!armed) {
        if (outNextAR) *outNextAR = 100.0;
        return NO;
    }
    return [OrderScanner wouldRejectBreach50FloorWithAccepted:acc rejected:rej config:config outNextAR:outNextAR];
}

- (ARRecoveryTier)activeARRecoveryTier {
    [_preEvalLock lock];
    ARRecoveryTier t = _activeARTier;
    [_preEvalLock unlock];
    return t;
}

- (double)activeAREffectivePct {
    [_preEvalLock lock];
    double p = _activeARPct;
    [_preEvalLock unlock];
    return p;
}

- (NSString *)configSignatureForConfig:(FilterConfig *)config {
    if (!config) return @"nil";
    ARRecoveryTier curTier = [self activeARRecoveryTier];
    BOOL cliffActive = [self activeWouldRejectBreach50FloorWithConfig:config outNextAR:NULL];
    BOOL nightShopee2HNow = [self isNightShopee2HBlockActiveAtEpoch:0.0 config:config tzOverride:nil];
    return [NSString stringWithFormat:@"%d|%d|%d|%ld|%d|%lu|%d|%ld|%d|%d|%d|%ld|%d|%d|%ld|%d|%d|%d|%ld|%d|%d|%ld|%d|%.2f|%lu|%lu|%d|%ld|%.1f|%d|%d",
            config.autoAcceptBike ? 1 : 0,
            config.filterBikeEnabled ? 1 : 0,
            config.rejectAllBike ? 1 : 0,
            (long)config.minBikePriceVND,
            config.expressBlockLongChau ? 1 : 0,
            (unsigned long)(config.expressBlockedNoteKeywords.hash),
            config.expressRejectCloserDropoff ? 1 : 0,
            (long)config.expressCloserExemptFareVND,
            config.expressCloserApplyToGroup ? 1 : 0,
            config.filterExpress2HNormalEnabled ? 1 : 0,
            config.rejectAllExpress2HNormal ? 1 : 0,
            (long)config.minExpress2HNormalPriceVND,
            config.filterExpress2HShopeeEnabled ? 1 : 0,
            config.rejectAllExpress2HShopee ? 1 : 0,
            (long)config.minExpress2HShopeePriceVND,
            config.express2HShopeeNightAutoBlock ? 1 : 0,
            nightShopee2HNow ? 1 : 0,
            config.rejectAllFood ? 1 : 0,
            (long)config.minFoodPriceVND,
            config.foodBlockMallAndBasement ? 1 : 0,
            config.foodBlockCrowdedChains ? 1 : 0,
            (long)config.foodMaxMerchantOrders,
            config.foodAcceptLongDistance ? 1 : 0,
            config.minFoodDistanceKm,
            (unsigned long)(config.foodMallKeywords.hash),
            (unsigned long)(config.foodChainKeywords.hash),
            config.arGuardEnabled ? 1 : 0,
            (long)curTier,
            config.arRecoveryMaxBikeKm,
            config.arHardFloor50Protect ? 1 : 0,
            cliffActive ? 1 : 0];
}

- (NSString *)matchedBlockedExpressNoteInSniffedOrder:(GSMSniffedOrder *)sniffed
                                               config:(FilterConfig *)config {
    if (!sniffed || !config || !config.expressBlockLongChau) return nil;

    // STRICT RULE: ONLY inspect delivery note fields (allNotesCombined, pickupNote, dropoffNote).
    // NEVER inspect pickupName, pickupShortAddress, pickupFullAddress, or dropoffName to avoid false positives!
    NSMutableString *rawNotes = [NSMutableString stringWithCapacity:128];
    if (sniffed.allNotesCombined.length > 0) {
        [rawNotes appendString:sniffed.allNotesCombined];
    }
    if (sniffed.pickupNote.length > 0) {
        if (rawNotes.length > 0) [rawNotes appendString:@" | "];
        [rawNotes appendString:sniffed.pickupNote];
    }
    if (sniffed.dropoffNote.length > 0) {
        if (rawNotes.length > 0) [rawNotes appendString:@" | "];
        [rawNotes appendString:sniffed.dropoffNote];
    }
    if (rawNotes.length == 0) return nil;

    NSString *normNotes = NormalizeVNText(rawNotes);
    if (normNotes.length < 3) return nil;

    NSString *kwSource = (config.expressBlockedNoteKeywords.length > 0)
        ? config.expressBlockedNoteKeywords
        : kDefaultExpressBlockedNotes;

    NSArray<NSString *> *normList = nil;
    NSArray<NSString *> *dispList = nil;
    [_preEvalLock lock];
    if (_cachedExpressNoteKwSource && [_cachedExpressNoteKwSource isEqualToString:kwSource] &&
        _cachedExpressNoteKwNorms && _cachedExpressNoteKwDisplays) {
        normList = _cachedExpressNoteKwNorms;
        dispList = _cachedExpressNoteKwDisplays;
        [_preEvalLock unlock];
    } else {
        [_preEvalLock unlock];
        NSCharacterSet *sepSet = [NSCharacterSet characterSetWithCharactersInString:@",;\n"];
        NSArray<NSString *> *parts = [kwSource componentsSeparatedByCharactersInSet:sepSet];
        NSMutableArray<NSString *> *builtNorms = [NSMutableArray arrayWithCapacity:parts.count];
        NSMutableArray<NSString *> *builtDisps = [NSMutableArray arrayWithCapacity:parts.count];
        for (NSString *rawPart in parts) {
            NSString *trimmed = [rawPart stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (trimmed.length < 3) continue;
            NSString *normKw = NormalizeVNText(trimmed);
            if (normKw.length >= 3) {
                [builtNorms addObject:normKw];
                NSString *disp = [normKw isEqualToString:@"tx den nha thuoc long chau"]
                    ? @"TX đến Nhà Thuốc Long Châu"
                    : trimmed;
                [builtDisps addObject:disp];
            }
        }
        normList = [builtNorms copy];
        dispList = [builtDisps copy];
        [_preEvalLock lock];
        _cachedExpressNoteKwSource   = [kwSource copy];
        _cachedExpressNoteKwNorms    = normList;
        _cachedExpressNoteKwDisplays = dispList;
        [_preEvalLock unlock];
    }

    NSUInteger count = MIN(normList.count, dispList.count);
    for (NSUInteger i = 0; i < count; i++) {
        if ([normNotes containsString:normList[i]]) {
            return dispList[i];
        }
    }
    return nil;
}

static inline NSInteger resolvedOriginalFareFromSniffed(GSMSniffedOrder *s) {
    if (!s) return 0;
    if (s.originalFareVND >= 5000) return s.originalFareVND;
    if (s.totalFeeVND >= 5000)     return s.totalFeeVND;
    if (s.totalPayVND >= 5000)     return s.totalPayVND;
    return s.baseFeeVND;
}

static inline NSString *discountNoteForSniffed(GSMSniffedOrder *s) {
    if (!s || s.discountVND < 1000 || s.originalFareVND < 5000) return @"";
    NSInteger afterPromo = (s.originalFareVND > s.discountVND) ? (s.originalFareVND - s.discountVND) : 0;
    return [NSString stringWithFormat:@" [gốc, sau mã %ldđ]", (long)afterPromo];
}

static inline NSString *arBadgeTag(ARRecoveryTier tier, double effPct) {
    NSString *pctStr = (effPct >= 0.0) ? [NSString stringWithFormat:@"%.0f%%", effPct] : @"<55%";
    return (tier == ARRecoveryTierSoftAllClean)
        ? [NSString stringWithFormat:@"[CỨU AR GẤP %@]", pctStr]
        : [NSString stringWithFormat:@"[CỨU AR %@]", pctStr];
}

static inline NSString *arCliffBadgeTag(double nextAR) {
    return [NSString stringWithFormat:@"[GIỮ SÀN 50%%→%.1f%%]", nextAR];
}

- (OrderActionType)evaluateExpress2HBranchWithIsShopee:(BOOL)isShopee
                                                  fare:(NSInteger)fare
                                              discNote:(NSString *)discNote
                                              svcLabel:(NSString *)svcLabel
                                                config:(FilterConfig *)config
                                           cliffBreach:(BOOL)cliffBreach
                                        nextARIfReject:(double)nextARIfReject
                                              nowEpoch:(double)nowEpoch
                                            tzOverride:(NSTimeZone *)tzOverride
                                             outReason:(NSString * __strong *)outReason
                               outIsARRecoveryOverride:(BOOL *)outAROverride
                                   outIsAR50CliffHold:(BOOL *)outCliffHold {
    if (!config) return OrderActionNone;

    BOOL enabled = NO;
    BOOL hardRejectAll = NO;
    NSInteger minPrice = 35000;
    NSString *tag = @"Express 2H thường";
    NSString *hardNote = @"Hủy sạch 100% Express 2H thường";

    if (isShopee) {
        enabled = config.filterExpress2HShopeeEnabled;
        if (!enabled) return OrderActionNone;
        BOOL nightForce = [self isNightShopee2HBlockActiveAtEpoch:nowEpoch config:config tzOverride:tzOverride];
        hardRejectAll = (config.rejectAllExpress2HShopee || nightForce);
        minPrice = config.minExpress2HShopeePriceVND;
        tag = @"Express 2H Shopee";
        hardNote = (nightForce && !config.rejectAllExpress2HShopee)
            ? @"Giờ tối chặn 100% Shopee 2H"
            : @"Hủy sạch 100% Shopee 2H";
    } else {
        enabled = config.filterExpress2HNormalEnabled;
        if (!enabled) return OrderActionNone;
        hardRejectAll = config.rejectAllExpress2HNormal;
        minPrice = config.minExpress2HNormalPriceVND;
        tag = @"Express 2H thường";
        hardNote = @"Hủy sạch 100% Express 2H thường";
    }

    // Mode 1: Hard-Block 100% (manual or Shopee night window) — NEVER let AR Guard auto-accept closed shops!
    // On 50% Cliff Breach: HOLD (no [X], no Accept) so driver decides manually without losing Auto-Accept unlock.
    if (hardRejectAll) {
        if (cliffBreach) {
            if (outCliffHold) *outCliffHold = YES;
            if (outReason) {
                *outReason = [NSString stringWithFormat:@"[VÁCH 50%%] %@ (%@ • Bấm [X] tụt %.1f%% < 50%% bị khóa Auto!) -> DỪNG [X] TỰ CHỌN!",
                              svcLabel, hardNote, nextARIfReject];
            }
            return OrderActionSkipDisabled;
        }
        if (outReason) {
            *outReason = (fare > 0)
                ? [NSString stringWithFormat:@"%@ (%ldđ%@ - %@) -> BẤM [X]", svcLabel, (long)fare, discNote, hardNote]
                : [NSString stringWithFormat:@"%@ (%@) -> BẤM [X]", svcLabel, hardNote];
        }
        return OrderActionTapRejectX;
    }

    // Mode 2: Price Threshold Filter (Accept if fare >= minPrice, Soft-Reject if fare < minPrice)
    if (fare <= 0) {
        if (outReason) *outReason = [NSString stringWithFormat:@"Đang chờ giá đơn %@...", tag];
        return OrderActionWaitRetryPrice;
    }
    if (fare < minPrice) {
        ARRecoveryTier arTier = config.arGuardEnabled ? [self activeARRecoveryTier] : ARRecoveryTierNormal;
        double arPct          = [self activeAREffectivePct];
        if (arTier != ARRecoveryTierNormal || cliffBreach) {
            NSString *badge = cliffBreach ? arCliffBadgeTag(nextARIfReject) : arBadgeTag(arTier, arPct);
            if (!config.autoAcceptBike) {
                if (outReason) *outReason = [NSString stringWithFormat:@"%@ %@ (Tự nhận đang TẮT)", badge, svcLabel];
                return OrderActionSkipDisabled;
            }
            if (outAROverride) *outAROverride = YES;
            if (outReason) {
                *outReason = [NSString stringWithFormat:@"%@ %@ (%ldđ%@ < %ldđ - Lọc %@) -> NHẬN KÉO TỈ LỆ",
                              badge, svcLabel, (long)fare, discNote, (long)minPrice, tag];
            }
            return OrderActionTapAccept;
        }
        if (outReason) {
            *outReason = [NSString stringWithFormat:@"%@ (%ldđ%@ < %ldđ - Lọc %@) -> BẤM [X]",
                          svcLabel, (long)fare, discNote, (long)minPrice, tag];
        }
        return OrderActionTapRejectX;
    }

    return OrderActionNone;
}

- (OrderActionType)evaluateNonFoodActionForSniffedOrder:(GSMSniffedOrder *)sniffed
                                                 config:(FilterConfig *)config
                                              outReason:(NSString * __strong *)outReason
                                outIsARRecoveryOverride:(BOOL *)outAROverride
                                    outIsAR50CliffHold:(BOOL *)outCliffHold {
    return [self evaluateNonFoodActionForSniffedOrder:sniffed
                                               config:config
                                             nowEpoch:0.0
                                           tzOverride:nil
                                            outReason:outReason
                              outIsARRecoveryOverride:outAROverride
                                  outIsAR50CliffHold:outCliffHold];
}

- (OrderActionType)evaluateNonFoodActionForSniffedOrder:(GSMSniffedOrder *)sniffed
                                                 config:(FilterConfig *)config
                                               nowEpoch:(double)nowEpoch
                                             tzOverride:(NSTimeZone *)tzOverride
                                              outReason:(NSString * __strong *)outReason
                                outIsARRecoveryOverride:(BOOL *)outAROverride
                                    outIsAR50CliffHold:(BOOL *)outCliffHold {
    if (outAROverride) *outAROverride = NO;
    if (outCliffHold)  *outCliffHold  = NO;
    if (!sniffed || !config || sniffed.isGreenFood) {
        if (outReason) *outReason = @"";
        return OrderActionNone;
    }

    NSInteger fare = resolvedOriginalFareFromSniffed(sniffed);
    NSString *discNote = discountNoteForSniffed(sniffed);
    NSString *svcLabel = sniffed.serviceDisplayName.length > 0
        ? sniffed.serviceDisplayName
        : (sniffed.isPassengerBike ? @"Green Bike" : @"Green Express");

    double nextARIfReject = 100.0;
    BOOL cliffBreach = [self activeWouldRejectBreach50FloorWithConfig:config outNextAR:&nextARIfReject];

    // 1. Express Blocked Note check (Long Châu — Tier 1 HARD REJECT)
    // On 50% Cliff Breach: NEVER auto-tap [X] (would lock Auto-Accept!) -> HOLD & alert driver to decide manually!
    if (!sniffed.isPassengerBike) {
        NSString *blockedNoteKw = [self matchedBlockedExpressNoteInSniffedOrder:sniffed config:config];
        if (blockedNoteKw.length > 0) {
            if (cliffBreach) {
                if (outCliffHold) *outCliffHold = YES;
                if (outReason) {
                    *outReason = [NSString stringWithFormat:@"[VÁCH 50%%] %@ (Ghi chú cấm: '%@' • Bấm [X] tụt %.1f%% < 50%% bị khóa Auto!) -> DỪNG [X] TỰ CHỌN!",
                                  svcLabel, blockedNoteKw, nextARIfReject];
                }
                return OrderActionSkipDisabled;
            }
            if (outReason) {
                *outReason = (fare > 0)
                    ? [NSString stringWithFormat:@"%@ (%ldđ%@ - Ghi chú cấm: '%@') -> BẤM [X]", svcLabel, (long)fare, discNote, blockedNoteKw]
                    : [NSString stringWithFormat:@"%@ (Ghi chú cấm: '%@') -> BẤM [X]", svcLabel, blockedNoteKw];
            }
            return OrderActionTapRejectX;
        }

        // 1A. Dual Express 2H Filters (Normal Customer Express 2H vs Shopee Seller/Buyer Express 2H)
        if (sniffed.isExpress2H) {
            OrderActionType exp2HAct = [self evaluateExpress2HBranchWithIsShopee:sniffed.isShopeeExpress2H
                                                                            fare:fare
                                                                        discNote:discNote
                                                                        svcLabel:svcLabel
                                                                          config:config
                                                                     cliffBreach:cliffBreach
                                                                  nextARIfReject:nextARIfReject
                                                                        nowEpoch:nowEpoch
                                                                      tzOverride:tzOverride
                                                                       outReason:outReason
                                                         outIsARRecoveryOverride:outAROverride
                                                             outIsAR50CliffHold:outCliffHold];
            if (exp2HAct != OrderActionNone) {
                return exp2HAct;
            }
        }

        // 1B. Express Closer Dropoff Filter (Soft Reject: deliveryDistKm < pickupDistKm)
        if (config.expressRejectCloserDropoff) {
            BOOL groupAllowed = (!sniffed.isGroupOrder || config.expressCloserApplyToGroup);
            BOOL fareExempt   = (config.expressCloserExemptFareVND > 0 && fare >= config.expressCloserExemptFareVND);
            double pKm = sniffed.pickupDistanceKm;
            double dKm = sniffed.serverDistanceKm;
            if (groupAllowed && !fareExempt && pKm >= 0.01 && dKm >= 0.01 && (dKm + 0.001) < pKm) {
                ARRecoveryTier arTier = config.arGuardEnabled ? [self activeARRecoveryTier] : ARRecoveryTierNormal;
                double arPct          = [self activeAREffectivePct];
                if (arTier != ARRecoveryTierNormal || cliffBreach) {
                    NSString *badge = cliffBreach ? arCliffBadgeTag(nextARIfReject) : arBadgeTag(arTier, arPct);
                    if (!config.autoAcceptBike) {
                        if (outReason) *outReason = [NSString stringWithFormat:@"%@ %@ (Tự nhận đang TẮT)", badge, svcLabel];
                        return OrderActionSkipDisabled;
                    }
                    if (outAROverride) *outAROverride = YES;
                    if (outReason) {
                        *outReason = (fare > 0)
                            ? [NSString stringWithFormat:@"%@ %@ (%ldđ%@ • Giao %.1fkm < Nhận %.1fkm) -> NHẬN KÉO TỈ LỆ",
                               badge, svcLabel, (long)fare, discNote, dKm, pKm]
                            : [NSString stringWithFormat:@"%@ %@ (Giao %.1fkm < Nhận %.1fkm) -> NHẬN KÉO TỈ LỆ",
                               badge, svcLabel, dKm, pKm];
                    }
                    return OrderActionTapAccept;
                }
                if (outReason) {
                    *outReason = (fare > 0)
                        ? [NSString stringWithFormat:@"%@ (%ldđ%@ • Giao %.1fkm < Nhận %.1fkm) -> BẤM [X]",
                           svcLabel, (long)fare, discNote, dKm, pKm]
                        : [NSString stringWithFormat:@"%@ (Giao %.1fkm < Nhận %.1fkm) -> BẤM [X]",
                           svcLabel, dKm, pKm];
                }
                return OrderActionTapRejectX;
            }
        }
    }

    // 2. Passenger Bike ("Không chở người") Price Filter — NEVER affects Express parcel delivery!
    if (sniffed.isPassengerBike && config.filterBikeEnabled) {
        ARRecoveryTier arTier = config.arGuardEnabled ? [self activeARRecoveryTier] : ARRecoveryTierNormal;
        double arPct          = [self activeAREffectivePct];

        // Would this Bike order normally be soft-rejected?
        BOOL wouldSoftReject = config.rejectAllBike || (fare > 0 && fare < config.minBikePriceVND);
        if (arTier != ARRecoveryTierNormal || cliffBreach) {
            BOOL kmAllowsRecovery = YES;
            if (!cliffBreach &&
                arTier == ARRecoveryTierSoftBike &&
                config.arRecoveryMaxBikeKm > 0.5 &&
                sniffed.serverDistanceKm > 0.1 &&
                sniffed.serverDistanceKm > config.arRecoveryMaxBikeKm) {
                kmAllowsRecovery = NO;
            }
            if (kmAllowsRecovery) {
                NSString *badge = cliffBreach ? arCliffBadgeTag(nextARIfReject) : arBadgeTag(arTier, arPct);
                if (!config.autoAcceptBike) {
                    if (outReason) *outReason = [NSString stringWithFormat:@"%@ %@ (Tự nhận đang TẮT)", badge, svcLabel];
                    return OrderActionSkipDisabled;
                }
                if (wouldSoftReject || fare <= 0) {
                    if (outAROverride) *outAROverride = YES;
                    if (outReason) {
                        NSString *kmNote = (sniffed.serverDistanceKm > 0.1)
                            ? [NSString stringWithFormat:@" • %.1fkm", sniffed.serverDistanceKm]
                            : @"";
                        *outReason = (fare > 0)
                            ? [NSString stringWithFormat:@"%@ %@ (%ldđ%@%@) -> NHẬN KÉO TỈ LỆ",
                               badge, svcLabel, (long)fare, discNote, kmNote]
                            : [NSString stringWithFormat:@"%@ %@%@ -> NHẬN KÉO TỈ LỆ",
                               badge, svcLabel, kmNote];
                    }
                    return OrderActionTapAccept;
                }
            }
        }

        if (config.rejectAllBike) {
            if (outReason) {
                *outReason = (fare > 0)
                    ? [NSString stringWithFormat:@"%@ (%ldđ%@ - Không chở người: Hủy sạch Bike) -> BẤM [X]", svcLabel, (long)fare, discNote]
                    : [NSString stringWithFormat:@"%@ (Không chở người: Hủy sạch Bike) -> BẤM [X]", svcLabel];
            }
            return OrderActionTapRejectX;
        }
        if (fare <= 0) {
            if (outReason) *outReason = @"Đang chờ giá đơn Bike...";
            return OrderActionWaitRetryPrice;
        }
        if (fare < config.minBikePriceVND) {
            if (outReason) {
                NSString *farNote = (arTier == ARRecoveryTierSoftBike &&
                                     config.arRecoveryMaxBikeKm > 0.5 &&
                                     sniffed.serverDistanceKm > config.arRecoveryMaxBikeKm)
                    ? [NSString stringWithFormat:@" | %.1fkm > %.1fkm cứu AR", sniffed.serverDistanceKm, config.arRecoveryMaxBikeKm]
                    : @"";
                *outReason = [NSString stringWithFormat:@"%@ (%ldđ%@ < %ldđ - Không chở người%@) -> BẤM [X]",
                              svcLabel, (long)fare, discNote, (long)config.minBikePriceVND, farNote];
            }
            return OrderActionTapRejectX;
        }
        if (!config.autoAcceptBike) {
            if (outReason) *outReason = [NSString stringWithFormat:@"%@ (%ldđ%@ >= %ldđ, Tự nhận đang TẮT)",
                                         svcLabel, (long)fare, discNote, (long)config.minBikePriceVND];
            return OrderActionSkipDisabled;
        }
        if (outReason) {
            *outReason = [NSString stringWithFormat:@"%@ (%ldđ%@ >= %ldđ) -> NHẬN CHUYẾN",
                          svcLabel, (long)fare, discNote, (long)config.minBikePriceVND];
        }
        return OrderActionTapAccept;
    }

    // 3. Standard Auto-Accept for Express Delivery & Unfiltered Bike
    if (!config.autoAcceptBike) {
        if (outReason) *outReason = [NSString stringWithFormat:@"%@ (Tự nhận đang TẮT)", svcLabel];
        return OrderActionSkipDisabled;
    }
    if (outReason) {
        *outReason = (fare > 0)
            ? [NSString stringWithFormat:@"%@ (%ldđ%@) -> NHẬN CHUYẾN", svcLabel, (long)fare, discNote]
            : [NSString stringWithFormat:@"%@ -> NHẬN CHUYẾN", svcLabel];
    }
    return OrderActionTapAccept;
}

- (OrderActionType)evaluateNonFoodActionForSniffedOrder:(GSMSniffedOrder *)sniffed
                                                 config:(FilterConfig *)config
                                              outReason:(NSString * __strong *)outReason {
    return [self evaluateNonFoodActionForSniffedOrder:sniffed
                                               config:config
                                            outReason:outReason
                              outIsARRecoveryOverride:NULL
                                  outIsAR50CliffHold:NULL];
}

- (OrderActionType)evaluateGreenFoodSniffedOrder:(GSMSniffedOrder *)sniffed
                                          config:(FilterConfig *)config
                                       outReason:(NSString * __strong *)outReason
                         outIsARRecoveryOverride:(BOOL *)outAROverride {
    return [self evaluateGreenFoodSniffedOrder:sniffed
                                        config:config
                                     outReason:outReason
                       outIsARRecoveryOverride:outAROverride
                           outIsAR50CliffHold:NULL];
}

- (OrderActionType)evaluateGreenFoodSniffedOrder:(GSMSniffedOrder *)sniffed
                                          config:(FilterConfig *)config
                                       outReason:(NSString * __strong *)outReason
                         outIsARRecoveryOverride:(BOOL *)outAROverride
                             outIsAR50CliffHold:(BOOL *)outCliffHold {
    if (outAROverride) *outAROverride = NO;
    if (outCliffHold)  *outCliffHold  = NO;
    if (!sniffed || !config || !sniffed.isGreenFood) {
        if (outReason) *outReason = @"";
        return OrderActionNone;
    }

    NSInteger fare     = resolvedOriginalFareFromSniffed(sniffed);
    NSString *discNote = discountNoteForSniffed(sniffed);
    NSString *sName    = sniffed.pickupName ?: @"";
    NSString *sShort   = sniffed.pickupShortAddress ?: @"";
    NSString *pTit     = (sName.length > 0 && sShort.length > 0 && ![sShort.lowercaseString containsString:sName.lowercaseString])
        ? [NSString stringWithFormat:@"%@ - %@", sName, sShort]
        : (sShort.length > 0 ? sShort : sName);
    NSString *pSub     = sniffed.pickupFullAddress ?: pTit;
    NSString *dTit     = sniffed.dropoffShortAddress ?: (sniffed.dropoffName ?: @"");
    NSString *dSub     = sniffed.dropoffFullAddress ?: dTit;

    double nextARIfReject = 100.0;
    BOOL cliffBreach      = [self activeWouldRejectBreach50FloorWithConfig:config outNextAR:&nextARIfReject];
    ARRecoveryTier arTier = config.arGuardEnabled ? [self activeARRecoveryTier] : ARRecoveryTierNormal;
    double arPct          = [self activeAREffectivePct];
    BOOL allowCleanFoodAR = (arTier == ARRecoveryTierSoftAllClean) || cliffBreach;

    if (config.rejectAllFood && !allowCleanFoodAR) {
        NSString *foodTag = sniffed.serviceDisplayName.length > 0 ? sniffed.serviceDisplayName : @"Food";
        if (outReason) {
            *outReason = [NSString stringWithFormat:@"Green Food [%@] (Chế độ Hủy sạch Food) -> BẤM [X]", foodTag];
        }
        return OrderActionTapRejectX;
    }

    if (fare <= 0 && !allowCleanFoodAR) {
        if (outReason) *outReason = @"Đang chờ giá đơn Green Food...";
        return OrderActionWaitRetryPrice;
    }

    // Run Gate 1 (TTTM / Basement / Crowded Chains / >=maxOrders) ALWAYS — Tier 1 Hard Rejects NEVER auto-accept!
    NSInteger evalFare = (fare > 0) ? fare : 15000;
    FoodFilterEvaluation *eval = [[HanoiFoodFilterEngine sharedEngine] evaluateGreenFoodWithFare:evalFare
                                                                                     pickupTitle:pTit
                                                                                  pickupSubtitle:pSub
                                                                                    dropoffTitle:dTit
                                                                                 dropoffSubtitle:dSub
                                                                                    sniffedOrder:sniffed
                                                                                          config:config
                                                                                      retryCount:3];
    if (!eval || eval.decision == FoodFilterDecisionWaitTextLoading) {
        if (outReason) *outReason = eval.reasonSummary ?: @"Đang chờ load địa chỉ Green Food...";
        return OrderActionWaitRetryPrice;
    }

    if (eval.decision == FoodFilterDecisionRejectHard) {
        // Tier 1 Hard Reject (TTTM / Basement / Crowded Chain / Overloaded Merchant):
        // On 50% Cliff Breach -> NEVER auto-tap [X] (would drop AR < 50% & re-lock Auto-Accept!) -> HOLD for manual choice!
        if (cliffBreach) {
            if (outCliffHold) *outCliffHold = YES;
            if (outReason) {
                *outReason = [NSString stringWithFormat:@"[VÁCH 50%%] %@ (Bấm [X] tụt %.1f%% < 50%% bị khóa Auto!) -> DỪNG [X] TỰ CHỌN!",
                              eval.reasonSummary ?: @"Food cấm", nextARIfReject];
            }
            return OrderActionSkipDisabled;
        }
        if (outReason) {
            *outReason = (discNote.length > 0 && eval.reasonSummary.length > 0)
                ? [eval.reasonSummary stringByAppendingString:discNote]
                : eval.reasonSummary;
        }
        return OrderActionTapRejectX;
    }

    if (eval.decision == FoodFilterDecisionAccept && !config.rejectAllFood) {
        if (outReason) {
            *outReason = (discNote.length > 0 && eval.reasonSummary.length > 0)
                ? [eval.reasonSummary stringByAppendingString:discNote]
                : eval.reasonSummary;
        }
        return OrderActionTapAccept;
    }

    // Clean shop that would normally be Soft-Rejected (either rejectAllFood OR low-price/short-distance):
    // Under Tier 2 Critical AR Recovery OR 50% Cliff Guard, ACCEPT this clean shop to keep AR >= 50%!
    if (allowCleanFoodAR) {
        if (outAROverride) *outAROverride = YES;
        if (outReason) {
            NSString *badge = cliffBreach ? arCliffBadgeTag(nextARIfReject) : arBadgeTag(arTier, arPct);
            NSString *distTxt = (eval.estimatedDistanceKm >= 0.1)
                ? [NSString stringWithFormat:@" • %.1fkm", eval.estimatedDistanceKm]
                : (sniffed.serverDistanceKm >= 0.1 ? [NSString stringWithFormat:@" • %.1fkm", sniffed.serverDistanceKm] : @"");
            *outReason = (fare > 0)
                ? [NSString stringWithFormat:@"%@ Food quán sạch (%ldđ%@%@) -> NHẬN KÉO TỈ LỆ",
                   badge, (long)fare, discNote, distTxt]
                : [NSString stringWithFormat:@"%@ Food quán sạch%@ -> NHẬN KÉO TỈ LỆ",
                   badge, distTxt];
        }
        return OrderActionTapAccept;
    }

    if (outReason) {
        *outReason = (discNote.length > 0 && eval.reasonSummary.length > 0)
            ? [eval.reasonSummary stringByAppendingString:discNote]
            : eval.reasonSummary;
    }
    return OrderActionTapRejectX;
}

- (PreEvaluatedOrderEntry *)evaluateOrFetchCachedOrder:(GSMSniffedOrder *)sniffed
                                            withConfig:(FilterConfig *)config {
    if (!sniffed || sniffed.orderId.length != 26 || !config) return nil;
    if (!sniffed.isGreenFood && !sniffed.isBikeOrExpress) return nil;

    NSString *cfgSig = [self configSignatureForConfig:config];
    [_preEvalLock lock];
    PreEvaluatedOrderEntry *cached = _preEvalCache[sniffed.orderId];
    if (cached && [cached.configSignature isEqualToString:cfgSig]) {
        [_preEvalLock unlock];
        return cached;
    }
    [_preEvalLock unlock];

    NSString *sName  = sniffed.pickupName ?: @"";
    NSString *sShort = sniffed.pickupShortAddress ?: @"";
    NSString *pTit = (sName.length > 0 && sShort.length > 0 && ![sShort.lowercaseString containsString:sName.lowercaseString])
        ? [NSString stringWithFormat:@"%@ - %@", sName, sShort]
        : (sShort.length > 0 ? sShort : sName);
    NSString *pSub = sniffed.pickupFullAddress ?: pTit;
    NSString *dTit = sniffed.dropoffShortAddress ?: (sniffed.dropoffName ?: @"");
    NSString *dSub = sniffed.dropoffFullAddress ?: dTit;

    NSInteger fare = resolvedOriginalFareFromSniffed(sniffed);
    PreEvaluatedOrderEntry *entry = [[PreEvaluatedOrderEntry alloc] init];
    entry.orderId          = sniffed.orderId;
    entry.sniffedOrder     = sniffed;
    entry.isGreenFood      = sniffed.isGreenFood;
    entry.isPassengerBike  = sniffed.isPassengerBike;
    entry.isExpress2H      = sniffed.isExpress2H;
    entry.isShopeeExpress2H = sniffed.isShopeeExpress2H;
    entry.pickupTitle      = pTit ?: @"";
    entry.pickupSubtitle   = pSub ?: @"";
    entry.dropoffTitle     = dTit ?: @"";
    entry.dropoffSubtitle  = dSub ?: @"";
    entry.configSignature  = cfgSig;

    NSString *baseFp = [self buildOrderFingerprintForFood:sniffed.isGreenFood
                                                 priceVND:fare
                                              pickupTitle:(pTit.length > 0 ? pTit : pSub)
                                             dropoffTitle:(dTit.length > 0 ? dTit : dSub)];
    entry.orderFingerprint = [NSString stringWithFormat:@"%@_%@", baseFp, sniffed.orderId];

    if (sniffed.isGreenFood) {
        NSString *fReason = nil;
        BOOL fAROverride = NO;
        BOOL fCliffHold = NO;
        OrderActionType fAct = [self evaluateGreenFoodSniffedOrder:sniffed
                                                            config:config
                                                         outReason:&fReason
                                           outIsARRecoveryOverride:&fAROverride
                                               outIsAR50CliffHold:&fCliffHold];
        if (fAct == OrderActionNone || fAct == OrderActionWaitRetryPrice) {
            return nil;
        }
        entry.estimatedDistanceKm  = sniffed.serverDistanceKm;
        entry.orderAction          = fAct;
        entry.orderReason          = fReason ?: @"";
        entry.isARRecoveryOverride = fAROverride;
        entry.isAR50CliffHold      = fCliffHold;
    } else {
        NSString *nfReason = nil;
        BOOL nfAROverride = NO;
        BOOL nfCliffHold = NO;
        OrderActionType nfAction = [self evaluateNonFoodActionForSniffedOrder:sniffed
                                                                       config:config
                                                                    outReason:&nfReason
                                                      outIsARRecoveryOverride:&nfAROverride
                                                          outIsAR50CliffHold:&nfCliffHold];
        if (nfAction == OrderActionNone || nfAction == OrderActionWaitRetryPrice) {
            return nil;
        }
        entry.orderAction          = nfAction;
        entry.orderReason          = nfReason ?: @"";
        entry.isARRecoveryOverride = nfAROverride;
        entry.isAR50CliffHold      = nfCliffHold;
    }

    [_preEvalLock lock];
    if (!_preEvalCache[sniffed.orderId]) {
        if (_preEvalLRU.count >= 16) {
            NSString *oldest = _preEvalLRU.firstObject;
            if (oldest) {
                [_preEvalCache removeObjectForKey:oldest];
                [_preEvalLRU removeObjectAtIndex:0];
            }
        }
        [_preEvalLRU addObject:sniffed.orderId];
    }
    _preEvalCache[sniffed.orderId] = entry;
    [_preEvalLock unlock];

    return entry;
}

- (void)preEvaluateSniffedOrder:(GSMSniffedOrder *)sniffedOrder
                     withConfig:(FilterConfig *)config {
    [self evaluateOrFetchCachedOrder:sniffedOrder withConfig:config];
}

- (ScreenAnalysis *)tryFastMicroStripAnalysisOnImage:(CIImage *)ciImage
                                          screenSize:(CGSize)screenSize
                                    hasBottomTealBar:(BOOL)hasBottomTealBar
                                   hasTopWhiteHeader:(BOOL)hasTopWhiteHeader
                                  headerIconWarmFood:(BOOL)headerIconWarmFood
                                  headerIconCoolRide:(BOOL)headerIconCoolRide
                                 hasLobbyPowerButton:(BOOL)hasLobbyPowerButton
                                              config:(FilterConfig *)config {
    if (!ciImage || !config) return nil;

    // LOCK 2 (Pixel Sensor Dual-Lock):
    // Both bottom teal bar (y ~ 640pt) AND top white card header (y ~ 52pt) must be simultaneously present!
    // This guarantees FittedSheets.SheetViewController has finished sliding all the way up to y=52pt AND is not covered by a banner.
    if (!hasBottomTealBar || !hasTopWhiteHeader) {
        return nil;
    }

    // LOCK 3 (Anti-Lobby Lock):
    // Lobby [Power] circle at (40, 455) must be covered by the order sheet.
    if (hasLobbyPowerButton) {
        return nil;
    }

    // LOCK 1 (Fresh Unhandled ULID Payload Lock):
    GSMSniffedOrder *freshOrder = [[GSMOrderPayloadSniffer sharedSniffer] peekFreshUnverifiedOrderWithConfig:config maxAgeSec:7.5];
    if (!freshOrder || freshOrder.orderId.length != 26) {
        return nil;
    }
    if ([[GSMOrderPayloadSniffer sharedSniffer] isOrderIdHandled:freshOrder.orderId]) {
        return nil;
    }
    if (!freshOrder.isGreenFood && !freshOrder.isBikeOrExpress) {
        return nil;
    }

    // LOCK 4 (Chromatic Service Icon Lock at (18..54, 34..70)):
    // Cool Cyan icon is strictly Passenger Ride/Bike (never Green Food).
    // IMPORTANT: Express / Express 2H / Shopee parcel box icon is ORANGE/BROWN (triggers headerIconWarmFood == YES),
    // so NEVER reject freshOrder.isExpressDelivery when headerIconWarmFood == YES — only guard Passenger Bike!
    if (freshOrder.isGreenFood && headerIconCoolRide) {
        return nil;
    }
    if (freshOrder.isPassengerBike && headerIconWarmFood) {
        return nil;
    }

    PreEvaluatedOrderEntry *preEval = [self evaluateOrFetchCachedOrder:freshOrder withConfig:config];
    if (!preEval || preEval.orderAction == OrderActionNone) {
        return nil;
    }

    // LOCK 5 (Dual-Strip Micro-OCR ~15ms):
    // Stitch Top Header Strip (uiY = 20..140pt, height 120pt) directly onto Bottom Button Strip (uiY = 582..H, height 85pt)
    // with ZERO vertical gap so Vision only processes a 375x205pt image (~30% of screen area) in a single ~15ms pass!
    CGRect extent = ciImage.extent;
    if (extent.size.width < 100.0 || extent.size.height < 200.0 || screenSize.width < 100.0 || screenSize.height < 400.0) {
        return nil;
    }

    CGFloat topStripMinUIY = 20.0;
    CGFloat topStripMaxUIY = 140.0;
    CGFloat topStripUIH    = topStripMaxUIY - topStripMinUIY; // 120pt
    CGFloat botStripMinUIY = MAX(topStripMaxUIY + 40.0, screenSize.height - 85.0); // 582pt on 667pt screen
    CGFloat botStripUIH    = screenSize.height - botStripMinUIY; // 85pt
    CGFloat totalStripUIH  = topStripUIH + botStripUIH; // 205pt

    CGFloat scaleY = extent.size.height / screenSize.height;

    CGRect ciBotRect = CGRectMake(extent.origin.x,
                                  extent.origin.y,
                                  extent.size.width,
                                  botStripUIH * scaleY);
    CGRect ciTopRect = CGRectMake(extent.origin.x,
                                  extent.origin.y + (screenSize.height - topStripMaxUIY) * scaleY,
                                  extent.size.width,
                                  topStripUIH * scaleY);

    CIImage *botCrop = [[ciImage imageByCroppingToRect:ciBotRect]
        imageByApplyingTransform:CGAffineTransformMakeTranslation(-ciBotRect.origin.x, -ciBotRect.origin.y)];
    CIImage *topCrop = [[ciImage imageByCroppingToRect:ciTopRect]
        imageByApplyingTransform:CGAffineTransformMakeTranslation(-ciTopRect.origin.x, -ciTopRect.origin.y + (botStripUIH * scaleY))];
    CIImage *compositeStrip = [topCrop imageByCompositingOverImage:botCrop];

    __block NSMutableArray<OCRTextBlock *> *stripBlocks = [NSMutableArray arrayWithCapacity:12];

    @autoreleasepool {
        VNRecognizeTextRequest *req = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *request, NSError *error) {
            if (error) return;
            for (VNRecognizedTextObservation *obs in request.results) {
                VNRecognizedText *top = [[obs topCandidates:1] firstObject];
                if (!top || top.string.length == 0) continue;

                CGRect bb = obs.boundingBox;
                CGFloat uiX = bb.origin.x * screenSize.width;
                CGFloat uiW = bb.size.width * screenSize.width;
                CGFloat stripUIH = bb.size.height * totalStripUIH;
                CGFloat stripUIY = (1.0 - (bb.origin.y + bb.size.height)) * totalStripUIH;
                CGFloat stripCenterY = stripUIY + stripUIH * 0.5;

                // Map stitched strip coordinate back to exact full-screen UI Y coordinate:
                CGFloat fullUIY = (stripCenterY < topStripUIH)
                    ? (topStripMinUIY + stripUIY)
                    : (botStripMinUIY + (stripUIY - topStripUIH));
                CGFloat fullCenterY = fullUIY + stripUIH * 0.5;

                // Ignore iOS status bar (< 21pt)
                if (fullCenterY < MAX(21.0, screenSize.height * 0.0315)) {
                    continue;
                }

                OCRTextBlock *blk = [[OCRTextBlock alloc] init];
                blk.rawText  = top.string;
                blk.normText = NormalizeVNText(top.string);
                blk.uiRect   = CGRectMake(uiX, fullUIY, uiW, stripUIH);
                blk.uiCenter = CGPointMake(uiX + uiW * 0.5, fullCenterY);
                [stripBlocks addObject:blk];
            }
        }];

        req.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        req.usesLanguageCorrection = NO;
        if (@available(iOS 16.0, *)) {
            req.recognitionLanguages = @[@"vi-VN", @"en-US"];
        } else {
            req.recognitionLanguages = @[@"en-US"];
        }

        NSDictionary *vnOpts = _ciContext ? @{ VNImageOptionCIContext: _ciContext } : @{};
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCIImage:compositeStrip options:vnOpts];
        [handler performRequests:@[req] error:nil];
    }

    if (stripBlocks.count == 0) {
        return nil;
    }

    NSArray<OCRTextBlock *> *rowMerged = [self buildRowMergedBlocksFrom:stripBlocks];
    NSMutableArray<OCRTextBlock *> *scanBlocks = [NSMutableArray arrayWithCapacity:(stripBlocks.count + rowMerged.count)];
    [scanBlocks addObjectsFromArray:rowMerged];
    [scanBlocks addObjectsFromArray:stripBlocks];

    OCRTextBlock *acceptBlock  = nil;
    OCRTextBlock *cuocPhiBlock = nil;

    for (OCRTextBlock *b in scanBlocks) {
        NSString *t = b.normText;

        // Hard guard: reject immediately if any Active Trip, Lobby, or Collapsible Stop header appears in either strip!
        // Note: SameDay/Express 2H Combo popups show "1 điểm nhận • 4 điểm giao" BELOW the header (y ~ 95..155pt),
        // so only hard-reject bare stop labels ("diem giao"/"diem nhan"/"diem don"/"diem den") when they occupy the
        // in-trip top navigation bar (y < 85pt) without an actual service title.
        BOOL isTopBarStopLabel = (b.uiCenter.y < 85.0 &&
                                  ![self headerNormMatchesNonFoodService:t] &&
                                  ![self headerNormMatchesFood:t] &&
                                  ([t containsString:@"diem giao"] ||
                                   [t containsString:@"diem nhan"] ||
                                   [t containsString:@"diem don"] ||
                                   [t containsString:@"diem den"]));
        if (isTopBarStopLabel ||
            [t containsString:@"mo nhan chuyen"] ||
            [t containsString:@"dang truc tuyen"] ||
            [t containsString:@"xac nhan hoan thanh"] ||
            [t containsString:@"mo rong"] ||
            [t containsString:@"thu gon"] ||
            [t containsString:@"da den diem"] ||
            [t containsString:@"da den quan"] ||
            [t containsString:@"da lay hang"] ||
            [t containsString:@"bat dau giao"] ||
            [t containsString:@"bat dau chuyen"] ||
            [t containsString:@"hoan thanh chuyen"] ||
            [t containsString:@"hoan thanh don"] ||
            [t containsString:@"giao hang thanh cong"] ||
            [t containsString:@"chup anh"] ||
            [t containsString:@"huy chuyen"] ||
            [t containsString:@"huy don"]) {
            return nil;
        }

        if (!cuocPhiBlock && b.uiCenter.y < topStripMaxUIY) {
            if ([t containsString:@"cuoc phi"] ||
                [t containsString:@"cuocphi"] ||
                [t containsString:@"tong cuoc"] ||
                [t containsString:@"phi giao"] ||
                [t containsString:@"tong thu nhap"]) {
                cuocPhiBlock = b;
            }
        }

        if (!acceptBlock && b.uiCenter.y > screenSize.height * 0.82) {
            BOOL isNotLobbyOrStop = (![t containsString:@"mo nhan"] &&
                                     ![t containsString:@"tat nhan"] &&
                                     ![t containsString:@"ngung nhan"] &&
                                     ![t containsString:@"da nhan"] &&
                                     ![t containsString:@"xac nhan"] &&
                                     ![t containsString:@"nhan hang"] &&
                                     ![t containsString:@"da den"] &&
                                     ![t containsString:@"bat dau"] &&
                                     ![t containsString:@"giao hang"] &&
                                     ![t containsString:@"lay hang"] &&
                                     ![t containsString:@"hoan thanh"] &&
                                     ![t containsString:@"chuyen cua toi"]);
            if (isNotLobbyOrStop &&
                ([t containsString:@"nhan chuyen"] ||
                 [t containsString:@"nhanchuyen"] ||
                 [t containsString:@"nhan chuven"] ||
                 [t containsString:@"nhan chuy"] ||
                 [t containsString:@"nhan don"] ||
                 [t containsString:@"nhandon"] ||
                 [t containsString:@"nhan ngay"] ||
                 [t containsString:@"nhanngay"] ||
                 [t containsString:@"chap nhan"] ||
                 [t containsString:@"chapnhan"])) {
                acceptBlock = b;
            }
        }
    }

    // Bottom button MUST explicitly read "Nhận chuyến" (never partial guess in micro-strip mode!)
    if (!acceptBlock) {
        return nil;
    }

    // Inspect Top Header Strip blocks (y = 20..92pt)
    CGFloat headerMaxY = cuocPhiBlock ? MAX(68.0, cuocPhiBlock.uiCenter.y - 10.0) : 92.0;
    NSMutableArray<OCRTextBlock *> *headerBlocks = [NSMutableArray array];
    NSInteger alignedStripFare = 0;
    NSInteger fallbackStripFare = 0;

    for (OCRTextBlock *b in stripBlocks) {
        if (b.uiCenter.y >= 20.0 && b.uiCenter.y <= headerMaxY && b.uiCenter.x < screenSize.width * 0.84) {
            [headerBlocks addObject:b];
        }
        if (b.uiCenter.y >= 22.0 && b.uiCenter.y <= topStripMaxUIY && b.uiCenter.x >= screenSize.width * 0.38) {
            NSInteger f = [self extractFareVNDFromString:b.rawText];
            if (f > 0) {
                if (cuocPhiBlock && fabs(b.uiCenter.y - cuocPhiBlock.uiCenter.y) <= 22.0) {
                    if (f > alignedStripFare) alignedStripFare = f;
                } else if (f > fallbackStripFare) {
                    fallbackStripFare = f;
                }
            }
        }
    }
    NSInteger stripFare = (alignedStripFare > 0) ? alignedStripFare : fallbackStripFare;

    [headerBlocks sortUsingComparator:^NSComparisonResult(OCRTextBlock *a, OCRTextBlock *b) {
        if (a.uiCenter.x < b.uiCenter.x) return NSOrderedAscending;
        if (a.uiCenter.x > b.uiCenter.x) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    NSMutableArray<NSString *> *headerNormParts = [NSMutableArray array];
    NSMutableArray<NSString *> *headerRawParts  = [NSMutableArray array];
    OCRTextBlock *foodAnchorBlk = nil;
    for (OCRTextBlock *hb in headerBlocks) {
        [headerNormParts addObject:hb.normText];
        [headerRawParts addObject:hb.rawText];
        // ONLY latch foodAnchorBlk onto actual recognized Xanh SM service header tokens ("Green Food", "Express", "Siêu tốc", etc.).
        // NEVER fall back to arbitrary unmatched headerBlocks, otherwise a Zalo/SMS notification banner covering y=20..80pt
        // would set foodAnchorBlk != nil and defeat headerWasCoveredByBanner!
        if (!foodAnchorBlk &&
            ([self headerNormMatchesFood:hb.normText] ||
             [self headerNormMatchesNonFoodService:hb.normText])) {
            foodAnchorBlk = hb;
        }
    }

    NSString *joinedHeaderNorm = [headerNormParts componentsJoinedByString:@" "];
    NSString *joinedHeaderRaw  = [headerRawParts componentsJoinedByString:@" "];
    BOOL isStripHeaderNonFood  = [self headerNormMatchesNonFoodService:joinedHeaderNorm];
    BOOL isStripHeaderFood     = (!isStripHeaderNonFood && [self headerNormMatchesFood:joinedHeaderNorm]);
    for (OCRTextBlock *hb in headerBlocks) {
        if (!isStripHeaderNonFood && [self headerNormMatchesNonFoodService:hb.normText]) {
            isStripHeaderNonFood = YES;
            isStripHeaderFood    = NO;
        } else if (!isStripHeaderNonFood && !isStripHeaderFood && [self headerNormMatchesFood:hb.normText]) {
            isStripHeaderFood = YES;
        }
    }

    // Require positive top-card header evidence:
    // - Green Food MUST have explicit Food text in top strip (NEVER trust orange icon pixels alone — Express 2H box icon is orange!)
    // - Express Delivery accepts explicit NonFood header OR fee header (while !isStripHeaderFood), because Express icon is orange
    // - Passenger Bike accepts explicit NonFood header OR Cool Cyan icon + fee header
    if (freshOrder.isGreenFood) {
        if (isStripHeaderNonFood || !isStripHeaderFood) {
            return nil;
        }
    } else if (freshOrder.isExpressDelivery) {
        if (isStripHeaderFood) return nil;
        if (!isStripHeaderNonFood && cuocPhiBlock == nil) {
            return nil;
        }
    } else if (freshOrder.isBikeOrExpress) {
        if (isStripHeaderFood) return nil;
        if (!isStripHeaderNonFood && !(headerIconCoolRide && cuocPhiBlock != nil)) {
            return nil;
        }
    }

    // If top strip OCR also read a fare, verify it matches one of the payload's fee fields (original totalFee, totalPay, or baseFee)
    NSInteger freshOrigFare = resolvedOriginalFareFromSniffed(freshOrder);
    if (stripFare >= 8000 && freshOrigFare >= 8000) {
        if (stripFare != freshOrder.originalFareVND &&
            stripFare != freshOrder.totalFeeVND &&
            stripFare != freshOrder.totalPayVND &&
            stripFare != freshOrder.baseFeeVND) {
            return nil;
        }
    }

    // v5.6.16 Express Closer-Dropoff Safety Guard:
    // If Express closer-dropoff filter is active & applicable to this order, and the JSON payload omitted
    // Driver->Pickup distance (estimate_distance_arrival) or Delivery distance, NEVER blindly SNIPE-accept in 0ms!
    // Fall through to Full OCR (+40ms) to read the exact popup pickup km line ("2.8 km • 1 điểm nhận • 1 điểm giao")
    // and measure Pickup -> Dropoff road distance before deciding!
    if (freshOrder.isExpressDelivery &&
        config.expressRejectCloserDropoff &&
        preEval.orderAction == OrderActionTapAccept) {
        BOOL grpApplies = (!freshOrder.isGroupOrder || config.expressCloserApplyToGroup);
        BOOL fareExempt = (config.expressCloserExemptFareVND > 0 && freshOrigFare >= config.expressCloserExemptFareVND);
        if (grpApplies && !fareExempt &&
            (freshOrder.pickupDistanceKm < 0.01 || freshOrder.serverDistanceKm < 0.01)) {
            return nil;
        }
    }

    // All 5 Anti-Mis-Tap Locks PASSED! Construct ScreenAnalysis in ~15ms:
    ScreenAnalysis *res = [[ScreenAnalysis alloc] init];
    res.offlinePowerPoint      = CGPointMake(config.manualOfflineX, config.manualOfflineY);
    res.onlineStartPoint       = CGPointMake(config.manualOnlineX, config.manualOnlineY);
    res.hasOrderPopup          = YES;
    res.isGreenFood            = freshOrder.isGreenFood;
    res.isPassengerBike        = preEval.isPassengerBike;
    res.isExpress2H            = preEval.isExpress2H;
    res.isShopeeExpress2H      = preEval.isShopeeExpress2H;
    res.sniffedOrderId         = freshOrder.orderId;
    res.priceVerifiedByPayload = YES;
    res.detectedPriceVND       = freshOrigFare;
    res.detectedServiceTitle   = (freshOrder.serviceDisplayName.length > 0) ? freshOrder.serviceDisplayName : (joinedHeaderRaw ?: @"");
    res.pickupTitle            = preEval.pickupTitle;
    res.pickupSubtitle         = preEval.pickupSubtitle;
    res.dropoffTitle           = preEval.dropoffTitle;
    res.dropoffSubtitle          = preEval.dropoffSubtitle;
    res.estimatedDistanceKm      = (preEval.estimatedDistanceKm > 0.05) ? preEval.estimatedDistanceKm : freshOrder.serverDistanceKm;
    res.detectedPickupDistanceKm = freshOrder.pickupDistanceKm;
    res.orderFingerprint         = preEval.orderFingerprint;
    res.orderAction            = preEval.orderAction;
    res.isARRecoveryOverride   = preEval.isARRecoveryOverride;
    res.isAR50CliffHold        = preEval.isAR50CliffHold;
    res.orderReason            = [NSString stringWithFormat:@"[⚡SNIPE] %@", preEval.orderReason ?: @""];
    res.ocrBlockCount          = stripBlocks.count;

    NSMutableArray<NSString *> *previewArr = [NSMutableArray array];
    for (NSUInteger i = 0; i < MIN((NSUInteger)6, stripBlocks.count); i++) {
        [previewArr addObject:stripBlocks[i].rawText];
    }
    res.ocrSampleSummary = [previewArr componentsJoinedByString:@" | "];

    if (preEval.orderAction == OrderActionTapAccept) {
        res.orderTargetPoint = [self computeAcceptPointWithAcceptBlock:acceptBlock
                                                            screenSize:screenSize
                                                                config:config];
    } else if (preEval.orderAction == OrderActionTapRejectX) {
        res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                         cuocPhiBlock:cuocPhiBlock
                                                           screenSize:screenSize
                                                               config:config];
    }

    return res;
}

- (ScreenAnalysis *)analyzeScreenImage:(CIImage *)ciImage
                            screenSize:(CGSize)screenSize
                                config:(FilterConfig *)config
                       priceRetryCount:(NSInteger)retryCount {
    return [self analyzeScreenImage:ciImage
                         screenSize:screenSize
                         yellowDotY:0.0
                   hasBottomTealBar:NO
                  hasTopWhiteHeader:NO
                 headerIconWarmFood:NO
                 headerIconCoolRide:NO
                hasLobbyPowerButton:NO
                             config:config
                    priceRetryCount:retryCount];
}

- (ScreenAnalysis *)analyzeScreenImage:(CIImage *)ciImage
                            screenSize:(CGSize)screenSize
                            yellowDotY:(double)yellowDotY
                                config:(FilterConfig *)config
                       priceRetryCount:(NSInteger)retryCount {
    return [self analyzeScreenImage:ciImage
                         screenSize:screenSize
                         yellowDotY:yellowDotY
                   hasBottomTealBar:NO
                  hasTopWhiteHeader:NO
                 headerIconWarmFood:NO
                 headerIconCoolRide:NO
                hasLobbyPowerButton:NO
                             config:config
                    priceRetryCount:retryCount];
}

- (ScreenAnalysis *)analyzeScreenImage:(CIImage *)ciImage
                            screenSize:(CGSize)screenSize
                            yellowDotY:(double)yellowDotY
                      hasBottomTealBar:(BOOL)hasBottomTealBar
                     hasTopWhiteHeader:(BOOL)hasTopWhiteHeader
                    headerIconWarmFood:(BOOL)headerIconWarmFood
                    headerIconCoolRide:(BOOL)headerIconCoolRide
                                config:(FilterConfig *)config
                       priceRetryCount:(NSInteger)retryCount {
    return [self analyzeScreenImage:ciImage
                         screenSize:screenSize
                         yellowDotY:yellowDotY
                   hasBottomTealBar:hasBottomTealBar
                  hasTopWhiteHeader:hasTopWhiteHeader
                 headerIconWarmFood:headerIconWarmFood
                 headerIconCoolRide:headerIconCoolRide
                hasLobbyPowerButton:NO
                             config:config
                    priceRetryCount:retryCount];
}

- (ScreenAnalysis *)analyzeScreenImage:(CIImage *)ciImage
                            screenSize:(CGSize)screenSize
                            yellowDotY:(double)yellowDotY
                      hasBottomTealBar:(BOOL)hasBottomTealBar
                     hasTopWhiteHeader:(BOOL)hasTopWhiteHeader
                    headerIconWarmFood:(BOOL)headerIconWarmFood
                    headerIconCoolRide:(BOOL)headerIconCoolRide
                   hasLobbyPowerButton:(BOOL)hasLobbyPowerButton
                                config:(FilterConfig *)config
                       priceRetryCount:(NSInteger)retryCount {
    ScreenAnalysis *res = [[ScreenAnalysis alloc] init];
    res.offlinePowerPoint = CGPointMake(config.manualOfflineX, config.manualOfflineY);
    res.onlineStartPoint  = CGPointMake(config.manualOnlineX, config.manualOnlineY);

    if (!ciImage) return res;

    // Fast Path (~15ms): Dual-Strip Micro-OCR + 5 Anti-Mis-Tap Locks when fresh payload is ready!
    // Automatically falls back to Full-Screen OCR below in the same cycle if any of the 5 locks fails.
    ScreenAnalysis *fastRes = [self tryFastMicroStripAnalysisOnImage:ciImage
                                                          screenSize:screenSize
                                                    hasBottomTealBar:hasBottomTealBar
                                                   hasTopWhiteHeader:hasTopWhiteHeader
                                                  headerIconWarmFood:headerIconWarmFood
                                                  headerIconCoolRide:headerIconCoolRide
                                                 hasLobbyPowerButton:hasLobbyPowerButton
                                                              config:config];
    if (fastRes) {
        return fastRes;
    }

    __block NSMutableArray<OCRTextBlock *> *blocks = [NSMutableArray array];

    @autoreleasepool {
        VNRecognizeTextRequest *req = [[VNRecognizeTextRequest alloc] initWithCompletionHandler:^(VNRequest *request, NSError *error) {
            if (error) return;
            for (VNRecognizedTextObservation *obs in request.results) {
                VNRecognizedText *top = [[obs topCandidates:1] firstObject];
                if (!top || top.string.length == 0) continue;

                CGRect bb = obs.boundingBox;
                CGFloat uiX = bb.origin.x * screenSize.width;
                CGFloat uiW = bb.size.width * screenSize.width;
                CGFloat uiH = bb.size.height * screenSize.height;
                CGFloat uiY = (1.0 - (bb.origin.y + bb.size.height)) * screenSize.height;
                CGFloat centerY = uiY + uiH * 0.5;

                // Ignore top iOS Status Bar strip (y < 21pt on iPhone 8 375x667) so carrier/clock/StealthStatusPillHUD text is 100% invisible to OCR
                if (centerY < MAX(21.0, screenSize.height * 0.0315)) {
                    continue;
                }

                OCRTextBlock *blk = [[OCRTextBlock alloc] init];
                blk.rawText  = top.string;
                blk.normText = NormalizeVNText(top.string);
                blk.uiRect   = CGRectMake(uiX, uiY, uiW, uiH);
                blk.uiCenter = CGPointMake(uiX + uiW * 0.5, centerY);
                [blocks addObject:blk];
            }
        }];

        req.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
        req.usesLanguageCorrection = NO;
        if (@available(iOS 16.0, *)) {
            req.recognitionLanguages = @[@"vi-VN", @"en-US"];
        } else {
            req.recognitionLanguages = @[@"en-US"];
        }

        NSDictionary *vnOpts = _ciContext ? @{ VNImageOptionCIContext: _ciContext } : @{};
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCIImage:ciImage options:vnOpts];
        [handler performRequests:@[req] error:nil];
    }

    if (blocks.count == 0) {
        res.ocrBlockCount = 0;
        res.ocrSampleSummary = @"(Không đọc được chữ nào)";
        return res;
    }

    res.ocrBlockCount = blocks.count;
    NSMutableArray<NSString *> *previewArr = [NSMutableArray array];
    for (NSUInteger i = 0; i < MIN((NSUInteger)6, blocks.count); i++) {
        [previewArr addObject:blocks[i].rawText];
    }
    res.ocrSampleSummary = [previewArr componentsJoinedByString:@" | "];

    // 1. Scan all blocks once to classify screen markers
    OCRTextBlock *cuocPhiBlock       = nil;
    OCRTextBlock *acceptBlock        = nil;
    OCRTextBlock *moNhanChuyenBlock  = nil;
    OCRTextBlock *dangTrucTuyenBlk   = nil;
    OCRTextBlock *xacNhanHTBlk       = nil;
    OCRTextBlock *hanhKhachBlk       = nil;
    OCRTextBlock *dieuHuongBlk       = nil;
    OCRTextBlock *daDenDiemDonBlk    = nil;
    OCRTextBlock *hoanThanhChuyenBlk = nil;
    OCRTextBlock *confirmOfflineBlk  = nil;
    OCRTextBlock *rejectConfirmBlk   = nil;
    OCRTextBlock *kmSummaryBlk       = nil;

    BOOL hasPassengerRoute = NO; // 'điểm đến' hoặc 'Insurance' (đặc quyền của Bike chở người)
    BOOL hasDeliveryRoute  = NO; // 'điểm nhận' hoặc 'điểm giao' (chung cho cả Express & Food)
    BOOL hasPaymentTag     = NO; // 'Tiền mặt' hoặc 'Thẻ/Ví'
    BOOL hasAnyTripBottomBtn = NO; // 'Đã đến điểm...', 'Đã lấy hàng', 'Hoàn thành...' (Bike + Express + Food -> bảo vệ nối chuyến)
    BOOL hasTripActorLabel   = NO; // 'Hành khách', 'Người gửi', 'Người nhận', 'Khách hàng'
    BOOL hasDeliveryTripOnly = NO; // Dấu hiệu chuyến giao hàng Express / Express 2H / Food -> CHẶN bấm nút Điều hướng!
    BOOL hasNhanTinBtn     = NO;
    BOOL hasGoiDienBtn     = NO;
    BOOL hasBottomSheetTxt = NO; // 'Bạn đã lái xe liên tục', '0.0/8', '/8 tiếng', 'Trung tâm an toàn'...
    BOOL hasLobbyCardTxt   = NO; // 'Số dư ví', 'Green Now', 'Chuyến của tôi', 'Mua xe VinFast'

    // Build row-merged blocks so animated countdown bars splitting 'Nhận' | 'chuyến' (or '1 điểm' | 'đến') are ALWAYS joined cleanly!
    NSArray<OCRTextBlock *> *rowMergedBlocks = [self buildRowMergedBlocksFrom:blocks];
    NSMutableArray<OCRTextBlock *> *scanBlocks = [NSMutableArray arrayWithCapacity:(blocks.count + rowMergedBlocks.count)];
    [scanBlocks addObjectsFromArray:rowMergedBlocks]; // Check merged full phrases first so centerX/centerY spans the whole button!
    [scanBlocks addObjectsFromArray:blocks];

    CGFloat kmLineY = screenSize.height * 0.42;
    OCRTextBlock *bottomPartialAcceptBlk = nil;

    for (OCRTextBlock *b in scanBlocks) {
        NSString *t = b.normText;

        // Lobby & Payment markers
        if (!moNhanChuyenBlock && [t containsString:@"mo nhan chuyen"]) {
            if (b.uiCenter.y > screenSize.height * 0.25 && b.uiCenter.y < screenSize.height * 0.72) {
                moNhanChuyenBlock = b;
            }
        }
        if (!dangTrucTuyenBlk && b.uiCenter.y > screenSize.height * 0.55) {
            if ([t containsString:@"dang truc tuyen"]) {
                dangTrucTuyenBlk = b;
            }
        }
        if (!xacNhanHTBlk && b.uiCenter.y > screenSize.height * 0.70) {
            if ([t containsString:@"xac nhan hoan thanh"]) {
                xacNhanHTBlk = b;
            }
        }
        if (b.uiCenter.y > screenSize.height * 0.45) {
            if ([t containsString:@"so du vi"] ||
                [t containsString:@"green now"] ||
                [t containsString:@"chuyen cua toi"] ||
                [t containsString:@"mua xe vinfast"] ||
                [t containsString:@"diem den yeu thich"]) {
                hasLobbyCardTxt = YES;
            }
        }
        if (b.uiCenter.y > screenSize.height * 0.48) {
            if ([t containsString:@"lai xe lien tuc"] ||
                [t containsString:@"/8 tieng"] ||
                [t containsString:@"/ 8 tieng"] ||
                ([t containsString:@"tieng"] && [t containsString:@"phut"]) ||
                (b.uiCenter.y > screenSize.height * 0.55 && [b.rawText containsString:@"/8"] && b.rawText.length <= 12) ||
                [t containsString:@"trung tam an toan"] ||
                [t containsString:@"ho tro khan cap"] ||
                [t containsString:@"chia se hanh trinh"]) {
                hasBottomSheetTxt = YES;
            }
        }

        if (b.uiCenter.y > screenSize.height * 0.35 && b.uiCenter.y < screenSize.height * 0.85 &&
            t.length <= 22 &&
            ![b.rawText containsString:@"?"] &&
            ![t containsString:@"ban co"] &&
            ![t containsString:@"muon"] &&
            ![t containsString:@"hoan thanh"] &&
            ![t containsString:@"mo nhan"]) {
            if ([t isEqualToString:@"xac nhan"] ||
                [t isEqualToString:@"dong y"] ||
                [t isEqualToString:@"tat nhan chuyen"] ||
                [t isEqualToString:@"tat truc tuyen"] ||
                [t isEqualToString:@"ngung nhan chuyen"] ||
                [t isEqualToString:@"ngung truc tuyen"] ||
                [t isEqualToString:@"tam nghi"] ||
                [t hasPrefix:@"dong y "] ||
                [t hasPrefix:@"xac nhan "]) {
                if (!confirmOfflineBlk || b.uiCenter.y >= confirmOfflineBlk.uiCenter.y) {
                    confirmOfflineBlk = b;
                }
            }
        }

        if (b.uiCenter.y > screenSize.height * 0.38 && b.uiCenter.y < screenSize.height * 0.85 &&
            t.length <= 22 &&
            ![b.rawText containsString:@"?"] &&
            ![t containsString:@"ban co"] &&
            ![t containsString:@"muon"]) {
            if ([t isEqualToString:@"tu choi"] ||
                [t isEqualToString:@"xac nhan tu choi"] ||
                [t isEqualToString:@"xac nhan"] ||
                [t isEqualToString:@"dong y"]) {
                if (!rejectConfirmBlk || b.uiCenter.y >= rejectConfirmBlk.uiCenter.y) {
                    rejectConfirmBlk = b;
                }
            }
        }

        // Active Trip markers:
        // - Auto-Tap Blue 'Điều hướng' (hasPassengerAndNav) CHỈ kích hoạt cho chuyến Bike CHỞ KHÁCH ('Hành khách' + 'Đã đến điểm đón' / 'Hoàn thành chuyến', KHÔNG có nhãn giao hàng Express/Food)
        // - Bảo vệ nối chuyến (isAnyActiveTripScreen) vẫn nhận diện đủ cả Bike + Express + Express 2H + Food để không bao giờ tắt nhầm app khi đang chạy đơn!
        if (b.uiCenter.x < screenSize.width * 0.62 &&
            b.uiCenter.y > screenSize.height * 0.16 && b.uiCenter.y < screenSize.height * 0.78) {
            if ([t containsString:@"hanh khach"]) {
                if (!hanhKhachBlk) hanhKhachBlk = b;
                hasTripActorLabel = YES;
            } else if ([t containsString:@"nguoi gui"] ||
                       [t containsString:@"nguoi nhan"]) {
                hasTripActorLabel = YES;
                hasDeliveryTripOnly = YES;
            }
        }
        if (b.uiCenter.y > screenSize.height * 0.05 && b.uiCenter.y < screenSize.height * 0.96) {
            if ([t containsString:@"nguoi gui"] ||
                [t containsString:@"nguoi nhan"] ||
                [t containsString:@"diem giao hang"] ||
                [t containsString:@"diem nhan hang"] ||
                ([t containsString:@"diem giao"] && ([t containsString:@"mo rong"] || [t containsString:@"morong"])) ||
                ([t containsString:@"diem nhan"] && ([t containsString:@"mo rong"] || [t containsString:@"morong"])) ||
                [t containsString:@"da den diem nhan"] ||
                [t containsString:@"den diem nhan"] ||
                [t containsString:@"da den diem lay"] ||
                [t containsString:@"da lay hang"] ||
                [t containsString:@"bat dau giao"] ||
                [t containsString:@"da den diem giao"] ||
                [t containsString:@"den diem giao"] ||
                [t containsString:@"giao hang thanh cong"] ||
                [t containsString:@"xac nhan giao"] ||
                [t containsString:@"hoan thanh don"] ||
                [t containsString:@"da den quan"] ||
                [t containsString:@"da den nha hang"]) {
                hasDeliveryTripOnly = YES;
            }
        }
        if (!dieuHuongBlk && b.uiCenter.x > screenSize.width * 0.52 &&
            b.uiCenter.y > screenSize.height * 0.16 && b.uiCenter.y < screenSize.height * 0.80) {
            if ([t containsString:@"dieu huong"] || [t containsString:@"dieuhuong"]) {
                dieuHuongBlk = b;
            }
        }
        if (!daDenDiemDonBlk && b.uiCenter.y > screenSize.height * 0.72) {
            if ([t containsString:@"da den diem don"] ||
                [t containsString:@"den diem don"]) {
                daDenDiemDonBlk = b;
            }
        }
        if (!hoanThanhChuyenBlk && b.uiCenter.y > screenSize.height * 0.72) {
            if ([t containsString:@"hoan thanh chuyen"]) {
                hoanThanhChuyenBlk = b;
            }
        }
        if (b.uiCenter.y > screenSize.height * 0.72) {
            if ([t containsString:@"da den diem"] ||
                [t containsString:@"da den quan"] ||
                [t containsString:@"da den nha hang"] ||
                [t containsString:@"don khach"] ||
                [t containsString:@"bat dau chuyen"] ||
                [t containsString:@"da lay hang"] ||
                [t containsString:@"bat dau giao"] ||
                [t containsString:@"hoan thanh chuyen"] ||
                [t containsString:@"hoan thanh don"] ||
                [t containsString:@"giao hang thanh cong"] ||
                [t containsString:@"xac nhan giao"] ||
                [t containsString:@"chup anh"] ||
                [t containsString:@"cap nhat"] ||
                [t containsString:@"lien he"] ||
                [t containsString:@"huy don"] ||
                [t containsString:@"huy chuyen"]) {
                hasAnyTripBottomBtn = YES;
            }
        }
        if (b.uiCenter.y > screenSize.height * 0.60) {
            if ([t containsString:@"nhan tin"]) hasNhanTinBtn = YES;
            if ([t containsString:@"goi dien"]) hasGoiDienBtn = YES;
        }

        // Order Popup core markers (includes SameDay / Express 2H combo "Tổng cước phí" / "Phí giao hàng")
        if (!cuocPhiBlock && b.uiCenter.y < screenSize.height * 0.48) {
            if ([t containsString:@"cuoc phi"] ||
                [t containsString:@"cuocphi"] ||
                [t containsString:@"tong cuoc"] ||
                [t containsString:@"phi giao"] ||
                [t containsString:@"tong thu nhap"]) {
                cuocPhiBlock = b;
            }
        }
        if (!acceptBlock && b.uiCenter.y > screenSize.height * 0.82) {
            BOOL isNotLobbyOrStop = (![t containsString:@"mo nhan"] &&
                                     ![t containsString:@"tat nhan"] &&
                                     ![t containsString:@"ngung nhan"] &&
                                     ![t containsString:@"da nhan"] &&
                                     ![t containsString:@"xac nhan"] &&
                                     ![t containsString:@"nhan hang"] &&
                                     ![t containsString:@"diem nhan"] &&
                                     ![t containsString:@"da den"] &&
                                     ![t containsString:@"bat dau"] &&
                                     ![t containsString:@"giao hang"] &&
                                     ![t containsString:@"lay hang"] &&
                                     ![t containsString:@"huy chuyen"] &&
                                     ![t containsString:@"hoan thanh"] &&
                                     ![t containsString:@"chuyen cua toi"]);
            if (isNotLobbyOrStop &&
                ([t containsString:@"nhan chuyen"] ||
                 [t containsString:@"nhanchuyen"] ||
                 [t containsString:@"nhan chuven"] ||
                 [t containsString:@"nhan chuy"] ||
                 [t containsString:@"nhan don"] ||
                 [t containsString:@"nhandon"] ||
                 [t containsString:@"nhan ngay"] ||
                 [t containsString:@"nhanngay"] ||
                 [t containsString:@"chap nhan"] ||
                 [t containsString:@"chapnhan"])) {
                acceptBlock = b;
            } else if (!bottomPartialAcceptBlk &&
                       isNotLobbyOrStop &&
                       b.uiCenter.y > screenSize.height * 0.88 &&
                       b.uiCenter.x > screenSize.width * 0.25 &&
                       b.uiCenter.x < screenSize.width * 0.75 &&
                       ([t isEqualToString:@"nhan"] ||
                        [t hasPrefix:@"nhan "] ||
                        [t isEqualToString:@"chuyen"] ||
                        [t hasPrefix:@"chuyen ("])) {
                bottomPartialAcceptBlk = b;
            }
        }

        // Route & payment body markers (y < 0.68 * H so surge/bonus banners or chained sheets never push markers out of bounds!)
        if (b.uiCenter.y > 55.0 && b.uiCenter.y < screenSize.height * 0.68) {
            if ([t containsString:@"diem den"] ||
                [t containsString:@"diemden"] ||
                [t containsString:@"diem don"] ||
                [t containsString:@"diemdon"] ||
                [t containsString:@"insurance"] ||
                [t containsString:@"bao hiem"]) {
                hasPassengerRoute = YES;
            }
            if ([t containsString:@"diem nhan"] ||
                [t containsString:@"diemnhan"] ||
                [t containsString:@"diem giao"] ||
                [t containsString:@"diemgiao"]) {
                hasDeliveryRoute = YES;
            }
            if ([t containsString:@"tien mat"] || [t containsString:@"the/vi"] || [t containsString:@"the / vi"]) {
                hasPaymentTag = YES;
            }
            if (b.uiCenter.y < screenSize.height * 0.48 &&
                ([t containsString:@"km"] || [t containsString:@" m"]) &&
                ([t containsString:@"diem"] || [t containsString:@"cach"] || [t containsString:@"1 "] || [t containsString:@"2 "] || [t containsString:@"3 "])) {
                // Always pick the TOPMOST (lowest uiCenter.y) route summary header ("0.4 km • 1 điểm nhận • 1 điểm giao" / "0.22km • 1 điểm đến")
                // because Apple Vision returns blocks bottom-to-top!
                if (!kmSummaryBlk || b.uiCenter.y < kmSummaryBlk.uiCenter.y) {
                    kmLineY = b.uiCenter.y;
                    kmSummaryBlk = b;
                }
            }
        }
    }

    // If countdown sweep split 'Nhận' | 'chuyến (5)' and only half was recognized on an actual Order Popup
    // (STRICTLY guarded against active delivery/passenger trip screens — NEVER synthesize a fake acceptBlock without OCR text!):
    if (!acceptBlock &&
        bottomPartialAcceptBlk != nil &&
        !daDenDiemDonBlk &&
        !hoanThanhChuyenBlk &&
        !hasAnyTripBottomBtn &&
        !hasDeliveryTripOnly &&
        !hasTripActorLabel &&
        !hanhKhachBlk &&
        !dieuHuongBlk &&
        !moNhanChuyenBlock &&
        !dangTrucTuyenBlk &&
        !hasLobbyCardTxt &&
        !(hasNhanTinBtn && hasGoiDienBtn) &&
        cuocPhiBlock != nil &&
        (hasPassengerRoute || hasDeliveryRoute || hasPaymentTag)) {
        acceptBlock = bottomPartialAcceptBlk;
    }

    // 2. Populate Active Trip state first so Lobby check never conflicts with an Active Trip (chained-order safety!)
    res.isAnyActiveTripScreen = (!acceptBlock &&
                                 (hanhKhachBlk != nil ||
                                  dieuHuongBlk != nil ||
                                  daDenDiemDonBlk != nil ||
                                  hoanThanhChuyenBlk != nil ||
                                  hasTripActorLabel ||
                                  hasDeliveryTripOnly ||
                                  hasAnyTripBottomBtn ||
                                  (hasNhanTinBtn && hasGoiDienBtn)));

    // 3. Populate Lobby & Payment states (strictly guarded against active trip / order popup)
    res.isLobbyOnline          = (dangTrucTuyenBlk != nil && !res.isAnyActiveTripScreen && !acceptBlock);
    res.isLobbyOffline         = (moNhanChuyenBlock != nil && !res.isAnyActiveTripScreen && !acceptBlock);
    res.isPaymentConfirmScreen = (xacNhanHTBlk != nil);

    if (moNhanChuyenBlock && config.coordMode == CoordModeAutoOCRWithOffset) {
        res.onlineStartPoint = CGPointMake(moNhanChuyenBlock.uiCenter.x + config.onlineOffsetX,
                                           moNhanChuyenBlock.uiCenter.y + config.onlineOffsetY);
    }
    if (confirmOfflineBlk) {
        res.hasOfflineConfirmPopup = YES;
        res.confirmPopupPoint = confirmOfflineBlk.uiCenter;
    }
    if (rejectConfirmBlk) {
        res.hasRejectConfirmPopup = YES;
        res.rejectConfirmPoint = rejectConfirmBlk.uiCenter;
    }
    res.hasBlockingBottomSheet = (hasBottomSheetTxt &&
                                  !acceptBlock &&
                                  !res.isAnyActiveTripScreen &&
                                  !res.isPaymentConfirmScreen &&
                                  !res.hasOfflineConfirmPopup &&
                                  !res.hasRejectConfirmPopup);
    res.hasAnyLobbyMarker = (res.isLobbyOnline ||
                             res.isLobbyOffline ||
                             res.hasBlockingBottomSheet ||
                             (!acceptBlock && hasLobbyCardTxt));

    // 4. Inspect Service Header Bar ROI (adaptive window strictly above 'Cước phí' so mid-sheet / bonus cards work cleanly;
    // when cuocPhiBlock == nil, cap strictly to y <= 96pt so route lines "Điểm nhận / Điểm giao" never pollute headerBlocks!)
    CGFloat headerMinY = cuocPhiBlock
        ? MAX(20.0, cuocPhiBlock.uiCenter.y - 92.0)
        : 20.0;
    CGFloat headerMaxY = cuocPhiBlock
        ? MAX(68.0, cuocPhiBlock.uiCenter.y - 10.0)
        : MIN(96.0, screenSize.height * 0.16);

    NSMutableArray<OCRTextBlock *> *headerBlocks = [NSMutableArray array];
    for (OCRTextBlock *b in blocks) {
        // Exclude top iOS status bar (y < 20pt: 'Google Maps 4G 11:29') and far-right [X] button
        if (b.uiCenter.y >= headerMinY && b.uiCenter.y <= headerMaxY && b.uiCenter.x < screenSize.width * 0.84) {
            [headerBlocks addObject:b];
        }
    }
    [headerBlocks sortUsingComparator:^NSComparisonResult(OCRTextBlock *a, OCRTextBlock *b) {
        if (a.uiCenter.x < b.uiCenter.x) return NSOrderedAscending;
        if (a.uiCenter.x > b.uiCenter.x) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    NSMutableArray<NSString *> *headerNormParts = [NSMutableArray array];
    NSMutableArray<NSString *> *headerRawParts  = [NSMutableArray array];
    OCRTextBlock *foodAnchorBlk = nil;
    BOOL isHeaderNonFood = NO;
    BOOL isHeaderFood    = NO;
    for (OCRTextBlock *hb in headerBlocks) {
        [headerNormParts addObject:hb.normText];
        [headerRawParts addObject:hb.rawText];
        BOOL blkNonFood = [self headerNormMatchesNonFoodService:hb.normText];
        BOOL blkFood    = (!blkNonFood && [self headerNormMatchesFood:hb.normText]);
        if (blkNonFood) {
            isHeaderNonFood = YES;
            isHeaderFood    = NO;
        } else if (blkFood && !isHeaderNonFood) {
            isHeaderFood = YES;
        }
        // ONLY latch foodAnchorBlk onto actual recognized Xanh SM service header tokens ("Green Food", "Express", "Siêu tốc", etc.).
        // NEVER fall back to arbitrary unmatched headerBlocks, otherwise a Zalo/SMS notification banner covering y=20..80pt
        // would set foodAnchorBlk != nil and defeat headerWasCoveredByBanner!
        if (!foodAnchorBlk && (blkFood || blkNonFood)) {
            foodAnchorBlk = hb;
        }
    }
    NSString *joinedHeaderNorm = [headerNormParts componentsJoinedByString:@" "];
    NSString *joinedHeaderRaw  = [headerRawParts componentsJoinedByString:@" "];

    if (!isHeaderNonFood && [self headerNormMatchesNonFoodService:joinedHeaderNorm]) {
        isHeaderNonFood = YES;
        isHeaderFood    = NO;
    }
    if (!isHeaderNonFood && !isHeaderFood && [self headerNormMatchesFood:joinedHeaderNorm]) {
        isHeaderFood = YES;
    }
    // IMPORTANT: NEVER infer isHeaderFood = YES from headerIconWarmFood (orange pixels)!
    // Express / Express 2H / Shopee parcel box icon is ALSO orange/brown, so orange pixels MUST NOT trigger Food / rejectAllFood!
    // Only explicit OCR Food text OR verified GSM JSON payload (FOOD-DELIVERY) may ever classify an order as Green Food.

    // 5. Banner-tolerant Order Popup check:
    // Bottom 'Nhận chuyến' + ANY body/header confirmation marker
    BOOL hasPopupEvidence = (cuocPhiBlock != nil ||
                             hasPassengerRoute ||
                             hasDeliveryRoute ||
                             hasPaymentTag ||
                             isHeaderFood ||
                             isHeaderNonFood);

    if (acceptBlock && hasPopupEvidence) {
        res.hasOrderPopup = YES;
        NSString *cleanHeader = joinedHeaderRaw ?: @"";
        NSCharacterSet *hdrNoise = [NSCharacterSet characterSetWithCharactersInString:@"%©®•●○▪◆@*- "];
        while (cleanHeader.length > 0 && [hdrNoise characterIsMember:[cleanHeader characterAtIndex:0]]) {
            cleanHeader = [cleanHeader substringFromIndex:1];
        }
        res.detectedServiceTitle = cleanHeader;

        // Helper to extract order fare from right half above route line
        // GSM 3.20.0 PopupNetIncomeView.nib added labelIncentive — prefer fare aligned with cuocPhiBlock row!
        CGFloat minFareY = cuocPhiBlock ? MAX(22.0, cuocPhiBlock.uiCenter.y - 55.0) : 55.0;
        CGFloat maxFareY = MIN(kmLineY - 5.0, cuocPhiBlock ? (cuocPhiBlock.uiCenter.y + 62.0) : (screenSize.height * 0.28));
        NSInteger alignedDetectedFare = 0;
        NSInteger fallbackDetectedFare = 0;
        for (OCRTextBlock *b in blocks) {
            if (b.uiCenter.x >= screenSize.width * 0.38 &&
                b.uiCenter.y >= minFareY &&
                b.uiCenter.y <= maxFareY) {
                NSInteger fare = [self extractFareVNDFromString:b.rawText];
                if (fare > 0) {
                    if (cuocPhiBlock && fabs(b.uiCenter.y - cuocPhiBlock.uiCenter.y) <= 22.0) {
                        if (fare > alignedDetectedFare) alignedDetectedFare = fare;
                    } else if (fare > fallbackDetectedFare) {
                        fallbackDetectedFare = fare;
                    }
                }
            }
        }
        NSInteger detectedFare = (alignedDetectedFare > 0) ? alignedDetectedFare : fallbackDetectedFare;
        res.detectedPriceVND = detectedFare;

        // Extract Pickup (Black ◉) & Dropoff (Yellow ◉) text lines cleanly
        CGFloat routeTopY = kmSummaryBlk
            ? (CGRectGetMaxY(kmSummaryBlk.uiRect) + 8.0)
            : MAX(195.0, maxFareY + 18.0);
        CGFloat routeBotY = CGRectGetMinY(acceptBlock.uiRect) - 18.0;

        NSMutableArray<OCRTextBlock *> *rawRouteBlocks = [NSMutableArray array];
        for (OCRTextBlock *b in blocks) {
            if (b.uiCenter.y < routeTopY || b.uiCenter.y > routeBotY) continue;
            if (CGRectGetMaxX(b.uiRect) < 52.0) continue; // Ignore standalone ◉ ring OCR noise at x~26pt
            NSString *nt = b.normText;
            if ([nt isEqualToString:@"insurance"] ||
                [nt isEqualToString:@"tien mat"] ||
                [nt isEqualToString:@"the/vi"] ||
                [nt isEqualToString:@"the / vi"]) {
                continue;
            }
            if ([nt containsString:@"km"] && [nt containsString:@"diem"]) continue;
            [rawRouteBlocks addObject:b];
        }

        [rawRouteBlocks sortUsingComparator:^NSComparisonResult(OCRTextBlock *a, OCRTextBlock *b) {
            if (fabs(a.uiCenter.y - b.uiCenter.y) <= 6.5) {
                if (a.uiRect.origin.x < b.uiRect.origin.x) return NSOrderedAscending;
                if (a.uiRect.origin.x > b.uiRect.origin.x) return NSOrderedDescending;
                return NSOrderedSame;
            }
            return (a.uiCenter.y < b.uiCenter.y) ? NSOrderedAscending : NSOrderedDescending;
        }];

        // Merge horizontal segments on the same visual text row (|ΔcenterY| <= 6.5pt)
        NSMutableArray<OCRMergedRouteLine *> *mergedLines = [NSMutableArray array];
        for (OCRTextBlock *b in rawRouteBlocks) {
            OCRMergedRouteLine *lastLn = mergedLines.lastObject;
            if (lastLn && fabs(b.uiCenter.y - lastLn.centerY) <= 6.5) {
                lastLn.rawText  = [NSString stringWithFormat:@"%@ %@", lastLn.rawText, b.rawText];
                lastLn.normText = [NSString stringWithFormat:@"%@ %@", lastLn.normText, b.normText];
                lastLn.minY     = MIN(lastLn.minY, CGRectGetMinY(b.uiRect));
                lastLn.maxY     = MAX(lastLn.maxY, CGRectGetMaxY(b.uiRect));
                lastLn.centerY  = (lastLn.minY + lastLn.maxY) * 0.5;
            } else {
                OCRMergedRouteLine *ln = [[OCRMergedRouteLine alloc] init];
                ln.rawText  = b.rawText ?: @"";
                ln.normText = b.normText ?: @"";
                ln.minY     = CGRectGetMinY(b.uiRect);
                ln.maxY     = CGRectGetMaxY(b.uiRect);
                ln.centerY  = b.uiCenter.y;
                [mergedLines addObject:ln];
            }
        }

        NSMutableArray<OCRMergedRouteLine *> *pickupLines  = [NSMutableArray array];
        NSMutableArray<OCRMergedRouteLine *> *dropoffLines = [NSMutableArray array];

        if (yellowDotY > routeTopY + 12.0 && yellowDotY < routeBotY) {
            CGFloat splitY = (CGFloat)yellowDotY - 14.0;
            for (OCRMergedRouteLine *ln in mergedLines) {
                if (ln.centerY < splitY) {
                    [pickupLines addObject:ln];
                } else {
                    [dropoffLines addObject:ln];
                }
            }
        }

        // Fallback split by largest vertical inter-stop gap (~27pt vs <=15pt) if yellow ring was outside/uncaptured
        if ((pickupLines.count == 0 || dropoffLines.count == 0) && mergedLines.count >= 2) {
            CGFloat bestGap = -1.0;
            NSUInteger bestIdx = NSNotFound;
            for (NSUInteger i = 1; i < mergedLines.count; i++) {
                CGFloat g = mergedLines[i].minY - mergedLines[i - 1].maxY;
                if (g > bestGap) {
                    bestGap = g;
                    bestIdx = i;
                }
            }
            if (bestIdx != NSNotFound && bestGap >= 16.0) {
                [pickupLines removeAllObjects];
                [dropoffLines removeAllObjects];
                for (NSUInteger i = 0; i < mergedLines.count; i++) {
                    if (i < bestIdx) [pickupLines addObject:mergedLines[i]];
                    else [dropoffLines addObject:mergedLines[i]];
                }
            } else if (pickupLines.count == 0 && dropoffLines.count > 0) {
                // Only one block present -> treat as pickup
                [pickupLines addObjectsFromArray:dropoffLines];
                [dropoffLines removeAllObjects];
            }
        }

        NSString *pTit = @"", *pSub = @"", *dTit = @"", *dSub = @"";
        [self splitStopLines:pickupLines outTitle:&pTit outSubtitle:&pSub];
        [self splitStopLines:dropoffLines outTitle:&dTit outSubtitle:&dSub];
        res.pickupTitle     = pTit;
        res.pickupSubtitle  = pSub;
        res.dropoffTitle    = dTit;
        res.dropoffSubtitle = dSub;

        // Fuse live GSMOrderPayloadSniffer (3-Lock verified against visible OCR text):
        // - Unmasks banner-covered headers (Bike/Express vs Green Food) in 0ms
        // - Restores 100% untruncated Pickup/Dropoff addresses (no "..." cutoff)
        // - Provides exact digital VND fare & GPS coordinates
        NSString *ocrPickupCombined = (pTit.length > 0 && pSub.length > 0 && ![pTit isEqualToString:pSub])
            ? [NSString stringWithFormat:@"%@ %@", pTit, pSub]
            : (pTit.length > 0 ? pTit : pSub);
        NSString *ocrDropoffCombined = (dTit.length > 0 && dSub.length > 0 && ![dTit isEqualToString:dSub])
            ? [NSString stringWithFormat:@"%@ %@", dTit, dSub]
            : (dTit.length > 0 ? dTit : dSub);

        BOOL isConfirmedBikeByBodyPre = (hasPassengerRoute && !hasDeliveryRoute);
        GSMSniffedOrder *sniffed = [[GSMOrderPayloadSniffer sharedSniffer]
            sniffActiveOrderWithConfig:config
                           ocrPriceVND:detectedFare
                       isOCRHeaderFood:isHeaderFood
                    isOCRHeaderNonFood:(isHeaderNonFood || isConfirmedBikeByBodyPre)
                            pickupText:ocrPickupCombined
                           dropoffText:ocrDropoffCombined];

        // If top header bar (y ~ 52pt where [X] lives) is covered by an iOS notification banner,
        // neither the white header pixel sensor (hasTopWhiteHeader) nor the 'Green Food' header text anchor (foodAnchorBlk) is visible!
        BOOL headerWasCoveredByBanner = (!hasTopWhiteHeader && foodAnchorBlk == nil);

        if (sniffed) {
            res.sniffedOrderId = sniffed.orderId;
            // Authoritative GSM server JSON classification: Express/Bike payload ALWAYS protects against accidental Food reject!
            if (sniffed.isBikeOrExpress) {
                isHeaderNonFood = YES;
                isHeaderFood    = NO;
            } else if (!isHeaderNonFood && sniffed.isGreenFood) {
                isHeaderFood = YES;
            }
            if (res.detectedServiceTitle.length == 0 && sniffed.serviceDisplayName.length > 0) {
                res.detectedServiceTitle = sniffed.serviceDisplayName;
                joinedHeaderRaw          = sniffed.serviceDisplayName;
            }
            NSInteger sniffedOrigFare = resolvedOriginalFareFromSniffed(sniffed);
            if (sniffedOrigFare >= 5000) {
                detectedFare               = sniffedOrigFare;
                res.detectedPriceVND       = detectedFare;
                res.priceVerifiedByPayload = YES;
            }
            if (sniffed.pickupShortAddress.length > 0 || sniffed.pickupName.length > 0) {
                NSString *sName  = sniffed.pickupName ?: @"";
                NSString *sShort = sniffed.pickupShortAddress ?: @"";
                pTit = (sName.length > 0 && sShort.length > 0 && ![sShort.lowercaseString containsString:sName.lowercaseString])
                    ? [NSString stringWithFormat:@"%@ - %@", sName, sShort]
                    : (sShort.length > 0 ? sShort : sName);
                res.pickupTitle = pTit;
            }
            if (sniffed.pickupFullAddress.length > 0) {
                pSub = sniffed.pickupFullAddress;
                res.pickupSubtitle = pSub;
            }
            if (sniffed.dropoffShortAddress.length > 0) {
                dTit = sniffed.dropoffShortAddress;
                res.dropoffTitle = dTit;
            }
            if (sniffed.dropoffFullAddress.length > 0) {
                dSub = sniffed.dropoffFullAddress;
                res.dropoffSubtitle = dSub;
            }
        }

        // v5.6.16 Verified GSM Popup Distance Semantics:
        // On Green SM Driver's Order Popup, the top route summary line ("0.4 km • 1 điểm nhận • 1 điểm giao",
        // "0.22km • 1 điểm đến", "1.95 km • 1 điểm nhận • 1 điểm giao") displays Driver -> Pickup approach distance (ĐÓN),
        // NOT delivery distance (GIAO)! Delivery distance is NEVER printed on the popup unless an explicit label appears.
        double ocrPickupKm = 0.0;
        double ocrExplicitDelivKm = 0.0;
        if (kmSummaryBlk) {
            ocrPickupKm = [self extractDistanceKmFromString:kmSummaryBlk.rawText];
            // Also check horizontal sibling blocks on the exact same row (|Δy| <= 10pt) in case Vision split "0.4 km" from "• 1 điểm nhận"
            if (ocrPickupKm < 0.01) {
                for (OCRTextBlock *b in blocks) {
                    if (b != kmSummaryBlk && fabs(b.uiCenter.y - kmSummaryBlk.uiCenter.y) <= 10.0) {
                        double dk = [self extractDistanceKmFromString:b.rawText];
                        if (dk >= 0.01) {
                            ocrPickupKm = dk;
                            break;
                        }
                    }
                }
            }
        }
        // Fallback: if kmSummaryBlk wasn't matched (e.g. "0.4 km" and "1 điểm nhận" were completely split),
        // scan the narrow summary band strictly ABOVE routeTopY (below fare header) for Driver -> Pickup km.
        if (ocrPickupKm < 0.01) {
            CGFloat bandMinY = cuocPhiBlock ? (CGRectGetMaxY(cuocPhiBlock.uiRect) + 4.0) : 95.0;
            CGFloat bandMaxY = routeTopY + 6.0;
            OCRTextBlock *bestBandBlk = nil;
            for (OCRTextBlock *b in blocks) {
                if (b.uiCenter.y >= bandMinY && b.uiCenter.y <= bandMaxY && b.uiCenter.x < screenSize.width * 0.72) {
                    double dk = [self extractDistanceKmFromString:b.rawText];
                    if (dk >= 0.01 && (!bestBandBlk || b.uiCenter.y < bestBandBlk.uiCenter.y)) {
                        bestBandBlk = b;
                        ocrPickupKm = dk;
                    }
                }
            }
        }
        // Check if a separate explicit delivery-distance label ever appears ("quang duong giao" / "tong quang duong")
        for (OCRTextBlock *b in blocks) {
            if (b == kmSummaryBlk || b.uiCenter.y < 55.0 || b.uiCenter.y > routeBotY) continue;
            NSString *nt = b.normText ?: @"";
            if ([nt containsString:@"quang duong giao"] || [nt containsString:@"tong quang duong"] || [nt containsString:@"giao hang:"]) {
                double dk = [self extractDistanceKmFromString:b.rawText];
                if (dk >= 0.01) {
                    ocrExplicitDelivKm = dk;
                    break;
                }
            }
        }
        double resolvedPickupKm = (sniffed && sniffed.pickupDistanceKm >= 0.01) ? sniffed.pickupDistanceKm : ocrPickupKm;
        res.detectedPickupDistanceKm = resolvedPickupKm;

        // Cool Cyan icon on uncovered header is strictly Ride/Bike (never Food);
        // NEVER infer Food from pickup shop name regex ("Quần áo" -> "quan " false positive on Shopee Express!) or orange icon pixels!
        if (!isHeaderFood && !isHeaderNonFood && hasTopWhiteHeader && headerIconCoolRide) {
            isHeaderNonFood = YES;
        }

        // --- BRANCH A: CONFIRMED GREEN FOOD (2-Gate Hanoi Filter: TTTM/Chain Blacklist + Price OR >3km + AR Recovery Tier 2) ---
        if (isHeaderFood) {
            res.isGreenFood = YES;
            NSString *baseFp = [self buildOrderFingerprintForFood:YES
                                                         priceVND:detectedFare
                                                      pickupTitle:(pTit.length > 0 ? pTit : pSub)
                                                     dropoffTitle:(dTit.length > 0 ? dTit : dSub)];
            res.orderFingerprint = (sniffed.orderId.length == 26)
                ? [NSString stringWithFormat:@"%@_%@", baseFp, sniffed.orderId]
                : baseFp;

            double nextARIfReject = 100.0;
            BOOL cliffBreach      = [self activeWouldRejectBreach50FloorWithConfig:config outNextAR:&nextARIfReject];
            ARRecoveryTier arTier = config.arGuardEnabled ? [self activeARRecoveryTier] : ARRecoveryTierNormal;
            double arPct          = [self activeAREffectivePct];
            BOOL allowCleanFoodAR = (arTier == ARRecoveryTierSoftAllClean) || cliffBreach;

            if (config.rejectAllFood && !allowCleanFoodAR) {
                if (headerWasCoveredByBanner && retryCount < 4) {
                    res.orderAction = OrderActionHeaderCovered;
                    res.orderReason = @"Green Food cần bấm [X] nhưng Banner đang che góc trên -> Vuốt hất Banner trước...";
                    return res;
                }
                res.orderAction = OrderActionTapRejectX;
                res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                 cuocPhiBlock:cuocPhiBlock
                                                                   screenSize:screenSize
                                                                       config:config];
                NSString *foodTag = res.detectedServiceTitle.length > 0
                    ? res.detectedServiceTitle
                    : (sniffed.serviceDisplayName.length > 0 ? sniffed.serviceDisplayName : @"Food");
                res.orderReason = [NSString stringWithFormat:@"Green Food [%@] (Chế độ Hủy sạch Food) -> BẤM [X]", foodTag];
                return res;
            }

            if (detectedFare <= 0 && !allowCleanFoodAR) {
                if (retryCount < 6) {
                    res.orderAction = OrderActionWaitRetryPrice;
                    res.orderReason = @"Đang chờ load giá đơn Green Food (Chống lag 4G)...";
                    return res;
                } else {
                    if (headerWasCoveredByBanner && retryCount < 4) {
                        res.orderAction = OrderActionHeaderCovered;
                        res.orderReason = @"Green Food cần bấm [X] nhưng Banner đang che góc trên -> Vuốt hất Banner trước...";
                        return res;
                    }
                    res.orderAction = OrderActionTapRejectX;
                    res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                     cuocPhiBlock:cuocPhiBlock
                                                                       screenSize:screenSize
                                                                           config:config];
                    res.orderReason = @"Green Food (Không rõ giá sau 6 nhịp) -> HỦY [X]";
                    return res;
                }
            }

            if (detectedFare <= 0 && allowCleanFoodAR && retryCount < 2) {
                res.orderAction = OrderActionWaitRetryPrice;
                res.orderReason = @"Đang đọc tên quán & giá Green Food (Cứu AR Bậc 2 — vẫn chặn TTTM/Chuỗi)...";
                return res;
            }

            NSInteger evalFare = (detectedFare > 0) ? detectedFare : 15000;
            FoodFilterEvaluation *eval = [[HanoiFoodFilterEngine sharedEngine] evaluateGreenFoodWithFare:evalFare
                                                                                             pickupTitle:pTit
                                                                                          pickupSubtitle:pSub
                                                                                            dropoffTitle:dTit
                                                                                         dropoffSubtitle:dSub
                                                                                            sniffedOrder:sniffed
                                                                                                  config:config
                                                                                              retryCount:retryCount];
            res.estimatedDistanceKm = eval.estimatedDistanceKm;

            BOOL isWaitingForPickupText = (eval.decision == FoodFilterDecisionWaitTextLoading &&
                                           [eval.reasonSummary containsString:@"Điểm nhận"]);
            if (eval.decision == FoodFilterDecisionWaitTextLoading && (!allowCleanFoodAR || isWaitingForPickupText)) {
                res.orderAction = OrderActionWaitRetryPrice;
                res.orderReason = eval.reasonSummary ?: @"Đang chờ load địa chỉ Green Food...";
                return res;
            }

            NSString *foodDiscNote = discountNoteForSniffed(sniffed);
            if (eval.decision == FoodFilterDecisionRejectHard) {
                // Tier 1 Hard Reject (TTTM / Basement / Crowded Chain / >=maxOrders):
                // On 50% Cliff Breach -> NEVER auto-tap [X] (would drop AR < 50% & lock Auto-Accept!) -> HOLD for manual choice!
                if (cliffBreach) {
                    res.isAR50CliffHold = YES;
                    res.orderAction     = OrderActionSkipDisabled;
                    res.orderReason     = [NSString stringWithFormat:@"[VÁCH 50%%] %@ (Bấm [X] tụt %.1f%% < 50%% bị khóa Auto!) -> DỪNG [X] TỰ CHỌN!",
                                           eval.reasonSummary ?: @"Food cấm", nextARIfReject];
                    return res;
                }
                if (headerWasCoveredByBanner && retryCount < 4) {
                    res.orderAction = OrderActionHeaderCovered;
                    res.orderReason = [NSString stringWithFormat:@"%@ (Banner đang che nút [X] -> Vuốt hất Banner trước!)",
                                       eval.reasonSummary ?: @"Hủy Food"];
                    return res;
                }
                res.orderAction = OrderActionTapRejectX;
                res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                 cuocPhiBlock:cuocPhiBlock
                                                                   screenSize:screenSize
                                                                       config:config];
                res.orderReason = (foodDiscNote.length > 0 && eval.reasonSummary.length > 0)
                    ? [eval.reasonSummary stringByAppendingString:foodDiscNote]
                    : eval.reasonSummary;
            } else if (eval.decision == FoodFilterDecisionAccept && !config.rejectAllFood) {
                // Bottom [Nhận chuyến] button (y ~ 640pt) is NEVER covered by a top banner -> tap immediately!
                res.orderAction = OrderActionTapAccept;
                res.orderTargetPoint = [self computeAcceptPointWithAcceptBlock:acceptBlock
                                                                    screenSize:screenSize
                                                                        config:config];
                res.orderReason = (foodDiscNote.length > 0 && eval.reasonSummary.length > 0)
                    ? [eval.reasonSummary stringByAppendingString:foodDiscNote]
                    : eval.reasonSummary;
            } else if (allowCleanFoodAR) {
                // Clean shop (passed Gate 1!) during Tier 2 Critical AR Recovery OR 50% Cliff Guard -> ACCEPT to keep AR >= 50%!
                res.isARRecoveryOverride = YES;
                res.orderAction = OrderActionTapAccept;
                res.orderTargetPoint = [self computeAcceptPointWithAcceptBlock:acceptBlock
                                                                    screenSize:screenSize
                                                                        config:config];
                NSString *badge = cliffBreach ? arCliffBadgeTag(nextARIfReject) : arBadgeTag(arTier, arPct);
                NSString *distTxt = (eval.estimatedDistanceKm >= 0.1)
                    ? [NSString stringWithFormat:@" • %.1fkm", eval.estimatedDistanceKm]
                    : @"";
                res.orderReason = (detectedFare > 0)
                    ? [NSString stringWithFormat:@"%@ Food quán sạch (%ldđ%@%@) -> NHẬN KÉO TỈ LỆ",
                       badge, (long)detectedFare, foodDiscNote, distTxt]
                    : [NSString stringWithFormat:@"%@ Food quán sạch%@ -> NHẬN KÉO TỈ LỆ",
                       badge, distTxt];
            } else {
                // Top-right [X] button (y ~ 52pt): if a notification banner is covering the top header bar, swipe it away first!
                if (headerWasCoveredByBanner && retryCount < 4) {
                    res.orderAction = OrderActionHeaderCovered;
                    res.orderReason = [NSString stringWithFormat:@"%@ (Banner đang che nút [X] -> Vuốt hất Banner trước!)",
                                       eval.reasonSummary ?: @"Hủy Food"];
                    return res;
                }
                res.orderAction = OrderActionTapRejectX;
                res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                 cuocPhiBlock:cuocPhiBlock
                                                                   screenSize:screenSize
                                                                       config:config];
                res.orderReason = (foodDiscNote.length > 0 && eval.reasonSummary.length > 0)
                    ? [eval.reasonSummary stringByAppendingString:foodDiscNote]
                    : eval.reasonSummary;
            }
            return res;
        }

        // --- BRANCH B: CONFIRMED BIKE / EXPRESS / EXPRESS 2H ---
        // Confirmed if header/payload explicitly names Bike/Express/2H/etc., OR if passenger-only route ('điểm đến' / 'Insurance') is visible
        BOOL isConfirmedBikeByBody = (hasPassengerRoute && !hasDeliveryRoute);
        if (isHeaderNonFood || isConfirmedBikeByBody) {
            res.isGreenFood = NO;

            BOOL isExpressDeliveryOnScreen = NO;
            BOOL isPassengerBikeOnScreen   = NO;
            BOOL isExpress2HOnScreen       = NO;
            BOOL isShopeeExpress2HOnScreen = NO;
            if (sniffed && (sniffed.isExpressDelivery || sniffed.isPassengerBike)) {
                isExpressDeliveryOnScreen = sniffed.isExpressDelivery;
                isPassengerBikeOnScreen   = sniffed.isPassengerBike;
                isExpress2HOnScreen       = sniffed.isExpress2H;
                isShopeeExpress2HOnScreen = sniffed.isShopeeExpress2H;
            } else {
                isExpressDeliveryOnScreen = (!isConfirmedBikeByBody &&
                                             (hasDeliveryRoute || [self headerNormIndicatesExpress:joinedHeaderNorm]));
                isPassengerBikeOnScreen   = (!isExpressDeliveryOnScreen &&
                                             (isConfirmedBikeByBody || [self headerNormIndicatesPassengerBike:joinedHeaderNorm]));
                if (isExpressDeliveryOnScreen) {
                    isExpress2HOnScreen = [self headerNormIndicatesExpress2H:joinedHeaderNorm];
                }
            }
            if (isExpress2HOnScreen && !isShopeeExpress2HOnScreen) {
                if ([GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:pTit] ||
                    [GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:pSub] ||
                    [GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:dTit] ||
                    [GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:dSub]) {
                    isShopeeExpress2HOnScreen = YES;
                }
            }
            res.isPassengerBike   = isPassengerBikeOnScreen;
            res.isExpress2H       = isExpress2HOnScreen;
            res.isShopeeExpress2H = isShopeeExpress2HOnScreen;

            NSString *baseFp = [self buildOrderFingerprintForFood:NO
                                                         priceVND:detectedFare
                                                      pickupTitle:(pTit.length > 0 ? pTit : pSub)
                                                     dropoffTitle:(dTit.length > 0 ? dTit : dSub)];
            res.orderFingerprint = (sniffed.orderId.length == 26)
                ? [NSString stringWithFormat:@"%@_%@", baseFp, sniffed.orderId]
                : baseFp;
            // Prefer canonical JSON serviceDisplayName (e.g. "Green Express 2H") over noisy OCR COD subtitle!
            NSString *svcLabel = (sniffed && sniffed.serviceDisplayName.length > 0)
                ? sniffed.serviceDisplayName
                : (joinedHeaderRaw.length > 0
                    ? joinedHeaderRaw
                    : (isPassengerBikeOnScreen ? @"Green Bike" : (isExpress2HOnScreen ? @"Green Express 2H" : @"Green Express")));
            res.detectedServiceTitle = svcLabel;

            NSString *nonFoodDiscNote = discountNoteForSniffed(sniffed);
            double nextARIfRejectNF   = 100.0;
            BOOL cliffBreachNF        = [self activeWouldRejectBreach50FloorWithConfig:config outNextAR:&nextARIfRejectNF];

            // 1. Check Express Blocked Delivery Note ("TX đến Nhà Thuốc Long Châu") ONLY on non-passenger Express orders!
            if (!isPassengerBikeOnScreen && config.expressBlockLongChau) {
                NSString *blockedNoteKw = [self matchedBlockedExpressNoteInSniffedOrder:sniffed config:config];
                if (blockedNoteKw.length > 0) {
                    if (cliffBreachNF) {
                        res.isAR50CliffHold = YES;
                        res.orderAction     = OrderActionSkipDisabled;
                        res.orderReason     = [NSString stringWithFormat:@"[VÁCH 50%%] %@ (Ghi chú cấm: '%@' • Bấm [X] tụt %.1f%% < 50%% bị khóa Auto!) -> DỪNG [X] TỰ CHỌN!",
                                               svcLabel, blockedNoteKw, nextARIfRejectNF];
                        return res;
                    }
                    if (headerWasCoveredByBanner && retryCount < 4) {
                        res.orderAction = OrderActionHeaderCovered;
                        res.orderReason = [NSString stringWithFormat:@"%@ dính ghi chú cấm ('%@') nhưng Banner đang che nút [X] -> Vuốt hất Banner trước...",
                                           svcLabel, blockedNoteKw];
                        return res;
                    }
                    res.orderAction = OrderActionTapRejectX;
                    res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                     cuocPhiBlock:cuocPhiBlock
                                                                       screenSize:screenSize
                                                                           config:config];
                    res.orderReason = (detectedFare > 0)
                        ? [NSString stringWithFormat:@"%@ (%ldđ%@ - Ghi chú cấm: '%@') -> BẤM [X]", svcLabel, (long)detectedFare, nonFoodDiscNote, blockedNoteKw]
                        : [NSString stringWithFormat:@"%@ (Ghi chú cấm: '%@') -> BẤM [X]", svcLabel, blockedNoteKw];
                    return res;
                }
            }

            // If this is an Express / Delivery popup (NOT passenger Bike) and JSON payload hasn't flushed at frame 0-1,
            // wait up to 2 fast ticks (~220ms) so Cache.db-wal / fsCachedData can confirm address_note, Shopee seller/buyer & pickup_distance!
            if (!isPassengerBikeOnScreen && !sniffed && isExpressDeliveryOnScreen &&
                (config.expressBlockLongChau ||
                 config.expressRejectCloserDropoff ||
                 config.filterExpress2HNormalEnabled ||
                 config.filterExpress2HShopeeEnabled) && retryCount < 2) {
                res.orderAction = OrderActionWaitRetryPrice;
                res.orderReason = @"Đang đọc JSON ngầm đơn Express (Kiểm tra 2H/Shopee, ghi chú & khoảng cách)...";
                return res;
            }

            // 1A. Dual Express 2H Filters (Normal Customer Express 2H vs Shopee Seller/Buyer Express 2H)
            if (!isPassengerBikeOnScreen && isExpress2HOnScreen) {
                NSString *exp2HReason = nil;
                BOOL exp2HAROverride = NO;
                BOOL exp2HCliffHold = NO;
                OrderActionType exp2HAct = [self evaluateExpress2HBranchWithIsShopee:isShopeeExpress2HOnScreen
                                                                                fare:detectedFare
                                                                            discNote:nonFoodDiscNote
                                                                            svcLabel:svcLabel
                                                                              config:config
                                                                         cliffBreach:cliffBreachNF
                                                                      nextARIfReject:nextARIfRejectNF
                                                                            nowEpoch:0.0
                                                                          tzOverride:nil
                                                                           outReason:&exp2HReason
                                                             outIsARRecoveryOverride:&exp2HAROverride
                                                                 outIsAR50CliffHold:&exp2HCliffHold];
                if (exp2HAct != OrderActionNone) {
                    if (exp2HAct == OrderActionTapRejectX && headerWasCoveredByBanner && retryCount < 4) {
                        res.orderAction = OrderActionHeaderCovered;
                        res.orderReason = [NSString stringWithFormat:@"%@ cần lọc nhưng Banner đang che nút [X] -> Vuốt hất Banner trước...", svcLabel];
                        return res;
                    }
                    res.isARRecoveryOverride = exp2HAROverride;
                    res.isAR50CliffHold      = exp2HCliffHold;
                    res.orderAction          = exp2HAct;
                    res.orderReason          = exp2HReason ?: @"";
                    if (exp2HAct == OrderActionTapAccept) {
                        res.orderTargetPoint = [self computeAcceptPointWithAcceptBlock:acceptBlock
                                                                            screenSize:screenSize
                                                                                config:config];
                    } else if (exp2HAct == OrderActionTapRejectX) {
                        res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                         cuocPhiBlock:cuocPhiBlock
                                                                           screenSize:screenSize
                                                                               config:config];
                    }
                    return res;
                }
            }

            // 1B. Unified Non-Food Distance Resolution (Pickup = Server -> OCR Popup Summary; Delivery = Server -> GPS -> 123k Offline Hanoi DB)
            double pKm = resolvedPickupKm;
            double dKm = (sniffed && sniffed.serverDistanceKm >= 0.01) ? sniffed.serverDistanceKm : ocrExplicitDelivKm;
            NSString *dKmSrc = (sniffed && sniffed.serverDistanceKm >= 0.01) ? @"GóiTin" : @"";
            if (dKm < 0.01 && (pTit.length >= 3 || pSub.length >= 6) && (dTit.length >= 3 || dSub.length >= 6)) {
                double estKm = 0.0;
                NSString *estTag = nil;
                if ([[HanoiFoodFilterEngine sharedEngine] estimateRouteDistanceKmForPickupTitle:pTit
                                                                                 pickupSubtitle:pSub
                                                                                   dropoffTitle:dTit
                                                                                dropoffSubtitle:dSub
                                                                                   sniffedOrder:sniffed
                                                                                    thresholdKm:(pKm >= 0.01 ? pKm : 3.0)
                                                                                          outKm:&estKm
                                                                                      outSource:&estTag]) {
                    if (estKm >= 0.01) {
                        dKm = estKm;
                        dKmSrc = estTag ?: @"OfflineHN";
                    }
                }
            }
            res.detectedPickupDistanceKm = pKm;
            if (dKm >= 0.01) res.estimatedDistanceKm = dKm;

            // Express Closer Dropoff Filter (Soft Reject: deliveryDistKm < pickupDistKm)
            if (!isPassengerBikeOnScreen && isExpressDeliveryOnScreen && config.expressRejectCloserDropoff) {
                BOOL isGroupExp = (sniffed && sniffed.isGroupOrder) ||
                                  [joinedHeaderNorm containsString:@"2h"] ||
                                  [joinedHeaderNorm containsString:@"combo"] ||
                                  [joinedHeaderNorm containsString:@"ghep"] ||
                                  [joinedHeaderNorm containsString:@"gom don"] ||
                                  [joinedHeaderNorm containsString:@"shopee"] ||
                                  [joinedHeaderNorm containsString:@"sameday"];
                BOOL groupAllowed = (!isGroupExp || config.expressCloserApplyToGroup);
                BOOL fareExempt   = (config.expressCloserExemptFareVND > 0 && detectedFare >= config.expressCloserExemptFareVND);
                NSString *srcHint = (dKmSrc.length > 0 && ![dKmSrc isEqualToString:@"GóiTin"])
                    ? [NSString stringWithFormat:@" [%@]", dKmSrc]
                    : @"";

                if (groupAllowed && !fareExempt && pKm >= 0.01 && dKm >= 0.01 && (dKm + 0.001) < pKm) {
                    ARRecoveryTier arTier = config.arGuardEnabled ? [self activeARRecoveryTier] : ARRecoveryTierNormal;
                    double arPct          = [self activeAREffectivePct];
                    if (arTier != ARRecoveryTierNormal || cliffBreachNF) {
                        NSString *badge = cliffBreachNF ? arCliffBadgeTag(nextARIfRejectNF) : arBadgeTag(arTier, arPct);
                        if (!config.autoAcceptBike) {
                            res.orderAction = OrderActionSkipDisabled;
                            res.orderReason = [NSString stringWithFormat:@"%@ %@ (Tự nhận đang TẮT)", badge, svcLabel];
                            return res;
                        }
                        res.isARRecoveryOverride = YES;
                        res.orderAction = OrderActionTapAccept;
                        res.orderTargetPoint = [self computeAcceptPointWithAcceptBlock:acceptBlock
                                                                            screenSize:screenSize
                                                                                config:config];
                        res.orderReason = (detectedFare > 0)
                            ? [NSString stringWithFormat:@"%@ %@ (%ldđ%@ • Giao %.1fkm%@ < Nhận %.1fkm) -> NHẬN KÉO TỈ LỆ",
                               badge, svcLabel, (long)detectedFare, nonFoodDiscNote, dKm, srcHint, pKm]
                            : [NSString stringWithFormat:@"%@ %@ (Giao %.1fkm%@ < Nhận %.1fkm) -> NHẬN KÉO TỈ LỆ",
                               badge, svcLabel, dKm, srcHint, pKm];
                        return res;
                    }
                    if (headerWasCoveredByBanner && retryCount < 4) {
                        res.orderAction = OrderActionHeaderCovered;
                        res.orderReason = [NSString stringWithFormat:@"%@ (Giao %.1fkm%@ < Nhận %.1fkm) nhưng Banner đang che nút [X] -> Vuốt hất Banner trước...",
                                           svcLabel, dKm, srcHint, pKm];
                        return res;
                    }
                    res.orderAction = OrderActionTapRejectX;
                    res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                     cuocPhiBlock:cuocPhiBlock
                                                                       screenSize:screenSize
                                                                           config:config];
                    res.orderReason = (detectedFare > 0)
                        ? [NSString stringWithFormat:@"%@ (%ldđ%@ • Giao %.1fkm%@ < Nhận %.1fkm) -> BẤM [X]",
                           svcLabel, (long)detectedFare, nonFoodDiscNote, dKm, srcHint, pKm]
                        : [NSString stringWithFormat:@"%@ (Giao %.1fkm%@ < Nhận %.1fkm) -> BẤM [X]",
                           svcLabel, dKm, srcHint, pKm];
                    return res;
                }
            }

            // 2. Passenger Bike ("Không chở người") Price Filter + AR Recovery Tier 1/2 — NEVER affects Express delivery!
            if (isPassengerBikeOnScreen && config.filterBikeEnabled) {
                ARRecoveryTier arTier = config.arGuardEnabled ? [self activeARRecoveryTier] : ARRecoveryTierNormal;
                double arPct          = [self activeAREffectivePct];
                double bikeKm         = (dKm >= 0.1) ? dKm : 0.0;
                BOOL wouldSoftReject  = config.rejectAllBike || (detectedFare > 0 && detectedFare < config.minBikePriceVND);

                if (arTier != ARRecoveryTierNormal || cliffBreachNF) {
                    BOOL kmAllowsRecovery = YES;
                    if (!cliffBreachNF &&
                        arTier == ARRecoveryTierSoftBike &&
                        config.arRecoveryMaxBikeKm > 0.5 &&
                        bikeKm > 0.1 &&
                        bikeKm > config.arRecoveryMaxBikeKm) {
                        kmAllowsRecovery = NO;
                    }
                    if (kmAllowsRecovery && (wouldSoftReject || detectedFare <= 0)) {
                        NSString *badge = cliffBreachNF ? arCliffBadgeTag(nextARIfRejectNF) : arBadgeTag(arTier, arPct);
                        if (!config.autoAcceptBike) {
                            res.orderAction = OrderActionSkipDisabled;
                            res.orderReason = [NSString stringWithFormat:@"%@ %@ (Tự nhận đang TẮT)", badge, svcLabel];
                            return res;
                        }
                        res.isARRecoveryOverride = YES;
                        res.orderAction = OrderActionTapAccept;
                        res.orderTargetPoint = [self computeAcceptPointWithAcceptBlock:acceptBlock
                                                                            screenSize:screenSize
                                                                                config:config];
                        NSString *kmNote = (bikeKm > 0.1) ? [NSString stringWithFormat:@" • %.1fkm", bikeKm] : @"";
                        res.orderReason = (detectedFare > 0)
                            ? [NSString stringWithFormat:@"%@ %@ (%ldđ%@%@) -> NHẬN KÉO TỈ LỆ",
                               badge, svcLabel, (long)detectedFare, nonFoodDiscNote, kmNote]
                            : [NSString stringWithFormat:@"%@ %@%@ -> NHẬN KÉO TỈ LỆ",
                               badge, svcLabel, kmNote];
                        return res;
                    }
                }

                if (config.rejectAllBike) {
                    if (headerWasCoveredByBanner && retryCount < 4) {
                        res.orderAction = OrderActionHeaderCovered;
                        res.orderReason = @"Đơn Bike cần bấm [X] (Không chở người) nhưng Banner đang che góc trên -> Vuốt hất Banner trước...";
                        return res;
                    }
                    res.orderAction = OrderActionTapRejectX;
                    res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                     cuocPhiBlock:cuocPhiBlock
                                                                       screenSize:screenSize
                                                                           config:config];
                    res.orderReason = (detectedFare > 0)
                        ? [NSString stringWithFormat:@"%@ (%ldđ%@ - Không chở người: Hủy sạch Bike) -> BẤM [X]", svcLabel, (long)detectedFare, nonFoodDiscNote]
                        : [NSString stringWithFormat:@"%@ (Không chở người: Hủy sạch Bike) -> BẤM [X]", svcLabel];
                    return res;
                }

                if (detectedFare <= 0) {
                    if (retryCount < 6) {
                        res.orderAction = OrderActionWaitRetryPrice;
                        res.orderReason = @"Đang chờ load giá đơn Bike (Kiểm tra ngưỡng Không chở người)...";
                        return res;
                    } else {
                        if (headerWasCoveredByBanner && retryCount < 4) {
                            res.orderAction = OrderActionHeaderCovered;
                            res.orderReason = @"Đơn Bike cần bấm [X] nhưng Banner đang che góc trên -> Vuốt hất Banner trước...";
                            return res;
                        }
                        res.orderAction = OrderActionTapRejectX;
                        res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                         cuocPhiBlock:cuocPhiBlock
                                                                           screenSize:screenSize
                                                                               config:config];
                        res.orderReason = [NSString stringWithFormat:@"%@ (Không rõ giá sau 6 nhịp - Không chở người) -> BẤM [X]", svcLabel];
                        return res;
                    }
                }

                if (detectedFare < config.minBikePriceVND) {
                    if (headerWasCoveredByBanner && retryCount < 4) {
                        res.orderAction = OrderActionHeaderCovered;
                        res.orderReason = [NSString stringWithFormat:@"%@ (%ldđ%@ < %ldđ) nhưng Banner đang che nút [X] -> Vuốt hất Banner trước...",
                                           svcLabel, (long)detectedFare, nonFoodDiscNote, (long)config.minBikePriceVND];
                        return res;
                    }
                    res.orderAction = OrderActionTapRejectX;
                    res.orderTargetPoint = [self computeClosePointWithHeaderBlock:foodAnchorBlk
                                                                     cuocPhiBlock:cuocPhiBlock
                                                                       screenSize:screenSize
                                                                           config:config];
                    res.orderReason = [NSString stringWithFormat:@"%@ (%ldđ%@ < %ldđ - Không chở người) -> BẤM [X]",
                                       svcLabel, (long)detectedFare, nonFoodDiscNote, (long)config.minBikePriceVND];
                    return res;
                }

                if (!config.autoAcceptBike) {
                    res.orderAction = OrderActionSkipDisabled;
                    res.orderReason = [NSString stringWithFormat:@"%@ (%ldđ%@ >= %ldđ, Tự nhận đang TẮT)",
                                       svcLabel, (long)detectedFare, nonFoodDiscNote, (long)config.minBikePriceVND];
                    return res;
                }

                res.orderAction = OrderActionTapAccept;
                res.orderTargetPoint = [self computeAcceptPointWithAcceptBlock:acceptBlock
                                                                    screenSize:screenSize
                                                                        config:config];
                res.orderReason = [NSString stringWithFormat:@"%@ (%ldđ%@ >= %ldđ) -> NHẬN CHUYẾN",
                                   svcLabel, (long)detectedFare, nonFoodDiscNote, (long)config.minBikePriceVND];
                return res;
            }

            if (!config.autoAcceptBike) {
                res.orderAction = OrderActionSkipDisabled;
                res.orderReason = [NSString stringWithFormat:@"%@ (Tự nhận đang TẮT)", svcLabel];
                return res;
            }

            res.orderAction = OrderActionTapAccept;
            res.orderTargetPoint = [self computeAcceptPointWithAcceptBlock:acceptBlock
                                                                screenSize:screenSize
                                                                    config:config];
            res.orderReason = (detectedFare > 0)
                ? [NSString stringWithFormat:@"%@ (%ldđ%@) -> NHẬN CHUYẾN", svcLabel, (long)detectedFare, nonFoodDiscNote]
                : [NSString stringWithFormat:@"%@ -> NHẬN CHUYẾN", svcLabel];
            return res;
        }

        // --- BRANCH C: HEADER COVERED BY BANNER OR MID-TRANSITION (NEVER BLIND-ACCEPT!) ---
        res.isGreenFood = NO;
        if (retryCount < 6) {
            res.orderAction = OrderActionHeaderCovered;
            res.orderReason = @"Tiêu đề dịch vụ đang khuất (banner/chuyển cảnh) -> Chờ/hất banner đọc lại...";
            return res;
        } else {
            res.orderAction = OrderActionSkipDisabled;
            res.orderReason = @"[AN TOÀN] Tiêu đề đơn bị che khuất quá lâu -> Không bấm mù tránh nhầm Food!";
            return res;
        }
    }

    return res;
}

@end
