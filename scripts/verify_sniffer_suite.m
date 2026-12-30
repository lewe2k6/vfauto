#import <Foundation/Foundation.h>
#import "SharedConfig.h"
#import "GSMOrderPayloadSniffer.h"
#import "HanoiFoodFilterEngine.h"
#import "OrderScanner.h"
#import "StealthStatusPillHUD.h"
#import "TelegramLogRelay.h"
#import "FarePopupOverlayHUD.h"

@implementation FilterConfig
- (instancetype)init {
    self = [super init];
    if (self) {
        _masterEnabled              = YES;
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
        _express2HShopeeNightStartMin   = 1200;
        _express2HShopeeNightEndMin     = 480;
        _mapRelayReturnToDriver         = YES;
        _telegramLogEnabled             = NO;
        _telegramBotToken               = @"";
        _telegramChatId                 = @"";
        _telegramLogMode                = 1;
        _telegramAutoSendDailyFile      = YES;
        _rejectAllFood              = NO;
        _minFoodPriceVND           = 25000;
        _foodBlockMallAndBasement  = YES;
        _foodBlockCrowdedChains    = YES;
        _foodMaxMerchantOrders     = 8000;
        _foodMallKeywords          = kDefaultFoodMallKeywords;
        _foodChainKeywords         = kDefaultFoodChainKeywords;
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
    }
    return self;
}
+ (instancetype)loadFromDisk {
    return [[FilterConfig alloc] init];
}
- (void)saveToDiskAndNotify:(BOOL)sendNotify {}
@end

NSString *dailyFullLogFilePathForDateYMD(NSString *dateYMD) {
    NSString *ymd = (dateYMD.length == 10) ? dateYMD : LocalCalendarDateYMDForEpoch(0.0, nil);
    return [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.log", ymd]];
}

NSString *dailyOrderJSONLFilePathForDateYMD(NSString *dateYMD) {
    NSString *ymd = (dateYMD.length == 10) ? dateYMD : LocalCalendarDateYMDForEpoch(0.0, nil);
    return [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.jsonl", ymd]];
}

@implementation RuntimeDaemonState
- (instancetype)init {
    self = [super init];
    if (self) {
        _arEffectivePct    = -1.0;
        _arServerPct       = -1.0;
        _arServerRank      = @"";
        _arTrackingDateYMD = @"";
    }
    return self;
}
+ (instancetype)loadState {
    return [[RuntimeDaemonState alloc] init];
}
- (void)saveStateAndNotify:(BOOL)sendNotify {}
@end

static int gFailures = 0;
static int gPasses   = 0;

#define ASSERT_TRUE(cond, msg, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "❌ [FAIL] Line %d: " msg "\n", __LINE__, ##__VA_ARGS__); \
        gFailures++; \
    } else { \
        gPasses++; \
    } \
} while (0)

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        printf("==> Running GSMOrderPayloadSniffer & HanoiFoodFilterEngine Verification Suite...\n");

        FilterConfig *cfg = [[FilterConfig alloc] init];
        GSMOrderPayloadSniffer *sniffer = [GSMOrderPayloadSniffer sharedSniffer];
        HanoiFoodFilterEngine *foodEngine = [HanoiFoodFilterEngine sharedEngine];

        printf("    Loaded Hanoi Offline DB: %ld merchants, %ld street pins (ready=%d)\n",
               (long)foodEngine.loadedMerchantCount,
               (long)foodEngine.loadedStreetPinCount,
               foodEngine.isIndexReady ? 1 : 0);
        ASSERT_TRUE(foodEngine.isIndexReady && foodEngine.loadedMerchantCount > 15000,
                    "Hanoi offline food index must load >15,000 merchants");

        // ---------------------------------------------------------------------
        // TEST 1: ULID 48-bit Timestamp Decoder
        // ---------------------------------------------------------------------
        double ts = [GSMOrderPayloadSniffer decodeULIDTimestampEpoch:@"01HJN66X4T48BY3M7NA34XZZJW"];
        ASSERT_TRUE(fabs(ts - 1703665693.850) < 0.001, "ULID timestamp expected 1703665693.850, got %.3f", ts);

        // ---------------------------------------------------------------------
        // TEST 2: Real GSM Express Order with package_types [{"id":"food"}]
        // Must NEVER be misclassified as Green Food!
        // ---------------------------------------------------------------------
        NSDictionary *expressJson = @{
            @"id": @"01HJN66X4T48BY3M7NA34XZZJW",
            @"distance": @(23.581494),
            @"express_detail": @{
                @"package_types": @[
                    @{ @"id": @"food", @"title": @"Thức ăn" }
                ]
            },
            @"fee": @{
                @"total_pay": @(11000),
                @"total_fee": @(11000),
                @"display": @"11.000đ",
                @"fee_breakdown": @{ @"base_fee": @(11000) }
            },
            @"service": @{
                @"display_name": @"Giao Hàng",
                @"service_type": @"EXPRESS-ONDEMAND"
            },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"name": @"An Nguyen",
                    @"short_address": @"Vincom Plaza Long Biên",
                    @"address": @"P. Chu Huy Mân, Phúc Lợi, Long Biên, Hà Nội",
                    @"latitude": @(21.04968),
                    @"longitude": @(105.917003)
                },
                @{
                    @"type": @"DROP OFF",
                    @"name": @"Binh Le",
                    @"short_address": @"Ga Hà Nội",
                    @"address": @"120 Đ. Lê Duẩn, Văn Miếu, Hoàn Kiếm, Hà Nội",
                    @"latitude": @(21.023944),
                    @"longitude": @(105.840557)
                }
            ]
        };
        GSMSniffedOrder *expOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:expressJson sourceTag:@"Test"];
        ASSERT_TRUE(expOrd != nil, "Express order must parse");
        ASSERT_TRUE(expOrd.isBikeOrExpress == YES && expOrd.isGreenFood == NO,
                    "EXPRESS-ONDEMAND with food package_type must be Bike/Express (NOT Green Food!)");
        ASSERT_TRUE(expOrd.totalPayVND == 11000, "Express totalPayVND must be 11000");

        // ---------------------------------------------------------------------
        // TEST 3: Raw Dirty Buffer Extraction with Preceding Sibling JSON
        // ---------------------------------------------------------------------
        NSString *rawStream = @"SQLITE_WAL_HEADER\x00\x01{\"other\":\"sibling\",\"nested\":{\"a\":1}}   "
                              @"{\"data\":{\"id\":\"01HKCAB44HEK87D5KXJCFGBMW9\",\"distance\":\"4.65\","
                              @"\"fee\":{\"total_pay\":18000,\"fee_breakdown\":{\"base_fee\":18000}},"
                              @"\"service\":{\"display_name\":\"Green Food\",\"service_type\":\"FOOD-DELIVERY\"},"
                              @"\"path\":[{\"type\":\"PICK UP\",\"name\":\"Bún Bò Huế 65\",\"short_address\":\"65 Đường Láng\","
                              @"\"address\":\"65 Đường Láng, Ngã Tư Sở, Đống Đa, Hà Nội\",\"latitude\":21.0038,\"longitude\":105.8188},"
                              @"{\"type\":\"DROP OFF\",\"short_address\":\"120 Lê Duẩn\",\"address\":\"120 Lê Duẩn, Hoàn Kiếm, Hà Nội\","
                              @"\"latitude\":21.0239,\"longitude\":105.8405}]}}\x00TRAILING_GARBAGE";
        NSData *streamData = [rawStream dataUsingEncoding:NSUTF8StringEncoding];
        const uint8_t *bytes = (const uint8_t *)streamData.bytes;
        const uint8_t *hitPtr = (const uint8_t *)memmem(bytes, streamData.length, "\"fee_breakdown\"", 15);
        ASSERT_TRUE(hitPtr != NULL, "Must locate fee_breakdown in raw stream");
        GSMSniffedOrder *extracted = [sniffer extractOrderAroundOffset:(size_t)(hitPtr - bytes)
                                                              inBuffer:bytes
                                                                length:streamData.length
                                                             sourceTag:@"CacheWAL"];
        ASSERT_TRUE(extracted != nil, "Must extract balanced order JSON from dirty buffer");
        ASSERT_TRUE([extracted.orderId isEqualToString:@"01HKCAB44HEK87D5KXJCFGBMW9"], "Extracted ULID must match");
        ASSERT_TRUE(extracted.isGreenFood == YES && extracted.isBikeOrExpress == NO, "Must classify FOOD-DELIVERY as Green Food");
        ASSERT_TRUE(extracted.totalPayVND == 18000, "Extracted totalPayVND must be 18000");
        ASSERT_TRUE(fabs(extracted.serverDistanceKm - 4.65) < 0.001, "Extracted serverDistanceKm must be 4.65");

        // ---------------------------------------------------------------------
        // TEST 4: Gate 1 — Screen Truncated "..." Mall Address vs Full Payload
        // ---------------------------------------------------------------------
        NSDictionary *mallFoodJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMW1",
            @"distance": @(5.2),
            @"fee": @{ @"total_pay": @(32000) },
            @"service": @{ @"display_name": @"Green Food", @"service_type": @"FOOD-DELIVERY" },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"name": @"Quán Ăn Ngon",
                    @"short_address": @"Tầng hầm B1, Vincom Center Bà Triệu",
                    @"address": @"191 Bà Triệu, Lê Đại Hành, Hai Bà Trưng, Hà Nội",
                    @"latitude": @(21.0112),
                    @"longitude": @(105.8497)
                },
                @{
                    @"type": @"DROP OFF",
                    @"short_address": @"85 Xuân Thủy",
                    @"address": @"85 Xuân Thủy, Dịch Vọng Hậu, Cầu Giấy, Hà Nội",
                    @"latitude": @(21.0368),
                    @"longitude": @(105.7848)
                }
            ]
        };
        GSMSniffedOrder *mallOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:mallFoodJson sourceTag:@"Test"];
        // Simulate screen OCR where "Vincom Center Bà Triệu" was truncated to "Quán Ăn Ngon..."
        FoodFilterEvaluation *evMall = [foodEngine evaluateGreenFoodWithFare:32000
                                                                 pickupTitle:@"Quán Ăn Ngon..."
                                                              pickupSubtitle:@"Số 191..."
                                                                dropoffTitle:@"85 Xuân Thủy"
                                                             dropoffSubtitle:@"Cầu Giấy, Hà Nội"
                                                                sniffedOrder:mallOrd
                                                                      config:cfg
                                                                  retryCount:1];
        ASSERT_TRUE(evMall.decision == FoodFilterDecisionRejectHard,
                    "Untruncated Mall/Basement in payload must trigger Gate 1 Hard Reject even when OCR text was truncated with '...'");

        // ---------------------------------------------------------------------
        // TEST 5: Gate 2A — Clean Shop with Price >= minFoodPriceVND (28k >= 25k)
        // Must ACCEPT immediately WITHOUT measuring or rejecting by short distance (1.1km)!
        // ---------------------------------------------------------------------
        NSDictionary *highPriceShortFoodJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMW2",
            @"distance": @(1.10), // Short distance 1.1km, but price is 28,000 >= 25,000!
            @"fee": @{ @"total_pay": @(28000) },
            @"service": @{ @"display_name": @"Green Food", @"service_type": @"FOOD-DELIVERY" },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"name": @"Phở Bò Gia Truyền Nam Định",
                    @"short_address": @"102 Thái Thịnh",
                    @"address": @"102 Thái Thịnh, Ngã Tư Sở, Đống Đa, Hà Nội",
                    @"latitude": @(21.0075),
                    @"longitude": @(105.8195)
                },
                @{
                    @"type": @"DROP OFF",
                    @"short_address": @"45 Thái Hà",
                    @"address": @"45 Thái Hà, Trung Liệt, Đống Đa, Hà Nội",
                    @"latitude": @(21.0115),
                    @"longitude": @(105.8215)
                }
            ]
        };
        GSMSniffedOrder *highPriceOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:highPriceShortFoodJson sourceTag:@"Test"];
        FoodFilterEvaluation *evHighPrice = [foodEngine evaluateGreenFoodWithFare:28000
                                                                      pickupTitle:@"Phở Bò Gia Truyền..."
                                                                   pickupSubtitle:@"102 Thái Thịnh..."
                                                                     dropoffTitle:@"45 Thái Hà"
                                                                  dropoffSubtitle:@"Đống Đa"
                                                                     sniffedOrder:highPriceOrd
                                                                           config:cfg
                                                                       retryCount:1];
        ASSERT_TRUE(evHighPrice.decision == FoodFilterDecisionAccept,
                    "Clean Food with Price >= minFoodPriceVND (28k >= 25k) must ACCEPT immediately even if distance is 1.1km");
        ASSERT_TRUE(evHighPrice.estimatedDistanceKm == 0.0,
                    "When Price >= minFoodPriceVND, engine must NOT measure distance (got %.2fkm)", evHighPrice.estimatedDistanceKm);

        // ---------------------------------------------------------------------
        // TEST 6: Gate 2B — Clean Shop with Price < minFoodPriceVND (15k < 25k) & Short Distance (1.6km <= 3.0km)
        // Must measure distance and REJECT!
        // ---------------------------------------------------------------------
        NSDictionary *lowPriceShortFoodJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMW3",
            @"distance": @(1.60),
            @"fee": @{ @"total_pay": @(15000) },
            @"service": @{ @"display_name": @"Green Food", @"service_type": @"FOOD-DELIVERY" },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"name": @"Bún Riêu Cua Tóp Mỡ",
                    @"short_address": @"102 Thái Thịnh",
                    @"address": @"102 Thái Thịnh, Ngã Tư Sở, Đống Đa, Hà Nội",
                    @"latitude": @(21.0075),
                    @"longitude": @(105.8195)
                },
                @{
                    @"type": @"DROP OFF",
                    @"short_address": @"45 Thái Hà",
                    @"address": @"45 Thái Hà, Trung Liệt, Đống Đa, Hà Nội",
                    @"latitude": @(21.0115),
                    @"longitude": @(105.8215)
                }
            ]
        };
        GSMSniffedOrder *lowShortOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:lowPriceShortFoodJson sourceTag:@"Test"];
        FoodFilterEvaluation *evLowShort = [foodEngine evaluateGreenFoodWithFare:15000
                                                                     pickupTitle:@"Bún Riêu Cua..."
                                                                  pickupSubtitle:@"102 Thái Thịnh"
                                                                    dropoffTitle:@"45 Thái Hà"
                                                                 dropoffSubtitle:@"Đống Đa"
                                                                    sniffedOrder:lowShortOrd
                                                                          config:cfg
                                                                      retryCount:1];
        ASSERT_TRUE(evLowShort.decision == FoodFilterDecisionRejectLowShort,
                    "Clean Food with Price < 25k (15k) and Distance 1.6km <= 3.0km must REJECT");
        ASSERT_TRUE(fabs(evLowShort.estimatedDistanceKm - 1.60) < 0.01,
                    "Must measure exact 1.60km distance from payload when Price < minFoodPriceVND");

        // ---------------------------------------------------------------------
        // TEST 7: Gate 2C — Clean Shop with Price < minFoodPriceVND (16k < 25k) & Long Distance (4.5km > 3.0km)
        // Even when Dropoff OCR text on screen hasn't loaded yet, payload distance rescues it in 0ms!
        // ---------------------------------------------------------------------
        NSDictionary *lowPriceLongFoodJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMW4",
            @"distance": @(4.50),
            @"fee": @{ @"total_pay": @(16000) },
            @"service": @{ @"display_name": @"Green Food", @"service_type": @"FOOD-DELIVERY" },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"name": @"Bún Đậu Mắm Tôm Cô Tuyết",
                    @"short_address": @"102 Thái Thịnh",
                    @"address": @"102 Thái Thịnh, Ngã Tư Sở, Đống Đa, Hà Nội",
                    @"latitude": @(21.0075),
                    @"longitude": @(105.8195)
                },
                @{
                    @"type": @"DROP OFF",
                    @"short_address": @"120 Lê Duẩn",
                    @"address": @"120 Lê Duẩn, Văn Miếu, Hoàn Kiếm, Hà Nội",
                    @"latitude": @(21.023944),
                    @"longitude": @(105.840557)
                }
            ]
        };
        GSMSniffedOrder *lowLongOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:lowPriceLongFoodJson sourceTag:@"Test"];
        FoodFilterEvaluation *evLowLong = [foodEngine evaluateGreenFoodWithFare:16000
                                                                    pickupTitle:@"Bún Đậu Mắm Tôm..."
                                                                 pickupSubtitle:@"102 Thái Thịnh"
                                                                   dropoffTitle:@"" // Even if OCR dropoff is blank/truncated!
                                                                dropoffSubtitle:@""
                                                                   sniffedOrder:lowLongOrd
                                                                         config:cfg
                                                                     retryCount:0];
        ASSERT_TRUE(evLowLong.decision == FoodFilterDecisionAccept,
                    "Clean Food with Price < 25k (16k) and Payload Distance 4.50km > 3.0km must ACCEPT in 0ms");

        // ---------------------------------------------------------------------
        // TEST 8: 3-Lock Verification — Home Screen Banner Delay (8s old), Motion Blur Correction & Stale Rejection
        // ---------------------------------------------------------------------
        double now = [[NSDate date] timeIntervalSince1970];
        lowShortOrd.orderTimestampEpoch = now - 8.5; // User saw banner on Home Screen and tapped 8.5s later
        lowShortOrd.sniffedAtEpoch      = now - 8.5;
        [sniffer cacheParsedOrder:lowShortOrd];

        // 8A: Matching address + OCR motion blur (15,000đ misread as 75,000đ by OCR) -> Must match and return 15,000đ!
        GSMSniffedOrder *matchedBlur = [sniffer sniffActiveOrderWithConfig:cfg
                                                               ocrPriceVND:75000
                                                           isOCRHeaderFood:YES
                                                        isOCRHeaderNonFood:NO
                                                                pickupText:@"Bún Riêu Cua 102 Thái Thịnh"
                                                               dropoffText:@"45 Thái Hà"];
        ASSERT_TRUE(matchedBlur != nil && matchedBlur.totalPayVND == 15000,
                    "When pickup address matches on screen, sniffer must match and correct OCR motion-blurred fare 75k -> 15k");

        // 8B: Conflicting new popup on screen ("85 Xuân Thủy, Cầu Giấy", 29,000đ) -> Lock 3 MUST reject stale 102 Thái Thịnh order!
        GSMSniffedOrder *conflictOrd = [sniffer sniffActiveOrderWithConfig:cfg
                                                               ocrPriceVND:29000
                                                           isOCRHeaderFood:YES
                                                        isOCRHeaderNonFood:NO
                                                                pickupText:@"Bánh Mì Chảo 85 Xuân Thủy Cầu Giấy"
                                                               dropoffText:@"144 Xuân Thủy"];
        ASSERT_TRUE(conflictOrd == nil,
                    "Lock 3 must reject cached order when visible OCR address conflicts");

        // 8C: Lock 1 (markOrderHandled:) permanently locks out handled orderId
        [sniffer markOrderHandled:lowShortOrd.orderId];
        GSMSniffedOrder *afterHandled = [sniffer sniffActiveOrderWithConfig:cfg
                                                                ocrPriceVND:15000
                                                            isOCRHeaderFood:YES
                                                         isOCRHeaderNonFood:NO
                                                                 pickupText:@"Bún Riêu Cua 102 Thái Thịnh"
                                                                dropoffText:@"45 Thái Hà"];
        ASSERT_TRUE(afterHandled == nil,
                    "Lock 1 must never return an orderId after markOrderHandled: is called");

        // ---------------------------------------------------------------------
        // TEST 9: StealthStatusPillHUD — iPhone 8 (375x667pt) Zero-Collision Geometry & Retina Bitmap Rendering
        // ---------------------------------------------------------------------
        CGSize ip8Screen = CGSizeMake(375.0, 667.0);
        CGRect compactRect = [StealthStatusPillHUD logicalFrameForCompact:YES screenSize:ip8Screen];
        CGRect toastRect   = [StealthStatusPillHUD logicalFrameForCompact:NO  screenSize:ip8Screen];

        // 9A: Compact pill sits in empty iPhone 8 Status Bar corridor x=215..307, y=2..18pt
        ASSERT_TRUE(CGRectGetMinX(compactRect) >= 214.0 && CGRectGetMaxX(compactRect) <= 308.0,
                    "Compact pill X=[%.1f..%.1f] must clear iOS clock (<=212pt) and GPS/Battery (>=310pt)",
                    CGRectGetMinX(compactRect), CGRectGetMaxX(compactRect));
        ASSERT_TRUE(CGRectGetMinY(compactRect) >= 1.5 && CGRectGetMaxY(compactRect) <= 19.0,
                    "Compact pill Y=[%.1f..%.1f] must stay inside top 20pt iOS Status Bar and >=16pt above ScreenTouchEngine sensors (y>=34pt)",
                    CGRectGetMinY(compactRect), CGRectGetMaxY(compactRect));
        CGFloat compactCenterY = CGRectGetMidY(compactRect);
        ASSERT_TRUE(compactCenterY < 21.0,
                    "Compact pill centerY=%.2f must be strictly below OrderScanner 21.0pt Status Bar OCR cutoff",
                    compactCenterY);

        // 9B: Expanded 2.5s Toast pill sits in x=138..307, y=1.8..18.3pt
        ASSERT_TRUE(CGRectGetMinX(toastRect) >= 137.0 && CGRectGetMaxX(toastRect) <= 308.0,
                    "Toast pill X=[%.1f..%.1f] must clear left 'Google Maps 4G' (<=136pt) and right GPS/Battery (>=310pt)",
                    CGRectGetMinX(toastRect), CGRectGetMaxX(toastRect));
        ASSERT_TRUE(CGRectGetMaxY(toastRect) < 20.0 && CGRectGetMidY(toastRect) < 21.0,
                    "Toast pill Y=[%.1f..%.1f] must never touch Xanh SM header/buttons (y>=24pt) or OrderPopup [X] at (342, 52)",
                    CGRectGetMinY(toastRect), CGRectGetMaxY(toastRect));

        // 9C: Retina @2x CoreGraphics + CoreText capsule bitmap rendering
        CGImageRef imgCompact = [StealthStatusPillHUD createPillBitmapWithText:@"CANH 12/4"
                                                                     isCompact:YES
                                                                         bgRed:0.05 bgGreen:0.08 bgBlue:0.11 bgAlpha:0.88
                                                                     borderRed:0.00 borderGreen:0.88 borderBlue:0.48
                                                                        dotRed:0.00 dotGreen:0.92 dotBlue:0.48
                                                                         scale:2.0];
        ASSERT_TRUE(imgCompact != NULL && CGImageGetWidth(imgCompact) == 184 && CGImageGetHeight(imgCompact) == 32,
                    "Compact @2x bitmap must render at 184x32px");
        if (imgCompact) CGImageRelease(imgCompact);

        CGImageRef imgToast = [StealthStatusPillHUD createPillBitmapWithText:@"HỦY Food 17k • 1.9km"
                                                                   isCompact:NO
                                                                       bgRed:0.42 bgGreen:0.09 bgBlue:0.07 bgAlpha:0.94
                                                                   borderRed:1.00 borderGreen:0.32 borderBlue:0.32
                                                                      dotRed:1.00 dotGreen:0.40 dotBlue:0.35
                                                                       scale:2.0];
        ASSERT_TRUE(imgToast != NULL && CGImageGetWidth(imgToast) == 338 && CGImageGetHeight(imgToast) == 33,
                    "Toast @2x bitmap must render at 338x33px with auto-shrinking Vietnamese text");
        if (imgToast) CGImageRelease(imgToast);

        // ---------------------------------------------------------------------
        // TEST 10: iPhone 8 Performance & Zero-4G Offline Hanoi Distance Routing
        // When sniffedOrder is nil (pure OCR fallback) and both addresses are in Hanoi Offline DB (123,757 coords),
        // distance must compute in < 20ms with 0 Byte 4G!
        // ---------------------------------------------------------------------
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        FoodFilterEvaluation *evOfflineLong = [foodEngine evaluateGreenFoodWithFare:17000
                                                                        pickupTitle:@"Bún Bò Huế 65"
                                                                     pickupSubtitle:@"65 Đường Láng, Đống Đa, Hà Nội"
                                                                       dropoffTitle:@"85 Xuân Thủy"
                                                                    dropoffSubtitle:@"85 Xuân Thủy, Cầu Giấy, Hà Nội"
                                                                       sniffedOrder:nil
                                                                             config:cfg
                                                                         retryCount:0];
        double elapsedOfflineMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
        ASSERT_TRUE(evOfflineLong.decision == FoodFilterDecisionAccept && evOfflineLong.estimatedDistanceKm > 3.5,
                    "Offline Hanoi distance (65 Đường Láng -> 85 Xuân Thủy) must exceed 3.5km and ACCEPT (got %.2fkm)",
                    evOfflineLong.estimatedDistanceKm);
        ASSERT_TRUE(elapsedOfflineMs < 25.0,
                    "Zero-4G Offline Hanoi distance must complete in < 25ms without any HTTP call (took %.2fms)",
                    elapsedOfflineMs);

        // ---------------------------------------------------------------------
        // TEST 11: v5.6.16 Regression Guards — Food Pause 'NGHỈ 120s' & Active Trip 'TRONG CUỐC' Pill Rendering
        // ---------------------------------------------------------------------
        ASSERT_TRUE([kCurrentDaemonVersion isEqualToString:@"5.6.16"],
                    "kCurrentDaemonVersion must be 5.6.16 (got %s)", [kCurrentDaemonVersion UTF8String]);
        CGImageRef imgPause = [StealthStatusPillHUD createPillBitmapWithText:@"NGHỈ 120s"
                                                                   isCompact:YES
                                                                       bgRed:0.15 bgGreen:0.10 bgBlue:0.03 bgAlpha:0.91
                                                                   borderRed:1.00 borderGreen:0.70 borderBlue:0.00
                                                                      dotRed:1.00 dotGreen:0.75 dotBlue:0.05
                                                                       scale:2.0];
        ASSERT_TRUE(imgPause != NULL && CGImageGetWidth(imgPause) == 184 && CGImageGetHeight(imgPause) == 32,
                    "Food Pause 'NGHỈ 120s' compact @2x pill must render cleanly at 184x32px");
        if (imgPause) CGImageRelease(imgPause);

        CGImageRef imgTrip = [StealthStatusPillHUD createPillBitmapWithText:@"TRONG CUỐC"
                                                                  isCompact:YES
                                                                      bgRed:0.05 bgGreen:0.10 bgBlue:0.18 bgAlpha:0.88
                                                                  borderRed:0.16 borderGreen:0.71 borderBlue:0.96
                                                                     dotRed:0.16 dotGreen:0.75 dotBlue:1.00
                                                                      scale:2.0];
        ASSERT_TRUE(imgTrip != NULL && CGImageGetWidth(imgTrip) == 184 && CGImageGetHeight(imgTrip) == 32,
                    "Active Trip 'TRONG CUỐC' compact @2x pill must render cleanly at 184x32px");
        if (imgTrip) CGImageRelease(imgTrip);

        // ---------------------------------------------------------------------
        // TEST 12: v5.3.0 MDModels.GroupOrder (group_data, orders[], fee_data, shuttle_path[])
        // ---------------------------------------------------------------------
        NSDictionary *groupOrderJson = @{
            @"group_data": @{
                @"id": @"01HKCAB44HEK87D5KXJCFGBMW7",
                @"distance": @(4.85),
                @"fee_data": @{
                    @"total_pay": @(34000),
                    @"total_fee": @(34000),
                    @"fee_breakdown": @{ @"base_fee": @(34000) }
                },
                @"shuttle_path": @[
                    @{
                        @"type": @"PICK UP",
                        @"name": @"Cơm Thố Bách Khoa",
                        @"short_address": @"112 Tạ Quang Bửu",
                        @"address": @"112 Tạ Quang Bửu, Bách Khoa, Hai Bà Trưng, Hà Nội",
                        @"latitude": @(21.0042),
                        @"longitude": @(105.8468)
                    },
                    @{
                        @"type": @"DROP OFF",
                        @"name": @"Khach A",
                        @"short_address": @"88 Láng Hạ",
                        @"address": @"88 Láng Hạ, Đống Đa, Hà Nội",
                        @"latitude": @(21.0168),
                        @"longitude": @(105.8124)
                    }
                ],
                @"orders": @[
                    @{
                        @"id": @"01HKCAB44HEK87D5KXJCFGBMW8",
                        @"service": @{
                            @"display_name": @"Green Food Ghép",
                            @"service_type": @"FOOD-DELIVERY"
                        }
                    }
                ]
            }
        };
        GSMSniffedOrder *grpOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:groupOrderJson sourceTag:@"GroupWAL"];
        ASSERT_TRUE(grpOrd != nil && grpOrd.isGroupOrder == YES, "MDModels.GroupOrder must parse with isGroupOrder == YES");
        ASSERT_TRUE([grpOrd.orderId isEqualToString:@"01HKCAB44HEK87D5KXJCFGBMW7"], "GroupOrder top-level ULID must match");
        ASSERT_TRUE(grpOrd.isGreenFood == YES && grpOrd.totalPayVND == 34000, "GroupOrder Food classification & 34k fee_data must match");
        ASSERT_TRUE([grpOrd.pickupName isEqualToString:@"Cơm Thố Bách Khoa"] && [grpOrd.dropoffShortAddress isEqualToString:@"88 Láng Hạ"],
                    "GroupOrder shuttle_path pickup & dropoff must extract cleanly");

        // ---------------------------------------------------------------------
        // TEST 13: v5.3.0 Delta-Offset + SQLite WAL Checkpoint Head Wrap-Around Reader
        // ---------------------------------------------------------------------
        NSString *tmpWalPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_gsm_cache.db-wal"];
        NSMutableData *walData = [NSMutableData dataWithLength:320 * 1024]; // 320 KB (> 256 KB tail window)
        memset(walData.mutableBytes, 'A', walData.length);
        // Simulate SQLite WAL wrapping around to offset 64 (near head of 320KB file) after a checkpoint:
        NSString *headOrderStr = @"{\"id\":\"01HKCAB44HEK87D5KXJCFGBMW5\",\"distance\":3.7,\"fee_data\":{\"total_pay\":29000},"
                                 @"\"service\":{\"display_name\":\"Green Bike\",\"service_type\":\"BIKE\"},"
                                 @"\"shuttle_path\":[{\"type\":\"PICK UP\",\"short_address\":\"100 Kim Mã\",\"address\":\"100 Kim Mã, Ba Đình, Hà Nội\"},"
                                 @"{\"type\":\"DROP OFF\",\"short_address\":\"200 Cầu Giấy\",\"address\":\"200 Cầu Giấy, Hà Nội\"}]}";
        NSData *headJsonBytes = [headOrderStr dataUsingEncoding:NSUTF8StringEncoding];
        [walData replaceBytesInRange:NSMakeRange(64, headJsonBytes.length) withBytes:headJsonBytes.bytes];
        [walData writeToFile:tmpWalPath atomically:YES];

        NSMutableArray<GSMSniffedOrder *> *walCands = [NSMutableArray array];
        [sniffer scanFileTailAtPath:tmpWalPath
                          maxAgeSec:60.0
                           nowEpoch:[[NSDate date] timeIntervalSince1970]
                        targetULIDs:@[@"01HKCAB44HEK87D5KXJCFGBMW5"]
                          sourceTag:@"CacheWAL"
                     intoCandidates:walCands];
        ASSERT_TRUE(walCands.count == 1 && [walCands.firstObject.orderId isEqualToString:@"01HKCAB44HEK87D5KXJCFGBMW5"],
                    "Head/Tail WAL Reader must find wrapped-around order at offset 64 of a 320KB WAL file");

        // Now simulate Delta-Offset append of a new order at the end of the 320KB WAL file:
        NSString *tailOrderStr = @"   {\"id\":\"01HKCAB44HEK87D5KXJCFGBMW6\",\"distance\":2.4,\"fee\":{\"total_pay\":22000},"
                                 @"\"service\":{\"display_name\":\"Giao Hàng\",\"service_type\":\"EXPRESS-ONDEMAND\"},"
                                 @"\"path\":[{\"type\":\"PICK UP\",\"short_address\":\"15 Xuân Thủy\"},{\"type\":\"DROP OFF\",\"short_address\":\"80 Duy Tân\"}]}";
        [walData appendData:[tailOrderStr dataUsingEncoding:NSUTF8StringEncoding]];
        [walData writeToFile:tmpWalPath atomically:YES];

        NSMutableArray<GSMSniffedOrder *> *deltaCands = [NSMutableArray array];
        [sniffer scanFileTailAtPath:tmpWalPath
                          maxAgeSec:60.0
                           nowEpoch:[[NSDate date] timeIntervalSince1970]
                        targetULIDs:@[@"01HKCAB44HEK87D5KXJCFGBMW6"]
                          sourceTag:@"CacheWAL"
                     intoCandidates:deltaCands];
        ASSERT_TRUE(deltaCands.count == 1 && [deltaCands.firstObject.orderId isEqualToString:@"01HKCAB44HEK87D5KXJCFGBMW6"],
                    "Delta-Offset Reader must read newly appended bytes at tail of WAL file in <0.05ms");
        [[NSFileManager defaultManager] removeItemAtPath:tmpWalPath error:nil];

        // ---------------------------------------------------------------------
        // TEST 14: v5.4.0 Express Long Châu Note Blocker ("TX đến Nhà Thuốc Long Châu")
        // - 14A: Single Express order with "TX đến Nhà Thuốc Long Châu vui lòng..." in address_note -> REJECT
        // - 14B: GroupOrder (Express 2H) where shuttle_path omits address_note and orders[1].path[0].address_note has "TX đến Nhà Thuốc Long Châu..." -> REJECT
        // - 14C: Normal Express order where pickupName/short_address is "Nhà thuốc FPT Long Châu" but address_note is normal -> MUST NOT REJECT (0% false positive!)
        // ---------------------------------------------------------------------
        OrderScanner *scanner = [OrderScanner sharedScanner];

        NSDictionary *longChauSingleJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMW9",
            @"distance": @(2.80),
            @"fee": @{ @"total_pay": @(24000) },
            @"service": @{ @"display_name": @"Siêu tốc", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"name": @"Cửa hàng 125",
                    @"short_address": @"125 Thái Hà",
                    @"address": @"125 Thái Hà, Trung Liệt, Đống Đa, Hà Nội",
                    @"address_note": @"TX đến Nhà Thuốc Long Châu vui lòng đọc mã đơn hàng cho dược sĩ, không ứng tiền"
                },
                @{
                    @"type": @"DROP OFF",
                    @"name": @"Anh Minh",
                    @"short_address": @"88 Láng Hạ",
                    @"address": @"88 Láng Hạ, Đống Đa, Hà Nội",
                    @"address_note": @"Gọi khách trước 5 phút"
                }
            ]
        };
        GSMSniffedOrder *lcSingleOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:longChauSingleJson sourceTag:@"TestLC1"];
        NSString *matchedLC1 = [scanner matchedBlockedExpressNoteInSniffedOrder:lcSingleOrd config:cfg];
        ASSERT_TRUE(matchedLC1 != nil && [matchedLC1 isEqualToString:@"TX đến Nhà Thuốc Long Châu"],
                    "Single Express order with 'TX đến Nhà Thuốc Long Châu vui lòng...' in address_note must match blocked note");

        NSDictionary *longChauGroupJson = @{
            @"group_data": @{
                @"id": @"01HKCAB44HEK87D5KXJCFGBMX0",
                @"distance": @(5.20),
                @"fee_data": @{ @"total_pay": @(38000) },
                @"shuttle_path": @[
                    @{
                        @"type": @"PICK UP",
                        @"short_address": @"104 Nguyễn Văn Cừ",
                        @"address": @"104 Nguyễn Văn Cừ, Long Biên, Hà Nội"
                    },
                    @{
                        @"type": @"DROP OFF",
                        @"short_address": @"25 Lý Thường Kiệt",
                        @"address": @"25 Lý Thường Kiệt, Hoàn Kiếm, Hà Nội"
                    }
                ],
                @"orders": @[
                    @{
                        @"id": @"01HKCAB44HEK87D5KXJCFGBMX1",
                        @"service": @{ @"display_name": @"Express 2H", @"service_type": @"EXPRESS-SAMEDAY" },
                        @"path": @[
                            @{
                                @"type": @"PICK UP",
                                @"short_address": @"104 Nguyễn Văn Cừ",
                                @"address_note": @"Gửi đồ bình thường"
                            }
                        ]
                    },
                    @{
                        @"id": @"01HKCAB44HEK87D5KXJCFGBMX2",
                        @"service": @{ @"display_name": @"Express 2H", @"service_type": @"EXPRESS-SAMEDAY" },
                        @"path": @[
                            @{
                                @"type": @"PICK UP",
                                @"short_address": @"210 Ngọc Lâm",
                                @"address_note": @"TX đến Nhà Thuốc Long Châu nhận túi thuốc niêm phong"
                            }
                        ]
                    }
                ]
            }
        };
        GSMSniffedOrder *lcGroupOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:longChauGroupJson sourceTag:@"TestLC2"];
        NSString *matchedLC2 = [scanner matchedBlockedExpressNoteInSniffedOrder:lcGroupOrd config:cfg];
        ASSERT_TRUE(matchedLC2 != nil && [matchedLC2 isEqualToString:@"TX đến Nhà Thuốc Long Châu"],
                    "GroupOrder Express 2H with 'TX đến Nhà Thuốc Long Châu...' nested inside orders[1].path[0].address_note must match");
        ASSERT_TRUE(lcGroupOrd.subOrderIds.count == 2 &&
                    [lcGroupOrd.subOrderIds containsObject:@"01HKCAB44HEK87D5KXJCFGBMX1"] &&
                    [lcGroupOrd.subOrderIds containsObject:@"01HKCAB44HEK87D5KXJCFGBMX2"],
                    "GroupOrder must extract child subOrderIds so child ULIDs are indexed and blacklisted together");
        [sniffer cacheParsedOrder:lcGroupOrd];
        [sniffer markOrderHandled:lcGroupOrd.orderId];
        ASSERT_TRUE([sniffer isOrderIdHandled:@"01HKCAB44HEK87D5KXJCFGBMX1"] &&
                    [sniffer isOrderIdHandled:@"01HKCAB44HEK87D5KXJCFGBMX2"],
                    "Marking a GroupOrder handled must also blacklist all of its child subOrderIds");

        NSDictionary *normalNearLongChauJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMX3",
            @"distance": @(3.40),
            @"fee": @{ @"total_pay": @(26000) },
            @"service": @{ @"display_name": @"Siêu tốc", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"name": @"Nhà Thuốc Long Châu - 125 Thái Hà",
                    @"short_address": @"Nhà Thuốc FPT Long Châu",
                    @"address": @"125 Thái Hà, Đống Đa, Hà Nội",
                    @"address_note": @"Mình đứng ở cửa nhà thuốc, tới nơi gọi số 0912345678 nhé"
                },
                @{
                    @"type": @"DROP OFF",
                    @"name": @"Chị Lan Long Châu",
                    @"short_address": @"45 Chùa Bộc",
                    @"address": @"45 Chùa Bộc, Đống Đa, Hà Nội",
                    @"address_note": @"Giao tận tay tại sảnh"
                }
            ]
        };
        GSMSniffedOrder *normalNearLCOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:normalNearLongChauJson sourceTag:@"TestLC3"];
        NSString *matchedLC3 = [scanner matchedBlockedExpressNoteInSniffedOrder:normalNearLCOrd config:cfg];
        ASSERT_TRUE(matchedLC3 == nil,
                    "Normal Express order with 'Nhà Thuốc Long Châu' in pickupName/short_address/dropoffName but NOT 'TX đến Nhà Thuốc Long Châu' in address_note must NEVER be falsely rejected");

        // ---------------------------------------------------------------------
        // TEST 14: Green Express 1H (Single + Long Chau Note)
        // ---------------------------------------------------------------------
        NSDictionary *express1hJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMX4",
            @"distance": @(4.20),
            @"fee": @{ @"total_pay": @(31000) },
            @"service": @{ @"display_name": @"Green Express 1h", @"service_type": @"EXPRESS-1H" },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"short_address": @"88 Trần Duy Hưng",
                    @"address_note": @"Lấy gói hàng tại lễ tân"
                },
                @{
                    @"type": @"DROP OFF",
                    @"short_address": @"120 Cầu Giấy",
                    @"address_note": @"Giao trong 1 giờ"
                }
            ]
        };
        GSMSniffedOrder *exp1hOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:express1hJson sourceTag:@"TestExp1H"];
        ASSERT_TRUE(exp1hOrd != nil && exp1hOrd.isBikeOrExpress && !exp1hOrd.isGreenFood && exp1hOrd.totalPayVND == 31000,
                    "Green Express 1h must classify as isBikeOrExpress=YES, isGreenFood=NO, fare=31000");
        ASSERT_TRUE([scanner matchedBlockedExpressNoteInSniffedOrder:exp1hOrd config:cfg] == nil,
                    "Normal Green Express 1h must not trigger Long Chau block");

        NSDictionary *express1hLCJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMX5",
            @"distance": @(3.10),
            @"fee": @{ @"total_pay": @(24000) },
            @"service": @{ @"display_name": @"Green Express 1h", @"service_type": @"EXPRESS-1H" },
            @"path": @[
                @{
                    @"type": @"PICK UP",
                    @"short_address": @"125 Thái Hà",
                    @"address_note": @"TX đến Nhà Thuốc Long Châu lấy đơn thuốc 1h"
                }
            ]
        };
        GSMSniffedOrder *exp1hLCOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:express1hLCJson sourceTag:@"TestExp1HLC"];
        NSString *matched1hLC = [scanner matchedBlockedExpressNoteInSniffedOrder:exp1hLCOrd config:cfg];
        ASSERT_TRUE(matched1hLC != nil && [matched1hLC isEqualToString:@"TX đến Nhà Thuốc Long Châu"],
                    "Green Express 1h with 'TX đến Nhà Thuốc Long Châu' in address_note must be rejected");

        // ---------------------------------------------------------------------
        // TEST 15: Passenger Bike Filter ("Không chở người") vs Express Delivery
        // ---------------------------------------------------------------------
        NSDictionary *bikeSmallJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMX6",
            @"distance": @(2.60),
            @"fee": @{ @"total_pay": @(24000) },
            @"service": @{ @"display_name": @"Green Bike", @"service_type": @"BIKE" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"302 Cầu Giấy" },
                @{ @"type": @"DROP OFF", @"short_address": @"120 Xuân Thủy" }
            ]
        };
        NSDictionary *bike50kJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMX7",
            @"distance": @(7.40),
            @"fee": @{ @"total_pay": @(50000) },
            @"service": @{ @"display_name": @"Green Bike", @"service_type": @"BIKE" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"54 Liễu Giai" },
                @{ @"type": @"DROP OFF", @"short_address": @"458 Minh Khai" }
            ]
        };
        NSDictionary *bike85kJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMX8",
            @"distance": @(12.50),
            @"fee": @{ @"total_pay": @(85000) },
            @"service": @{ @"display_name": @"Green Bike Plus", @"service_type": @"RIDE-BIKE" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"272 Võ Chí Công" },
                @{ @"type": @"DROP OFF", @"short_address": @"27 Cổ Linh" }
            ]
        };
        NSDictionary *expressSmallJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMX9",
            @"distance": @(2.10),
            @"fee": @{ @"total_pay": @(18000) },
            @"service": @{ @"display_name": @"Siêu tốc", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"15 Chùa Bộc" },
                @{ @"type": @"DROP OFF", @"short_address": @"88 Thái Hà" }
            ]
        };

        GSMSniffedOrder *bikeSmallOrd    = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bikeSmallJson sourceTag:@"TestBike24k"];
        GSMSniffedOrder *bike50kOrd      = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bike50kJson sourceTag:@"TestBike50k"];
        GSMSniffedOrder *bike85kOrd      = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bike85kJson sourceTag:@"TestBike85k"];
        GSMSniffedOrder *expressSmallOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:expressSmallJson sourceTag:@"TestExp18k"];

        ASSERT_TRUE(bikeSmallOrd.isPassengerBike && !bikeSmallOrd.isExpressDelivery && !bikeSmallOrd.isGreenFood,
                    "Green Bike 24k must classify as isPassengerBike=YES, isExpressDelivery=NO");
        ASSERT_TRUE(expressSmallOrd.isExpressDelivery && !expressSmallOrd.isPassengerBike && !expressSmallOrd.isGreenFood,
                    "Express Siêu tốc 18k must classify as isExpressDelivery=YES, isPassengerBike=NO");
        ASSERT_TRUE(exp1hOrd.isExpressDelivery && !exp1hOrd.isPassengerBike,
                    "Green Express 1h must classify as isExpressDelivery=YES, isPassengerBike=NO");

        // 15A: filterBikeEnabled = NO (default) -> small Bike 24k ACCEPTED
        cfg.autoAcceptBike    = YES;
        cfg.filterBikeEnabled = NO;
        cfg.rejectAllBike     = NO;
        cfg.minBikePriceVND   = 50000;
        NSString *rBikeOff = nil;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeSmallOrd config:cfg outReason:&rBikeOff] == OrderActionTapAccept,
                    "When filterBikeEnabled=NO, Green Bike 24k must still be accepted");

        // 15B: filterBikeEnabled = YES, minBikePriceVND = 50000 -> Bike 24k REJECTED, Bike 50k & 85k ACCEPTED, Express 18k & 1h ACCEPTED
        cfg.filterBikeEnabled = YES;
        cfg.rejectAllBike     = NO;
        cfg.minBikePriceVND   = 50000;
        NSString *rBike24 = nil, *rBike50 = nil, *rBike85 = nil, *rExp18 = nil, *rExp1h = nil, *rExpLC = nil;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeSmallOrd config:cfg outReason:&rBike24] == OrderActionTapRejectX,
                    "When filterBikeEnabled=YES (min 50k), Green Bike 24k must be rejected [X]");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bike50kOrd config:cfg outReason:&rBike50] == OrderActionTapAccept,
                    "When filterBikeEnabled=YES (min 50k), Green Bike 50k must be accepted");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bike85kOrd config:cfg outReason:&rBike85] == OrderActionTapAccept,
                    "When filterBikeEnabled=YES (min 50k), Green Bike Plus 85k must be accepted");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expressSmallOrd config:cfg outReason:&rExp18] == OrderActionTapAccept,
                    "When filterBikeEnabled=YES (min 50k), Express 18k must STILL be accepted (never blocked as Bike)");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:exp1hOrd config:cfg outReason:&rExp1h] == OrderActionTapAccept,
                    "When filterBikeEnabled=YES (min 50k), Green Express 1h 31k must STILL be accepted");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:exp1hLCOrd config:cfg outReason:&rExpLC] == OrderActionTapRejectX,
                    "When filterBikeEnabled=YES, Green Express 1h with Long Chau note must still be rejected [X]");

        // 15C: rejectAllBike = YES -> even Bike 85k REJECTED, Express 18k STILL ACCEPTED
        cfg.rejectAllBike = YES;
        NSString *rBikeAll85 = nil, *rExpAll18 = nil;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bike85kOrd config:cfg outReason:&rBikeAll85] == OrderActionTapRejectX,
                    "When rejectAllBike=YES, Green Bike Plus 85k must be rejected [X]");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expressSmallOrd config:cfg outReason:&rExpAll18] == OrderActionTapAccept,
                    "When rejectAllBike=YES, Express 18k must STILL be accepted");

        // ---------------------------------------------------------------------
        // TEST 16: v5.5.1 Pre-Discount Original Fare (fee.total_fee) vs Post-Discount (fee.total_pay)
        // Must ALWAYS evaluate Bike / Food / Express on original fare before customer voucher,
        // while gracefully falling back when customer applies no voucher or endpoint omits total_fee!
        // ---------------------------------------------------------------------
        cfg.autoAcceptBike    = YES;
        cfg.filterBikeEnabled = YES;
        cfg.rejectAllBike     = NO;
        cfg.minBikePriceVND   = 50000;

        // 16A: Passenger Bike 55k original with 20k voucher -> total_pay=35k, total_fee=55k -> MUST ACCEPT (55k >= 50k)!
        NSDictionary *bikeVoucherJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMY1",
            @"distance": @(8.20),
            @"fee": @{
                @"display": @"35.000đ",
                @"total_fee": @(55000),
                @"total_fee_display": @"55.000đ",
                @"total_pay": @(35000),
                @"total_pay_display": @"35.000đ",
                @"fee_breakdown": @{
                    @"base_fee": @(52000),
                    @"discount": @(10.902813), // Real GSM bogus float in fee_breakdown.discount
                    @"discount_display": @"-20.000đ"
                }
            },
            @"service": @{ @"display_name": @"Green Bike", @"service_type": @"BIKE" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"54 Liễu Giai" },
                @{ @"type": @"DROP OFF", @"short_address": @"458 Minh Khai" }
            ]
        };
        GSMSniffedOrder *bikeVoucherOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bikeVoucherJson sourceTag:@"TestV16A"];
        ASSERT_TRUE(bikeVoucherOrd != nil &&
                    bikeVoucherOrd.originalFareVND == 55000 &&
                    bikeVoucherOrd.totalFeeVND == 55000 &&
                    bikeVoucherOrd.totalPayVND == 35000 &&
                    bikeVoucherOrd.discountVND == 20000,
                    "Bike voucher order must extract originalFareVND=55000, totalPayVND=35000, discountVND=20000 (got orig=%ld pay=%ld disc=%ld)",
                    (long)bikeVoucherOrd.originalFareVND, (long)bikeVoucherOrd.totalPayVND, (long)bikeVoucherOrd.discountVND);
        NSString *rBikeVoucher = nil;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeVoucherOrd config:cfg outReason:&rBikeVoucher] == OrderActionTapAccept,
                    "Bike 55k original (35k after voucher) MUST ACCEPT under minBikePriceVND=50k (reason=%s)",
                    [rBikeVoucher UTF8String]);

        // 16B: Passenger Bike 52k original with 100% voucher (total_pay = 0) -> MUST ACCEPT!
        NSDictionary *bikeFreeVoucherJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMY2",
            @"distance": @(7.50),
            @"fee": @{
                @"total_fee": @(52000),
                @"total_pay": @(0),
                @"total_fee_display": @"52.000đ",
                @"total_pay_display": @"0đ"
            },
            @"service": @{ @"display_name": @"Green Bike", @"service_type": @"BIKE" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"120 Xuân Thủy" },
                @{ @"type": @"DROP OFF", @"short_address": @"15 Chùa Bộc" }
            ]
        };
        GSMSniffedOrder *bikeFreeOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bikeFreeVoucherJson sourceTag:@"TestV16B"];
        ASSERT_TRUE(bikeFreeOrd != nil && bikeFreeOrd.originalFareVND == 52000 && bikeFreeOrd.discountVND == 52000,
                    "Bike 100%% voucher must keep originalFareVND=52000 and discountVND=52000 (got orig=%ld disc=%ld)",
                    (long)bikeFreeOrd.originalFareVND, (long)bikeFreeOrd.discountVND);
        NSString *rBikeFree = nil;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeFreeOrd config:cfg outReason:&rBikeFree] == OrderActionTapAccept,
                    "Bike 52k original (0đ after 100%% voucher) MUST ACCEPT under minBikePriceVND=50k");

        // 16C: Passenger Bike 24k with NO voucher (total_fee == total_pay == 24000) -> MUST REJECT [X] (< 50k), discountVND == 0
        NSDictionary *bikeNoVoucherJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMY3",
            @"distance": @(2.40),
            @"fee": @{
                @"total_fee": @(24000),
                @"total_pay": @(24000),
                @"fee_breakdown": @{ @"base_fee": @(24000), @"discount": @(23.58), @"discount_display": @"-0đ" }
            },
            @"service": @{ @"display_name": @"Green Bike", @"service_type": @"BIKE" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"100 Kim Mã" },
                @{ @"type": @"DROP OFF", @"short_address": @"200 Cầu Giấy" }
            ]
        };
        GSMSniffedOrder *bikeNoVoucherOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bikeNoVoucherJson sourceTag:@"TestV16C"];
        ASSERT_TRUE(bikeNoVoucherOrd != nil && bikeNoVoucherOrd.originalFareVND == 24000 && bikeNoVoucherOrd.discountVND == 0,
                    "Bike without voucher must have originalFareVND=24000 and discountVND=0");
        NSString *rBikeNoVoucher = nil;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeNoVoucherOrd config:cfg outReason:&rBikeNoVoucher] == OrderActionTapRejectX,
                    "Bike 24k without voucher MUST REJECT [X] under minBikePriceVND=50k");

        // 16D: Green Food 28k original (15k after voucher, short 1.2km) -> originalFareVND=28000 -> MUST ACCEPT (>= 25k)!
        NSDictionary *foodVoucherJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMY4",
            @"distance": @(1.20),
            @"fee": @{
                @"total_fee": @(28000),
                @"total_pay": @(15000),
                @"fee_breakdown": @{ @"base_fee": @(28000), @"discount_display": @"-13.000đ" }
            },
            @"service": @{ @"display_name": @"Green Food", @"service_type": @"FOOD-DELIVERY" },
            @"path": @[
                @{ @"type": @"PICK UP", @"name": @"Phở Bò Gia Truyền", @"short_address": @"102 Thái Thịnh", @"address": @"102 Thái Thịnh, Đống Đa, Hà Nội" },
                @{ @"type": @"DROP OFF", @"short_address": @"45 Thái Hà", @"address": @"45 Thái Hà, Đống Đa, Hà Nội" }
            ]
        };
        GSMSniffedOrder *foodVoucherOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:foodVoucherJson sourceTag:@"TestV16D"];
        ASSERT_TRUE(foodVoucherOrd != nil && foodVoucherOrd.originalFareVND == 28000 && foodVoucherOrd.totalPayVND == 15000,
                    "Green Food voucher must extract originalFareVND=28000, totalPayVND=15000");
        FoodFilterEvaluation *evFoodVoucher = [foodEngine evaluateGreenFoodWithFare:foodVoucherOrd.originalFareVND
                                                                        pickupTitle:@"Phở Bò Gia Truyền"
                                                                     pickupSubtitle:@"102 Thái Thịnh"
                                                                       dropoffTitle:@"45 Thái Hà"
                                                                    dropoffSubtitle:@"Đống Đa"
                                                                       sniffedOrder:foodVoucherOrd
                                                                             config:cfg
                                                                         retryCount:1];
        ASSERT_TRUE(evFoodVoucher.decision == FoodFilterDecisionAccept,
                    "Clean Green Food 28k original (15k after voucher) MUST ACCEPT under minFoodPriceVND=25k");

        // 16E: Payload omitting total_fee but containing total_pay=32000 + total_discount=20000 -> reconstruct 52000!
        NSDictionary *reconstructJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBMY5",
            @"distance": @(6.80),
            @"fee_data": @{ @"total_pay": @(32000), @"total_discount": @(20000) },
            @"service": @{ @"display_name": @"Green Bike", @"service_type": @"BIKE" },
            @"path": @[ @{ @"type": @"PICK UP", @"short_address": @"10 Láng Hạ" } ]
        };
        GSMSniffedOrder *reconstructOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:reconstructJson sourceTag:@"TestV16E"];
        ASSERT_TRUE(reconstructOrd != nil && reconstructOrd.originalFareVND == 52000 && reconstructOrd.totalPayVND == 32000,
                    "When total_fee is omitted, must reconstruct originalFareVND = total_pay + total_discount = 52000 (got %ld)",
                    (long)reconstructOrd.originalFareVND);

        // 16F: GroupOrder summing orders[] without fee_data -> sum total_fee (30k+25k=55k), NOT total_pay (20k+15k=35k)
        NSDictionary *groupSumJson = @{
            @"group_data": @{
                @"id": @"01HKCAB44HEK87D5KXJCFGBMY6",
                @"orders": @[
                    @{ @"id": @"01HKCAB44HEK87D5KXJCFGBMY7", @"service": @{ @"display_name": @"Express 2H", @"service_type": @"EXPRESS-SAMEDAY" }, @"fee": @{ @"total_fee": @(30000), @"total_pay": @(20000) } },
                    @{ @"id": @"01HKCAB44HEK87D5KXJCFGBMY8", @"service": @{ @"display_name": @"Express 2H", @"service_type": @"EXPRESS-SAMEDAY" }, @"fee": @{ @"total_fee": @(25000), @"total_pay": @(15000) } }
                ]
            }
        };
        GSMSniffedOrder *groupSumOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:groupSumJson sourceTag:@"TestV16F"];
        ASSERT_TRUE(groupSumOrd != nil && groupSumOrd.originalFareVND == 55000 && groupSumOrd.totalPayVND == 35000,
                    "GroupOrder sub-order sum must compute originalFareVND=55000 and totalPayVND=35000 (got orig=%ld pay=%ld)",
                    (long)groupSumOrd.originalFareVND, (long)groupSumOrd.totalPayVND);

        // ---------------------------------------------------------------------
        // TEST 17: v5.5.1 Express 2H (Shopee) partner_trip_id Extraction & Passive State-Transition Probe
        // ---------------------------------------------------------------------
        __block NSMutableArray<NSString *> *probeEvents = [NSMutableArray array];
        [sniffer setPartnerProbeHandler:^(GSMSniffedOrder *ord) {
            NSString *ev = [NSString stringWithFormat:@"%@|%@|%@|%@|%d",
                            ord.orderId, ord.pickupStatus ?: @"", ord.partnerId ?: @"", ord.partnerTripId ?: @"", ord.hasPartnerTripIdKey ? 1 : 0];
            [probeEvents addObject:ev];
        }];

        NSString *tmpPartnerWal = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_partner_probe.db-wal"];
        // Phase A: Offer / post-accept JSON BEFORE ARRIVED (partner_trip_id key present but empty "")
        NSString *partnerPreArrived = @"{\"group_status\":\"IN_PROCESS\",\"group_data\":{\"id\":\"01HKCAB44HEK87D5KXJCFGBMZ1\"},"
                                      @"\"fee_data\":{\"total_fee\":42000,\"total_pay\":37000,\"total_discount\":5000},"
                                      @"\"orders\":[{\"id\":\"01HKCAB44HEK87D5KXJCFGBMZ2\",\"status\":\"IN_PROCESS\",\"partner_id\":\"shopee\","
                                      @"\"partner_trip_id\":\"\",\"service\":{\"display_name\":\"Express 2H\",\"service_type\":\"EXPRESS-SAMEDAY\"},"
                                      @"\"path\":[{\"type\":\"PICK UP\",\"status\":\"CREATED\",\"short_address\":\"Kho Shopee Cầu Giấy\"}]}]}";
        [partnerPreArrived writeToFile:tmpPartnerWal atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSMutableArray<GSMSniffedOrder *> *pCands1 = [NSMutableArray array];
        [sniffer scanFileTailAtPath:tmpPartnerWal maxAgeSec:60.0 nowEpoch:[[NSDate date] timeIntervalSince1970]
                        targetULIDs:@[@"01HKCAB44HEK87D5KXJCFGBMZ1"] sourceTag:@"CacheWAL" intoCandidates:pCands1];
        [sniffer flushPendingPartnerProbes];

        ASSERT_TRUE(pCands1.count == 1 &&
                    [pCands1.firstObject.partnerId isEqualToString:@"shopee"] &&
                    pCands1.firstObject.hasPartnerTripIdKey == YES &&
                    pCands1.firstObject.partnerTripId.length == 0 &&
                    [pCands1.firstObject.pickupStatus isEqualToString:@"CREATED"],
                    "Pre-ARRIVED Express 2H JSON must detect partnerId='shopee', hasPartnerTripIdKey=YES, empty partnerTripId, pickupStatus='CREATED'");
        ASSERT_TRUE(probeEvents.count == 1 && [probeEvents.firstObject isEqualToString:@"01HKCAB44HEK87D5KXJCFGBMZ1|CREATED|shopee||1"],
                    "Passive partner probe must fire once on CREATED pre-ARRIVED JSON (got %lu: %s)",
                    (unsigned long)probeEvents.count, [probeEvents.firstObject UTF8String]);

        // Mark order handled (simulates driver accepted the order), then append ARRIVED JSON with Shopee code!
        [sniffer markOrderHandled:@"01HKCAB44HEK87D5KXJCFGBMZ1"];
        NSString *partnerArrived = @"   {\"group_status\":\"IN_PROCESS\",\"group_data\":{\"id\":\"01HKCAB44HEK87D5KXJCFGBMZ1\"},"
                                   @"\"fee_data\":{\"total_fee\":42000,\"total_pay\":37000},"
                                   @"\"orders\":[{\"id\":\"01HKCAB44HEK87D5KXJCFGBMZ2\",\"status\":\"IN_PROCESS\",\"partner_id\":\"shopee\","
                                   @"\"partner_trip_id\":\"SPXVN0599887766\",\"service\":{\"display_name\":\"Express 2H\",\"service_type\":\"EXPRESS-SAMEDAY\"},"
                                   @"\"path\":[{\"type\":\"PICK UP\",\"status\":\"ARRIVED\",\"short_address\":\"Kho Shopee Cầu Giấy\"}]}]}";
        NSString *combinedWal = [partnerPreArrived stringByAppendingString:partnerArrived];
        [combinedWal writeToFile:tmpPartnerWal atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSMutableArray<GSMSniffedOrder *> *pCands2 = [NSMutableArray array];
        [sniffer scanFileTailAtPath:tmpPartnerWal maxAgeSec:60.0 nowEpoch:[[NSDate date] timeIntervalSince1970]
                        targetULIDs:@[] sourceTag:@"CacheWAL" intoCandidates:pCands2];
        [sniffer flushPendingPartnerProbes];
        [[NSFileManager defaultManager] removeItemAtPath:tmpPartnerWal error:nil];
        [sniffer setPartnerProbeHandler:nil];

        ASSERT_TRUE(pCands2.count == 0,
                    "Handled Express 2H order must NEVER re-enter active auto-tap candidates after ARRIVED");
        ASSERT_TRUE(probeEvents.count == 2 && [probeEvents[1] isEqualToString:@"01HKCAB44HEK87D5KXJCFGBMZ1|ARRIVED|shopee|SPXVN0599887766|1"],
                    "Passive partner probe MUST still log state transition CREATED->ARRIVED with SPXVN0599887766 even after order is handled (got %lu: %s)",
                    (unsigned long)probeEvents.count, probeEvents.count >= 2 ? [probeEvents[1] UTF8String] : "(none)");

        // ---------------------------------------------------------------------
        // TEST 18: v5.5.2 Regression Guard — Express 2H Shopee Combo (111k) vs rejectAllFood
        // Ensures Express 2H / SameDay / Combo / Shopee is NEVER misclassified as Green Food
        // even with placeholder food_detail:{}, orange box icon, "Quần áo" shop pickup, or "điểm giao" label.
        // ---------------------------------------------------------------------
        cfg.autoAcceptBike    = YES;
        cfg.rejectAllFood     = YES;
        cfg.filterBikeEnabled = YES;
        cfg.rejectAllBike     = YES;
        cfg.minBikePriceVND   = 50000;

        // 18A: Express 2H Shopee Combo 111k GroupOrder with empty placeholder food_detail: {"id":""}
        NSDictionary *shopeeCombo111k = @{
            @"group_data": @{
                @"id": @"01HKCAB44HEK87D5KXJCFGBN01",
                @"distance": @(14.6),
                @"fee_data": @{
                    @"total_fee": @(111000),
                    @"total_pay": @(111000),
                    @"total_discount": @(0)
                },
                @"food_detail": @{ @"id": @"" },
                @"shuttle_path": @[
                    @{ @"type": @"PICK UP", @"name": @"Quần áo thời trang SPX", @"short_address": @"Kho Shopee Cầu Giấy" },
                    @{ @"type": @"DROP OFF", @"short_address": @"4 điểm giao nội thành" }
                ],
                @"orders": @[
                    @{
                        @"id": @"01HKCAB44HEK87D5KXJCFGBN02",
                        @"partner_id": @"shopee",
                        @"partner_trip_id": @"",
                        @"food_detail": @{},
                        @"service": @{ @"display_name": @"Combo 2H", @"service_type": @"EXPRESS-SAMEDAY" },
                        @"path": @[
                            @{ @"type": @"PICK UP", @"short_address": @"Kho Shopee Cầu Giấy", @"address_note": @"Lấy 4 kiện hàng" }
                        ]
                    },
                    @{
                        @"id": @"01HKCAB44HEK87D5KXJCFGBN03",
                        @"partner_id": @"shopee",
                        @"service": @{ @"display_name": @"Express 2H", @"service_type": @"EXPRESS_SAMEDAY" },
                        @"path": @[
                            @{ @"type": @"DROP OFF", @"short_address": @"88 Láng Hạ" }
                        ]
                    }
                ]
            }
        };
        GSMSniffedOrder *combo111Ord = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:shopeeCombo111k sourceTag:@"TestV18A"];
        ASSERT_TRUE(combo111Ord != nil && combo111Ord.isExpressDelivery == YES && combo111Ord.isGreenFood == NO && combo111Ord.isPassengerBike == NO,
                    "Express 2H Shopee Combo 111k with empty food_detail MUST classify as ExpressDelivery (NOT GreenFood, NOT PassengerBike)");
        ASSERT_TRUE(combo111Ord.originalFareVND == 111000,
                    "Express 2H Shopee Combo 111k originalFareVND must be 111000 (got %ld)", (long)combo111Ord.originalFareVND);
        NSString *combo111Reason = nil;
        OrderActionType combo111Act = [scanner evaluateNonFoodActionForSniffedOrder:combo111Ord config:cfg outReason:&combo111Reason];
        ASSERT_TRUE(combo111Act == OrderActionTapAccept,
                    "Express 2H Shopee Combo 111k MUST ACCEPT even when rejectAllFood=YES & rejectBikeEnabled=YES (got action=%ld reason=%s)",
                    (long)combo111Act, [combo111Reason UTF8String]);

        // 18B: OCR Header Classification — Express2H / Combo / Shopee / Trong ngay / with "diem giao" suffix MUST be NonFood=YES, Food=NO
        NSArray<NSString *> *mustBeNonFoodHeaders = @[
            @"express2h",
            @"xanh sm express 2h",
            @"giao hang 2h",
            @"combo 2h",
            @"giao hang trong ngay",
            @"shopee express 2h",
            @"express 2h 1 diem nhan 4 diem giao",
            @"giao hang sieu toc 2 diem giao"
        ];
        for (NSString *hdr in mustBeNonFoodHeaders) {
            BOOL nf = [scanner headerNormMatchesNonFoodService:hdr];
            BOOL fd = [scanner headerNormMatchesFood:hdr];
            ASSERT_TRUE(nf == YES && fd == NO,
                        "Header '%s' MUST match NonFood=YES and Food=NO (got nf=%d fd=%d)", [hdr UTF8String], nf, fd);
        }

        // 18C: Real Green Food headers MUST still match Food=YES, NonFood=NO
        NSArray<NSString *> *mustBeFoodHeaders = @[
            @"green food",
            @"green food ghep",
            @"xanh sm ngon",
            @"giao do an"
        ];
        for (NSString *hdr in mustBeFoodHeaders) {
            BOOL nf = [scanner headerNormMatchesNonFoodService:hdr];
            BOOL fd = [scanner headerNormMatchesFood:hdr];
            ASSERT_TRUE(fd == YES && nf == NO,
                        "Real Food header '%s' MUST match Food=YES and NonFood=NO (got fd=%d nf=%d)", [hdr UTF8String], fd, nf);
        }

        // 18D: In-trip collapsible stop headers without service title MUST NOT match NonFood or Food
        NSArray<NSString *> *inTripStopHeaders = @[
            @"diem giao hang mo rong",
            @"diem nhan hang thu gon",
            @"diem don khach",
            @"express 2h mo rong"
        ];
        for (NSString *hdr in inTripStopHeaders) {
            BOOL nf = [scanner headerNormMatchesNonFoodService:hdr];
            BOOL fd = [scanner headerNormMatchesFood:hdr];
            ASSERT_TRUE(nf == NO && fd == NO,
                        "In-trip stop header '%s' MUST match NonFood=NO and Food=NO (got nf=%d fd=%d)", [hdr UTF8String], nf, fd);
        }

        cfg.rejectAllFood     = NO;
        cfg.filterBikeEnabled = NO;
        cfg.rejectAllBike     = NO;

        // ---------------------------------------------------------------------
        // TEST 19: v5.6.0 AR Guard (>50%) State Machine — Hysteresis, Cold-Start, Tiers & Server Blend
        // ---------------------------------------------------------------------
        cfg.arGuardEnabled      = YES;
        cfg.arEnterPct          = 55;
        cfg.arExitPct           = 60;
        cfg.arCriticalPct       = 52;
        cfg.filterBikeEnabled   = YES;
        cfg.arRecoveryMaxBikeKm = 6.0;

        double arEff = -1.0;
        ARRecoveryTier arTier = ARRecoveryTierNormal;

        // 19A: 0/0 cold start -> Normal
        BOOL arAct = [OrderScanner computeARRecoveryWithAccepted:0 rejected:0 serverARPct:-1.0 serverAgeSec:9999.0
                                               wasRecoveryActive:NO config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(!arAct && arTier == ARRecoveryTierNormal && arEff < 0.0,
                    "0/0 cold start must remain Normal (act=%d tier=%ld eff=%.1f)", arAct, (long)arTier, arEff);

        // 19B: 0/1 (first bad order rejected) -> enters Tier 2 Critical (0% <= 52% & rej > acc)
        arAct = [OrderScanner computeARRecoveryWithAccepted:0 rejected:1 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:NO config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(arAct && arTier == ARRecoveryTierSoftAllClean && fabs(arEff - 0.0) < 0.1,
                    "0/1 must enter Tier 2 Critical Recovery (act=%d tier=%ld eff=%.1f)", arAct, (long)arTier, arEff);

        // 19C: 1/1 (50%) -> stays in Recovery (Tier 2)
        arAct = [OrderScanner computeARRecoveryWithAccepted:1 rejected:1 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:YES config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(arAct && arTier == ARRecoveryTierSoftAllClean && fabs(arEff - 50.0) < 0.1,
                    "1/1 (50%%) must stay in Recovery (act=%d tier=%ld eff=%.1f)", arAct, (long)arTier, arEff);

        // 19D: 2/1 (66.7% >= 60% & acc > rej) -> exits Recovery cleanly
        arAct = [OrderScanner computeARRecoveryWithAccepted:2 rejected:1 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:YES config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(!arAct && arTier == ARRecoveryTierNormal && arEff > 66.0,
                    "2/1 (66.7%%) must exit Recovery back to Normal (act=%d tier=%ld eff=%.1f)", arAct, (long)arTier, arEff);

        // 19E: Hysteresis (55% enter, 60% exit, 52% critical)
        // 11/9 = 55.0% -> enters Tier 1 (SoftBike, since filterBikeEnabled=YES and 55% > 52%)
        arAct = [OrderScanner computeARRecoveryWithAccepted:11 rejected:9 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:NO config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(arAct && arTier == ARRecoveryTierSoftBike && fabs(arEff - 55.0) < 0.1,
                    "11/9 (55%%) with filterBikeEnabled=YES must enter Tier 1 SoftBike (act=%d tier=%ld)", arAct, (long)arTier);

        // 12/9 = 57.1% while already in Recovery -> STAYS in Tier 1 (Hysteresis < 60%)
        arAct = [OrderScanner computeARRecoveryWithAccepted:12 rejected:9 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:YES config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(arAct && arTier == ARRecoveryTierSoftBike,
                    "12/9 (57.1%%) with wasRecoveryActive=YES must STAY in Tier 1 until >=60%% (act=%d tier=%ld)", arAct, (long)arTier);

        // 12/9 = 57.1% while NOT in Recovery -> stays Normal (> 55%)
        arAct = [OrderScanner computeARRecoveryWithAccepted:12 rejected:9 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:NO config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(!arAct && arTier == ARRecoveryTierNormal,
                    "12/9 (57.1%%) with wasRecoveryActive=NO must stay Normal (act=%d tier=%ld)", arAct, (long)arTier);

        // 14/9 = 60.9% -> EXITS Recovery
        arAct = [OrderScanner computeARRecoveryWithAccepted:14 rejected:9 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:YES config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(!arAct && arTier == ARRecoveryTierNormal,
                    "14/9 (60.9%% >= 60%%) must exit Recovery (act=%d tier=%ld)", arAct, (long)arTier);

        // 11/9 = 55.0% when filterBikeEnabled=NO -> jumps straight to Tier 2 SoftAllClean (since Bike is already unfiltered!)
        cfg.filterBikeEnabled = NO;
        arAct = [OrderScanner computeARRecoveryWithAccepted:11 rejected:9 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:NO config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(arAct && arTier == ARRecoveryTierSoftAllClean,
                    "11/9 (55%%) when filterBikeEnabled=NO must enter Tier 2 SoftAllClean (act=%d tier=%ld)", arAct, (long)arTier);
        cfg.filterBikeEnabled = YES;

        // 19F: Server AR protective blend (local 8/4=66.7%, fresh GSM 3.20 server=53.5% -> triggers Tier 1; stale 3600s -> ignored)
        arAct = [OrderScanner computeARRecoveryWithAccepted:8 rejected:4 serverARPct:53.5 serverAgeSec:45.0
                                          wasRecoveryActive:NO config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(arAct && arTier == ARRecoveryTierSoftBike && fabs(arEff - 53.5) < 0.1,
                    "Fresh server AR 53.5%% (< local 66.7%%) must protectively trigger Tier 1 (act=%d tier=%ld eff=%.1f)", arAct, (long)arTier, arEff);
        arAct = [OrderScanner computeARRecoveryWithAccepted:8 rejected:4 serverARPct:53.5 serverAgeSec:3600.0
                                          wasRecoveryActive:NO config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(!arAct && arTier == ARRecoveryTierNormal,
                    "Stale server AR (3600s old) must be ignored (act=%d tier=%ld)", arAct, (long)arTier);

        // 19G: Disabled AR Guard -> never triggers
        cfg.arGuardEnabled = NO;
        arAct = [OrderScanner computeARRecoveryWithAccepted:1 rejected:9 serverARPct:-1.0 serverAgeSec:9999.0
                                          wasRecoveryActive:NO config:cfg outEffectivePct:&arEff outTier:&arTier];
        ASSERT_TRUE(!arAct && arTier == ARRecoveryTierNormal, "Disabled AR Guard must never activate");
        cfg.arGuardEnabled = YES;

        // ---------------------------------------------------------------------
        // TEST 20: v5.6.0 AR Recovery Order Decisions (Tier 1 vs Tier 2 vs Tier 1 Hard Rejects ALWAYS LOCKED!)
        // ---------------------------------------------------------------------
        cfg.autoAcceptBike           = YES;
        cfg.filterBikeEnabled        = YES;
        cfg.rejectAllBike            = NO;
        cfg.minBikePriceVND          = 50000;
        cfg.arRecoveryMaxBikeKm      = 6.0;
        cfg.rejectAllFood            = YES;
        cfg.expressBlockLongChau     = YES;
        cfg.foodBlockMallAndBasement = YES;
        cfg.foodBlockCrowdedChains   = YES;

        NSDictionary *bikeFarCheapJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBP01",
            @"distance": @(12.5),
            @"fee": @{ @"total_fee": @(34000), @"total_pay": @(34000) },
            @"service": @{ @"display_name": @"Green Bike", @"service_type": @"BIKE" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"302 Cầu Giấy" },
                @{ @"type": @"DROP OFF", @"short_address": @"27 Cổ Linh" }
            ]
        };
        GSMSniffedOrder *bikeFarCheapOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bikeFarCheapJson sourceTag:@"TestV20BikeFar"];

        NSDictionary *chainFoodJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBP02",
            @"distance": @(2.0),
            @"fee": @{ @"total_fee": @(30000), @"total_pay": @(30000) },
            @"service": @{ @"display_name": @"Green Food", @"service_type": @"FOOD-DELIVERY" },
            @"path": @[
                @{ @"type": @"PICK UP", @"name": @"Phê La - 45 Lý Thường Kiệt", @"short_address": @"45 Lý Thường Kiệt", @"address": @"45 Lý Thường Kiệt, Hoàn Kiếm, Hà Nội" },
                @{ @"type": @"DROP OFF", @"short_address": @"120 Lê Duẩn", @"address": @"120 Lê Duẩn, Hoàn Kiếm, Hà Nội" }
            ]
        };
        GSMSniffedOrder *chainFoodOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:chainFoodJson sourceTag:@"TestV20Chain"];

        // 20A: Tier 1 SoftBike (54%) -> short Bike (2.6km) ACCEPTED, far Bike (12.5km > 6km) REJECTED, Food REJECTED (rejectAllFood=YES), Express Long Chau REJECTED
        [scanner setActiveARRecoveryTier:ARRecoveryTierSoftBike effectiveARPct:54.0];
        NSString *r20 = nil;
        BOOL ov20 = NO;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeSmallOrd config:cfg outReason:&r20] == OrderActionTapAccept,
                    "Tier 1 AR Recovery MUST accept short Bike 24k (2.6km <= 6.0km) to recover AR (reason=%s)", [r20 UTF8String]);
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeFarCheapOrd config:cfg outReason:&r20] == OrderActionTapRejectX,
                    "Tier 1 AR Recovery MUST still reject far cheap Bike 34k (12.5km > 6.0km) (reason=%s)", [r20 UTF8String]);
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:exp1hLCOrd config:cfg outReason:&r20] == OrderActionTapRejectX,
                    "Tier 1 AR Recovery MUST NEVER override Express Long Chau Hard Reject");
        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:lowShortOrd config:cfg outReason:&r20 outIsARRecoveryOverride:&ov20] == OrderActionTapRejectX,
                    "Tier 1 AR Recovery MUST keep rejectAllFood=YES active (only Tier 2 relaxes clean Food)");

        // 20B: Tier 2 SoftAllClean Critical (51%) -> far Bike ACCEPTED, clean Food ACCEPTED even with rejectAllFood=YES,
        // BUT TTTM Mall, Crowded Chain (Phê La), and Express Long Châu MUST STILL REJECT [X]!
        [scanner setActiveARRecoveryTier:ARRecoveryTierSoftAllClean effectiveARPct:51.0];
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeFarCheapOrd config:cfg outReason:&r20] == OrderActionTapAccept,
                    "Tier 2 Critical AR Recovery MUST accept Bike even > 6km to protect >50%% AR");
        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:lowShortOrd config:cfg outReason:&r20 outIsARRecoveryOverride:&ov20] == OrderActionTapAccept && ov20 == YES,
                    "Tier 2 Critical AR Recovery MUST accept clean Food 15k even when rejectAllFood=YES (ov=%d reason=%s)", ov20, [r20 UTF8String]);
        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:mallOrd config:cfg outReason:&r20 outIsARRecoveryOverride:&ov20] == OrderActionTapRejectX && ov20 == NO,
                    "Tier 2 Critical AR Recovery MUST NEVER override TTTM/Basement Hard Reject (Vincom Bà Triệu)!");
        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:chainFoodOrd config:cfg outReason:&r20 outIsARRecoveryOverride:&ov20] == OrderActionTapRejectX && ov20 == NO,
                    "Tier 2 Critical AR Recovery MUST NEVER override Crowded Chain Hard Reject (Phê La)!");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:exp1hLCOrd config:cfg outReason:&r20] == OrderActionTapRejectX,
                    "Tier 2 Critical AR Recovery MUST NEVER override Express Long Chau Hard Reject!");

        // Reset scanner AR tier cleanly
        [scanner setActiveARRecoveryTier:ARRecoveryTierNormal effectiveARPct:-1.0];
        cfg.rejectAllFood     = NO;
        cfg.filterBikeEnabled = NO;

        // ---------------------------------------------------------------------
        // TEST 21: v5.6.0 GSM 3.20.0 Compatibility — Statistics/DriverIndex AR Sniffer, labelIncentive OCR Guard & AR Pills
        // ---------------------------------------------------------------------
        // 21A: Parse GSM 3.20.0 Statistics.acceptanceRate (0..1 fraction) & DriverIndexInfo (0..100 pct + rank)
        double parsedSrvPct = -1.0;
        NSString *parsedSrvRank = nil;
        NSDictionary *statsJson320 = @{
            @"code": @(0),
            @"data": @{
                @"acceptance_rate": @{ @"value": @(0.585) },
                @"completion_rate": @{ @"value": @(0.96) }
            }
        };
        BOOL okStats320 = [GSMOrderPayloadSniffer parseDriverStatsFromJSONDictionary:statsJson320
                                                                outAcceptanceRatePct:&parsedSrvPct
                                                                             outRank:&parsedSrvRank];
        ASSERT_TRUE(okStats320 && fabs(parsedSrvPct - 58.5) < 0.05,
                    "GSM 3.20 Statistics.acceptance_rate.value=0.585 must parse to 58.5%% (ok=%d pct=%.2f)", okStats320, parsedSrvPct);

        NSDictionary *driverIdxJson320 = @{
            @"data": @{
                @"current_period": @{
                    @"acceptance_rate": @(53.2),
                    @"rank": @"risk",
                    @"percentile_text": @"Top 60%"
                }
            }
        };
        BOOL okIdx320 = [GSMOrderPayloadSniffer parseDriverStatsFromJSONDictionary:driverIdxJson320
                                                              outAcceptanceRatePct:&parsedSrvPct
                                                                           outRank:&parsedSrvRank];
        ASSERT_TRUE(okIdx320 && fabs(parsedSrvPct - 53.2) < 0.05 && [parsedSrvRank isEqualToString:@"risk"],
                    "GSM 3.20 DriverIndexInfo must parse 53.2%% & rank='risk' (ok=%d pct=%.2f rank=%s)",
                    okIdx320, parsedSrvPct, [parsedSrvRank UTF8String]);

        // End-to-end WAL scan firing setDriverStatsProbeHandler:
        __block double walSrvPct = -1.0;
        __block NSString *walSrvRank = @"";
        [sniffer setDriverStatsProbeHandler:^(double acceptanceRatePct, NSString *rankRaw, NSString *sourceTag) {
            walSrvPct  = acceptanceRatePct;
            walSrvRank = rankRaw ?: @"";
        }];
        NSString *tmpStatsWal = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_gsm320_stats.db-wal"];
        NSString *rawStatsWal = @"SQLITE_WAL_HDR{\"data\":{\"current_period\":{\"acceptance_rate\":54.8,\"rank\":\"improve\"}}}TRAILER";
        [rawStatsWal writeToFile:tmpStatsWal atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSMutableArray<GSMSniffedOrder *> *dummyStatsCands = [NSMutableArray array];
        [sniffer scanFileTailAtPath:tmpStatsWal maxAgeSec:60.0 nowEpoch:[[NSDate date] timeIntervalSince1970]
                        targetULIDs:@[] sourceTag:@"CacheWAL" intoCandidates:dummyStatsCands];
        [sniffer flushPendingDriverStatsProbes];
        [[NSFileManager defaultManager] removeItemAtPath:tmpStatsWal error:nil];
        [sniffer setDriverStatsProbeHandler:nil];
        ASSERT_TRUE(fabs(walSrvPct - 54.8) < 0.05 && [walSrvRank isEqualToString:@"improve"],
                    "Passive WAL scan must extract GSM 3.20 acceptance_rate=54.8%% & rank='improve' (got %.2f / %s)",
                    walSrvPct, [walSrvRank UTF8String]);

        // 21B: GSM 3.20.0 PopupNetIncomeView.nib labelIncentive OCR fare guard
        ASSERT_TRUE([scanner extractFareVNDFromString:@"+50.000đ"] == 0 &&
                    [scanner extractFareVNDFromString:@"-15.000đ"] == 0 &&
                    [scanner extractFareVNDFromString:@"Thưởng nhiệm vụ 50.000đ"] == 0 &&
                    [scanner extractFareVNDFromString:@"Thưởng +25.000đ"] == 0 &&
                    [scanner extractFareVNDFromString:@"Voucher giảm 20.000đ"] == 0,
                    "GSM 3.20 labelIncentive / bonus / discount strings MUST NOT be extracted as order fare");
        ASSERT_TRUE([scanner extractFareVNDFromString:@"35.000đ"] == 35000 &&
                    [scanner extractFareVNDFromString:@"111.000đ"] == 111000 &&
                    [scanner extractFareVNDFromString:@"24000đ"] == 24000,
                    "Real order fare strings must still extract cleanly");

        // 21C: Render both new AR Recovery HUD pills at 184x32px @2x
        CGImageRef imgARSoft = [StealthStatusPillHUD createPillBitmapWithText:@"CỨU AR 54%"
                                                                    isCompact:YES
                                                                        bgRed:0.18 bgGreen:0.12 bgBlue:0.02 bgAlpha:0.92
                                                                    borderRed:1.00 borderGreen:0.76 borderBlue:0.08
                                                                       dotRed:1.00 dotGreen:0.82 dotBlue:0.12
                                                                        scale:2.0];
        ASSERT_TRUE(imgARSoft != NULL && CGImageGetWidth(imgARSoft) == 184 && CGImageGetHeight(imgARSoft) == 32,
                    "AR Recovery Tier 1 'CỨU AR 54%%' pill must render cleanly at 184x32px");
        if (imgARSoft) CGImageRelease(imgARSoft);

        CGImageRef imgARCrit = [StealthStatusPillHUD createPillBitmapWithText:@"AR 51% GẤP"
                                                                    isCompact:YES
                                                                        bgRed:0.28 bgGreen:0.06 bgBlue:0.05 bgAlpha:0.93
                                                                    borderRed:1.00 borderGreen:0.34 borderBlue:0.22
                                                                       dotRed:1.00 dotGreen:0.38 dotBlue:0.25
                                                                        scale:2.0];
        ASSERT_TRUE(imgARCrit != NULL && CGImageGetWidth(imgARCrit) == 184 && CGImageGetHeight(imgARCrit) == 32,
                    "AR Recovery Tier 2 'AR 51%% GẤP' pill must render cleanly at 184x32px");
        if (imgARCrit) CGImageRelease(imgARCrit);

        // ---------------------------------------------------------------------
        // TEST 22: v5.6.1 Express Closer-Dropoff Filter (deliveryDistKm < pickupDistKm)
        // Verifies JSON extraction (estimate_distance_arrival, pickup_distance, group_distance),
        // exemption fare, GroupOrder protection, AR Guard soft-override, Bike isolation & OCR km/m parser.
        // ---------------------------------------------------------------------
        cfg.autoAcceptBike             = YES;
        cfg.filterBikeEnabled          = NO;
        cfg.expressRejectCloserDropoff = YES;
        cfg.expressCloserExemptFareVND = 50000;
        cfg.expressCloserApplyToGroup  = NO;
        [scanner setActiveARRecoveryTier:ARRecoveryTierNormal effectiveARPct:-1.0];

        // 22A: Express Siêu tốc approach 2.8km > delivery 1.4km, fare 18k -> REJECT [X]
        NSDictionary *expCloserJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBQ01",
            @"distance": @(1.4),
            @"trip_data": @{ @"estimate_distance_arrival": @(2.8) },
            @"fee": @{ @"total_fee": @(18000), @"total_pay": @(18000) },
            @"service": @{ @"display_name": @"Siêu tốc", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"120 Xuân Thủy" },
                @{ @"type": @"DROP OFF", @"short_address": @"45 Dịch Vọng" }
            ]
        };
        GSMSniffedOrder *expCloserOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:expCloserJson sourceTag:@"TestV22A"];
        ASSERT_TRUE(expCloserOrd != nil && fabs(expCloserOrd.pickupDistanceKm - 2.8) < 0.01 && fabs(expCloserOrd.serverDistanceKm - 1.4) < 0.01,
                    "Must parse pickupDistanceKm=2.8 and serverDistanceKm=1.4 (got p=%.2f d=%.2f)",
                    expCloserOrd.pickupDistanceKm, expCloserOrd.serverDistanceKm);
        NSString *r22 = nil;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expCloserOrd config:cfg outReason:&r22] == OrderActionTapRejectX,
                    "Express with delivery 1.4km < pickup 2.8km (18k) MUST REJECT [X] (reason=%s)", [r22 UTF8String]);

        // 22B: Express approach 800m (meters -> 0.8km) < delivery 2.5km -> ACCEPT
        NSDictionary *expGoodDistJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBQ02",
            @"distance": @(2.5),
            @"pickup_distance": @(800),
            @"fee": @{ @"total_fee": @(22000), @"total_pay": @(22000) },
            @"service": @{ @"display_name": @"Siêu tốc", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[ @{ @"type": @"PICK UP", @"short_address": @"10 Thái Hà" } ]
        };
        GSMSniffedOrder *expGoodDistOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:expGoodDistJson sourceTag:@"TestV22B"];
        ASSERT_TRUE(expGoodDistOrd != nil && fabs(expGoodDistOrd.pickupDistanceKm - 0.8) < 0.01,
                    "Meter value pickup_distance=800 must auto-normalize to 0.80km (got %.3f)", expGoodDistOrd.pickupDistanceKm);
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expGoodDistOrd config:cfg outReason:&r22] == OrderActionTapAccept,
                    "Express with delivery 2.5km >= pickup 0.8km MUST ACCEPT");

        // 22C: Equal distance (1.5km vs 1.5km) -> ACCEPT (strictly '<' only!)
        NSDictionary *expEqualDistJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBQ03",
            @"distance": @(1.5),
            @"trip_data": @{ @"estimate_distance_arrival": @(1.5) },
            @"fee": @{ @"total_fee": @(18000), @"total_pay": @(18000) },
            @"service": @{ @"display_name": @"Giao Hàng", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[ @{ @"type": @"PICK UP", @"short_address": @"20 Kim Mã" } ]
        };
        GSMSniffedOrder *expEqualOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:expEqualDistJson sourceTag:@"TestV22C"];
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expEqualOrd config:cfg outReason:&r22] == OrderActionTapAccept,
                    "Express with delivery 1.5km == pickup 1.5km MUST ACCEPT");

        // 22D: Passenger Bike with delivery 1.1km < pickup 3.2km -> MUST NOT be affected by Express rule!
        NSDictionary *bikeCloserJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBQ04",
            @"distance": @(1.1),
            @"trip_data": @{ @"estimate_distance_arrival": @(3.2) },
            @"fee": @{ @"total_fee": @(16000), @"total_pay": @(16000) },
            @"service": @{ @"display_name": @"Green Bike", @"service_type": @"BIKE" },
            @"path": @[ @{ @"type": @"PICK UP", @"short_address": @"50 Chùa Bộc" } ]
        };
        GSMSniffedOrder *bikeCloserOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bikeCloserJson sourceTag:@"TestV22D"];
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeCloserOrd config:cfg outReason:&r22] == OrderActionTapAccept,
                    "Passenger Bike MUST NOT be rejected by Express closer-dropoff rule");

        // 22E: High-fare Express (62k >= 50k exempt) -> ACCEPT; with exempt=0 -> REJECT [X]
        NSDictionary *expHighFareCloserJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCFGBQ05",
            @"distance": @(1.4),
            @"trip_data": @{ @"estimate_distance_arrival": @(2.8) },
            @"fee": @{ @"total_fee": @(62000), @"total_pay": @(62000) },
            @"service": @{ @"display_name": @"Siêu tốc", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[ @{ @"type": @"PICK UP", @"short_address": @"88 Láng Hạ" } ]
        };
        GSMSniffedOrder *expHighFareOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:expHighFareCloserJson sourceTag:@"TestV22E"];
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expHighFareOrd config:cfg outReason:&r22] == OrderActionTapAccept,
                    "Express 62k (>= 50k exemption) MUST ACCEPT even when delivery < pickup");
        cfg.expressCloserExemptFareVND = 0;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expHighFareOrd config:cfg outReason:&r22] == OrderActionTapRejectX,
                    "When expressCloserExemptFareVND=0, even 62k Express with delivery < pickup MUST REJECT [X]");
        cfg.expressCloserExemptFareVND = 50000;

        // 22F: Under AR Guard Recovery -> Soft-Reject Express (18k, 1.4km < 2.8km) overrides to ACCEPT to save >50% AR!
        [scanner setActiveARRecoveryTier:ARRecoveryTierSoftBike effectiveARPct:54.0];
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expCloserOrd config:cfg outReason:&r22] == OrderActionTapAccept,
                    "During AR Guard Recovery, Express closer-dropoff Soft-Reject MUST relax to ACCEPT (reason=%s)", [r22 UTF8String]);
        [scanner setActiveARRecoveryTier:ARRecoveryTierNormal effectiveARPct:-1.0];

        // 22G: Express 2H GroupOrder using group_data.group_distance & group_data.trip_data.estimate_distance_arrival
        NSDictionary *expGroupCloserJson = @{
            @"group_data": @{
                @"id": @"01HKCAB44HEK87D5KXJCFGBQ06",
                @"group_distance": @(1.8),
                @"trip_data": @{ @"estimate_distance_arrival": @(2.9) },
                @"fee_data": @{ @"total_fee": @(35000), @"total_pay": @(35000) },
                @"orders": @[
                    @{ @"id": @"01HKCAB44HEK87D5KXJCFGBQ07", @"service": @{ @"display_name": @"Express 2H", @"service_type": @"EXPRESS-SAMEDAY" } }
                ]
            }
        };
        GSMSniffedOrder *expGroupCloserOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:expGroupCloserJson sourceTag:@"TestV22G"];
        ASSERT_TRUE(expGroupCloserOrd != nil && fabs(expGroupCloserOrd.serverDistanceKm - 1.8) < 0.01 && fabs(expGroupCloserOrd.pickupDistanceKm - 2.9) < 0.01,
                    "GroupOrder must parse group_distance=1.8 and group_data.trip_data.estimate_distance_arrival=2.9 (got d=%.2f p=%.2f)",
                    expGroupCloserOrd.serverDistanceKm, expGroupCloserOrd.pickupDistanceKm);
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expGroupCloserOrd config:cfg outReason:&r22] == OrderActionTapAccept,
                    "With expressCloserApplyToGroup=NO, Express 2H GroupOrder must stay protected (ACCEPT)");
        cfg.expressCloserApplyToGroup = YES;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expGroupCloserOrd config:cfg outReason:&r22] == OrderActionTapRejectX,
                    "With expressCloserApplyToGroup=YES, Express 2H GroupOrder with 1.8km < 2.9km MUST REJECT [X]");
        cfg.expressCloserApplyToGroup = NO;

        // 22H: OCR km & meter distance parser
        ASSERT_TRUE(fabs([scanner extractDistanceKmFromString:@"2.8 km"] - 2.8) < 0.01 &&
                    fabs([scanner extractDistanceKmFromString:@"1,4km"] - 1.4) < 0.01 &&
                    fabs([scanner extractDistanceKmFromString:@"Cách 850 m"] - 0.85) < 0.01 &&
                    fabs([scanner extractDistanceKmFromString:@"1 điểm giao • 750 m"] - 0.75) < 0.01 &&
                    [scanner extractDistanceKmFromString:@"Diện tích 50 m2"] == 0.0,
                    "extractDistanceKmFromString must parse km and m accurately and ignore m2");

        // ---------------------------------------------------------------------
        // TEST 23: v5.6.2 True 00:00 Vietnam (+07:00) Midnight Auto-Reset
        // Verifies local VN timezone (fixing root daemon UTC drift), independence from arGuardEnabled,
        // same-day idempotency, legacy empty arTrackingDateYMD fallback, and arAutoResetDaily=NO opt-out.
        // ---------------------------------------------------------------------
        NSTimeZone *vnTZ  = [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
        NSTimeZone *utcTZ = [NSTimeZone timeZoneForSecondsFromGMT:0];
        // 2026-12-03 23:59:55 +07:00 == 2026-12-03 16:59:55 UTC
        // 2026-12-04 00:00:05 +07:00 == 2026-12-03 17:00:05 UTC (UTC still says Dec 03, VN is Dec 04!)
        NSCalendar *gregCal = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
        gregCal.timeZone = vnTZ;
        NSDateComponents *dcBefore = [[NSDateComponents alloc] init];
        dcBefore.year = 2026; dcBefore.month = 12; dcBefore.day = 3;
        dcBefore.hour = 23;   dcBefore.minute = 59; dcBefore.second = 55;
        double tBeforeMid = [[gregCal dateFromComponents:dcBefore] timeIntervalSince1970];
        double tAfterMid  = tBeforeMid + 10.0; // 2026-12-04 00:00:05 +07:00

        NSString *ymdVNBefore  = LocalCalendarDateYMDForEpoch(tBeforeMid, vnTZ);
        NSString *ymdVNAfter   = LocalCalendarDateYMDForEpoch(tAfterMid,  vnTZ);
        NSString *ymdUTCAfter  = LocalCalendarDateYMDForEpoch(tAfterMid,  utcTZ);
        ASSERT_TRUE([ymdVNBefore isEqualToString:@"2026-12-03"] &&
                    [ymdVNAfter isEqualToString:@"2026-12-04"] &&
                    [ymdUTCAfter isEqualToString:@"2026-12-03"],
                    "VN +07:00 must roll 2026-12-03 -> 2026-12-04 at 00:00 VN while UTC is still 2026-12-03 (got vn=%s/%s utc=%s)",
                    [ymdVNBefore UTF8String], [ymdVNAfter UTF8String], [ymdUTCAfter UTF8String]);

        // 23A & 23B: Same day stays intact; crossing 00:00 VN resets to 0/0 even with arGuardEnabled=NO!
        RuntimeDaemonState *stMid = [[RuntimeDaemonState alloc] init];
        stMid.statAcceptedCount     = 14;
        stMid.statRejectedCount     = 6;
        stMid.arRecoveryActive      = YES;
        stMid.arRecoveryTier        = ARRecoveryTierSoftBike;
        stMid.arEffectivePct        = 70.0;
        stMid.arServerPct           = 68.5;
        stMid.arServerSyncEpoch     = tBeforeMid;
        stMid.arServerRank          = @"good";
        stMid.arTrackingDateYMD     = @"2026-12-03";
        stMid.arUnlockNotifiedToday = YES;

        cfg.arGuardEnabled   = NO;
        cfg.arAutoResetDaily = YES;
        NSString *midSum = nil;
        ASSERT_TRUE(!ApplyDailyMidnightResetToState(stMid, cfg, tBeforeMid, vnTZ, &midSum) &&
                    stMid.statAcceptedCount == 14 && stMid.statRejectedCount == 6,
                    "23:59:55 VN same-day must NOT reset counters");

        BOOL didMidReset = ApplyDailyMidnightResetToState(stMid, cfg, tAfterMid, vnTZ, &midSum);
        ASSERT_TRUE(didMidReset &&
                    stMid.statAcceptedCount == 0 &&
                    stMid.statRejectedCount == 0 &&
                    stMid.arRecoveryActive == NO &&
                    stMid.arRecoveryTier == ARRecoveryTierNormal &&
                    stMid.arEffectivePct < 0.0 &&
                    stMid.arServerPct < 0.0 &&
                    stMid.arUnlockNotifiedToday == NO &&
                    [stMid.arTrackingDateYMD isEqualToString:@"2026-12-04"] &&
                    [midSum containsString:@"2026-12-03"] &&
                    [midSum containsString:@"14 / Hủy 6"],
                    "00:00:05 VN MUST reset to 0/0 even when arGuardEnabled=NO and produce prev-day summary (did=%d sum=%s)",
                    didMidReset, [midSum UTF8String]);

        // 23C: Idempotent 5 seconds later on same new day
        ASSERT_TRUE(!ApplyDailyMidnightResetToState(stMid, cfg, tAfterMid + 5.0, vnTZ, &midSum),
                    "Repeated check at 00:00:10 VN must NOT double-reset");

        // 23D: Legacy state with empty arTrackingDateYMD + yesterday workerHeartbeatEpoch resets cleanly
        RuntimeDaemonState *stLegacy = [[RuntimeDaemonState alloc] init];
        stLegacy.statAcceptedCount    = 9;
        stLegacy.statRejectedCount    = 4;
        stLegacy.arTrackingDateYMD    = @"";
        stLegacy.workerHeartbeatEpoch = tBeforeMid;
        BOOL didLegacyReset = ApplyDailyMidnightResetToState(stLegacy, cfg, tAfterMid, vnTZ, &midSum);
        ASSERT_TRUE(didLegacyReset && stLegacy.statAcceptedCount == 0 && stLegacy.statRejectedCount == 0 &&
                    [stLegacy.arTrackingDateYMD isEqualToString:@"2026-12-04"],
                    "Legacy state with empty arTrackingDateYMD and yesterday heartbeat MUST reset at 00:00 VN");

        // 23E: arAutoResetDaily=NO keeps counters intact across midnight
        RuntimeDaemonState *stOptOut = [[RuntimeDaemonState alloc] init];
        stOptOut.statAcceptedCount = 12;
        stOptOut.statRejectedCount = 5;
        stOptOut.arTrackingDateYMD = @"2026-12-03";
        cfg.arAutoResetDaily = NO;
        ASSERT_TRUE(!ApplyDailyMidnightResetToState(stOptOut, cfg, tAfterMid, vnTZ, &midSum) &&
                    stOptOut.statAcceptedCount == 12 && stOptOut.statRejectedCount == 5,
                    "When arAutoResetDaily=NO, crossing midnight MUST preserve counters");
        cfg.arAutoResetDaily = YES;
        cfg.arGuardEnabled   = YES;

        // ---------------------------------------------------------------------
        // TEST 24: v5.6.2 50% Cliff Guard (arHardFloor50Protect) — Prevents Xanh SM Auto-Accept Re-Lock
        // ---------------------------------------------------------------------
        cfg.arGuardEnabled             = YES;
        cfg.arHardFloor50Protect       = YES;
        cfg.autoAcceptBike             = YES;
        cfg.filterBikeEnabled          = YES;
        cfg.rejectAllBike              = NO;
        cfg.minBikePriceVND            = 50000;
        cfg.arRecoveryMaxBikeKm        = 6.0;
        cfg.rejectAllFood              = YES;
        cfg.expressBlockLongChau       = YES;
        cfg.expressRejectCloserDropoff = YES;
        cfg.expressCloserExemptFareVND = 50000;
        cfg.foodBlockMallAndBasement   = YES;
        cfg.foodBlockCrowdedChains     = YES;

        // 24A: Exact boundary math for nextAR = acc / (acc + rej + 1) < 50%
        double nxtAR = 0.0;
        ASSERT_TRUE([OrderScanner wouldRejectBreach50FloorWithAccepted:0  rejected:0  config:cfg outNextAR:&nxtAR] == YES && fabs(nxtAR - 0.0) < 0.1,
                    "0/0 next reject = 0.0%% MUST breach 50%% floor");
        ASSERT_TRUE([OrderScanner wouldRejectBreach50FloorWithAccepted:1  rejected:0  config:cfg outNextAR:&nxtAR] == NO  && fabs(nxtAR - 50.0) < 0.1,
                    "1/0 next reject = 50.0%% must NOT breach 50%% floor");
        ASSERT_TRUE([OrderScanner wouldRejectBreach50FloorWithAccepted:1  rejected:1  config:cfg outNextAR:&nxtAR] == YES && fabs(nxtAR - 33.33) < 0.1,
                    "1/1 next reject = 33.3%% MUST breach 50%% floor");
        ASSERT_TRUE([OrderScanner wouldRejectBreach50FloorWithAccepted:3  rejected:2  config:cfg outNextAR:&nxtAR] == NO  && fabs(nxtAR - 50.0) < 0.1,
                    "3/2 next reject = 50.0%% must NOT breach 50%% floor");
        ASSERT_TRUE([OrderScanner wouldRejectBreach50FloorWithAccepted:3  rejected:3  config:cfg outNextAR:&nxtAR] == YES && fabs(nxtAR - 42.86) < 0.1,
                    "3/3 next reject = 42.9%% MUST breach 50%% floor");
        ASSERT_TRUE([OrderScanner wouldRejectBreach50FloorWithAccepted:10 rejected:9  config:cfg outNextAR:&nxtAR] == NO  && fabs(nxtAR - 50.0) < 0.1,
                    "10/9 next reject = 50.0%% must NOT breach 50%% floor");
        ASSERT_TRUE([OrderScanner wouldRejectBreach50FloorWithAccepted:10 rejected:10 config:cfg outNextAR:&nxtAR] == YES && fabs(nxtAR - 47.62) < 0.1,
                    "10/10 next reject = 47.6%% MUST breach 50%% floor");
        cfg.arHardFloor50Protect = NO;
        ASSERT_TRUE([OrderScanner wouldRejectBreach50FloorWithAccepted:10 rejected:10 config:cfg outNextAR:&nxtAR] == NO,
                    "Disabled arHardFloor50Protect must return NO even at 10/10");
        cfg.arHardFloor50Protect = YES;

        // 24B: Armed at 10/10 (50.0% cliff edge):
        // - Tier 1 Hard Rejects (Vincom TTTM, Phê La, Express Long Châu) -> HOLD (OrderActionSkipDisabled + cliffHold=YES)
        // - Tier 2 Soft Rejects (Bike 24k, far Bike 34k 12.5km, Express closer-dropoff 18k, Clean Food 15k) -> ACCEPT (arOv=YES, cliffHold=NO)
        [scanner setActiveARRecoveryTier:ARRecoveryTierSoftAllClean effectiveARPct:50.0 accepted:10 rejected:10];
        NSString *r24 = nil;
        BOOL ov24 = NO, hold24 = NO;

        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:mallOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionSkipDisabled &&
                    hold24 == YES && ov24 == NO,
                    "At 10/10 cliff, TTTM Mall MUST HOLD without tapping [X] (hold=%d reason=%s)", hold24, [r24 UTF8String]);
        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:chainFoodOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionSkipDisabled &&
                    hold24 == YES && ov24 == NO,
                    "At 10/10 cliff, Crowded Chain (Phê La) MUST HOLD without tapping [X] (hold=%d reason=%s)", hold24, [r24 UTF8String]);
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:exp1hLCOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionSkipDisabled &&
                    hold24 == YES && ov24 == NO,
                    "At 10/10 cliff, Express Long Chau MUST HOLD without tapping [X] (hold=%d reason=%s)", hold24, [r24 UTF8String]);

        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeSmallOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionTapAccept &&
                    ov24 == YES && hold24 == NO,
                    "At 10/10 cliff, soft-rejected Bike 24k MUST relax to ACCEPT (ov=%d hold=%d reason=%s)", ov24, hold24, [r24 UTF8String]);
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeFarCheapOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionTapAccept &&
                    ov24 == YES && hold24 == NO,
                    "At 10/10 cliff, even far Bike 12.5km MUST relax to ACCEPT to keep AR >= 50%%");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expCloserOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionTapAccept &&
                    ov24 == YES && hold24 == NO,
                    "At 10/10 cliff, Express closer-dropoff Soft Reject MUST relax to ACCEPT");
        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:lowShortOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionTapAccept &&
                    ov24 == YES && hold24 == NO,
                    "At 10/10 cliff, clean Food 15k (even with rejectAllFood=YES) MUST relax to ACCEPT");

        // 24C: Armed at 0/0 fresh day (Normal tier): cliff guard STILL protects first order from opening day at 0/1 (0%)!
        [scanner setActiveARRecoveryTier:ARRecoveryTierNormal effectiveARPct:-1.0 accepted:0 rejected:0];
        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:mallOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionSkipDisabled &&
                    hold24 == YES,
                    "At 0/0 fresh day, TTTM Mall MUST HOLD so bot does not start day at 0/1 (0%%)");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:bikeSmallOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionTapAccept &&
                    ov24 == YES,
                    "At 0/0 fresh day, Bike 24k MUST relax to ACCEPT so day starts at 1/0 (100%%)");

        // 24D: Armed at safe 10/8 (55.6% Normal, next reject = 52.6% >= 50%): normal [X] resumes 100%!
        [scanner setActiveARRecoveryTier:ARRecoveryTierNormal effectiveARPct:55.6 accepted:10 rejected:8];
        ASSERT_TRUE([scanner evaluateGreenFoodSniffedOrder:mallOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionTapRejectX &&
                    hold24 == NO,
                    "At safe 10/8 (next=52.6%%), TTTM Mall MUST reject [X] normally");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:exp1hLCOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionTapRejectX &&
                    hold24 == NO,
                    "At safe 10/8 (next=52.6%%), Express Long Chau MUST reject [X] normally");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:expCloserOrd config:cfg outReason:&r24 outIsARRecoveryOverride:&ov24 outIsAR50CliffHold:&hold24] == OrderActionTapRejectX &&
                    hold24 == NO,
                    "At safe 10/8 (next=52.6%%), Express closer-dropoff MUST reject [X] normally");

        [scanner disarmLiveARCounters];

        // =====================================================================
        // TEST 25: v5.6.3 Dual Express 2H Filters (Normal Customer vs Shopee Seller/Buyer)
        //   + FSCache/CacheWAL Merge Preservation + Hard-Block vs AR Guard + Night Auto-Block
        // =====================================================================
        NSTimeZone *vnTZ25 = [NSTimeZone timeZoneForSecondsFromGMT:(7 * 3600)];
        NSCalendar *cal25 = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
        cal25.timeZone = vnTZ25;
        double (^vnEpoch25)(NSInteger, NSInteger, NSInteger, NSInteger, NSInteger) = ^double(NSInteger yr, NSInteger mo, NSInteger dy, NSInteger hr, NSInteger mn) {
            NSDateComponents *dc = [[NSDateComponents alloc] init];
            dc.year = yr; dc.month = mo; dc.day = dy; dc.hour = hr; dc.minute = mn; dc.second = 0;
            return [[cal25 dateFromComponents:dc] timeIntervalSince1970];
        };

        // 25A: Exact JSON Classification — Shopee seller/buyer vs Normal Express 2H vs Express OnDemand / 1H / 4H
        NSDictionary *exp2HShopee19kJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25A01",
            @"service": @{ @"display_name": @"Green Express 2H", @"service_type": @"EXPRESS-SAMEDAY" },
            @"partner_id": @"db40d73e-1a81-430b-81d0-8d9593ca9109",
            @"fee": @{ @"total_fee": @19000, @"total_pay": @19000 },
            @"distance": @4.2,
            @"pickup_distance": @1.2,
            @"path": @[
                @{ @"type": @"PICK UP",  @"name": @"Shopee seller", @"short_address": @"Kho Quan Ao My Dinh" },
                @{ @"type": @"DROP OFF", @"name": @"Shopee buyer",  @"short_address": @"120 Tran Duy Hung" }
            ]
        };
        NSDictionary *exp2HShopeeByNameOnlyJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25A02",
            @"service": @{ @"display_name": @"Green Express 2H", @"service_type": @"EXPRESS-SAMEDAY" },
            @"fee": @{ @"total_fee": @75000, @"total_pay": @60000, @"total_discount": @15000 },
            @"distance": @6.5,
            @"pickup_distance": @1.5,
            @"path": @[
                @{ @"type": @"PICK UP",  @"name": @"Shopee seller", @"short_address": @"Shop Gia Dung Cau Giay" },
                @{ @"type": @"DROP OFF", @"name": @"Shopee buyer",  @"short_address": @"88 Lang Ha" }
            ]
        };
        NSDictionary *exp2HNormal19kJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25A03",
            @"service": @{ @"display_name": @"Green Express 2H", @"service_type": @"EXPRESS-SAMEDAY" },
            @"fee": @{ @"total_fee": @19000, @"total_pay": @19000 },
            @"distance": @3.8,
            @"pickup_distance": @1.0,
            @"path": @[
                @{ @"type": @"PICK UP",  @"name": @"Nguyen Van An", @"short_address": @"25 Hoang Quoc Viet" },
                @{ @"type": @"DROP OFF", @"name": @"Tran Thi Binh", @"short_address": @"90 Xuan Thuy" }
            ]
        };
        NSDictionary *exp2HNormal40kJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25A04",
            @"service": @{ @"display_name": @"Green Express 2H", @"service_type": @"EXPRESS-SAMEDAY" },
            @"fee": @{ @"total_fee": @40000, @"total_pay": @32000, @"total_discount": @8000 },
            @"distance": @5.0,
            @"pickup_distance": @1.2,
            @"path": @[
                @{ @"type": @"PICK UP",  @"name": @"Le Minh",  @"short_address": @"12 Chua Lang" },
                @{ @"type": @"DROP OFF", @"name": @"Pham Lan", @"short_address": @"55 Nguyen Trai" }
            ]
        };
        NSDictionary *expOnDemand20kJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25A05",
            @"service": @{ @"display_name": @"Siêu tốc", @"service_type": @"EXPRESS-ONDEMAND" },
            @"fee": @{ @"total_fee": @20000, @"total_pay": @20000 },
            @"distance": @3.2,
            @"pickup_distance": @0.9,
            @"path": @[
                @{ @"type": @"PICK UP",  @"name": @"Nguyen Hai", @"short_address": @"15 Thai Ha" },
                @{ @"type": @"DROP OFF", @"name": @"Do Anh",     @"short_address": @"60 Lieu Giai" }
            ]
        };
        NSDictionary *exp1hJson25 = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25A07",
            @"service": @{ @"display_name": @"Green Express 1h", @"service_type": @"EXPRESS-1H" },
            @"fee": @{ @"total_fee": @22000, @"total_pay": @22000 },
            @"distance": @4.0,
            @"pickup_distance": @1.0,
            @"path": @[
                @{ @"type": @"PICK UP",  @"name": @"Shop 1H", @"short_address": @"10 Kim Ma" },
                @{ @"type": @"DROP OFF", @"name": @"Khach 1H", @"short_address": @"30 Doi Can" }
            ]
        };
        NSDictionary *exp4hJson = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25A06",
            @"service": @{ @"display_name": @"Express 4H", @"service_type": @"EXPRESS-4H" },
            @"fee": @{ @"total_fee": @18000, @"total_pay": @18000 },
            @"distance": @4.0,
            @"pickup_distance": @1.0,
            @"path": @[
                @{ @"type": @"PICK UP",  @"name": @"Shop A", @"short_address": @"10 Kim Ma" },
                @{ @"type": @"DROP OFF", @"name": @"Khach B", @"short_address": @"30 Doi Can" }
            ]
        };

        GSMSniffedOrder *shp2H19k  = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp2HShopee19kJson sourceTag:@"FSCache"];
        GSMSniffedOrder *shp2H75k  = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp2HShopeeByNameOnlyJson sourceTag:@"CacheWAL"];
        GSMSniffedOrder *norm2H19k = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp2HNormal19kJson sourceTag:@"CacheWAL"];
        GSMSniffedOrder *norm2H40k = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp2HNormal40kJson sourceTag:@"CacheWAL"];
        GSMSniffedOrder *ondem20k  = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:expOnDemand20kJson sourceTag:@"CacheWAL"];
        GSMSniffedOrder *exp1h25   = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp1hJson25 sourceTag:@"CacheWAL"];
        GSMSniffedOrder *exp4hOrd  = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp4hJson sourceTag:@"CacheWAL"];

        ASSERT_TRUE(shp2H19k.isExpressDelivery && shp2H19k.isExpress2H && shp2H19k.isShopeeExpress2H,
                    "25A: Green Express 2H with Shopee seller/buyer + UUID must set isExpress2H=YES & isShopeeExpress2H=YES");
        ASSERT_TRUE(shp2H75k.isExpressDelivery && shp2H75k.isExpress2H && shp2H75k.isShopeeExpress2H && shp2H75k.originalFareVND == 75000,
                    "25A: Green Express 2H with Shopee seller/buyer (even without partner_id) must set isShopeeExpress2H=YES & originalFare=75000");
        ASSERT_TRUE(norm2H19k.isExpressDelivery && norm2H19k.isExpress2H && !norm2H19k.isShopeeExpress2H,
                    "25A: Normal customer Green Express 2H must set isExpress2H=YES & isShopeeExpress2H=NO");
        ASSERT_TRUE(ondem20k.isExpressDelivery && !ondem20k.isExpress2H && !ondem20k.isShopeeExpress2H,
                    "25A: EXPRESS-ONDEMAND Sieu toc must NEVER set isExpress2H=YES");
        ASSERT_TRUE(exp1h25.isExpressDelivery && !exp1h25.isExpress2H && !exp4hOrd.isExpress2H,
                    "25A: Express 1H and Express 4H must NEVER set isExpress2H=YES");

        // 25B: FSCache -> CacheWAL merge preserves Shopee metadata when 1s-later CacheWAL omits partner_id & stop names!
        GSMOrderPayloadSniffer *sniffer25 = [GSMOrderPayloadSniffer sharedSniffer];
        [sniffer25 cacheParsedOrder:shp2H19k];
        NSDictionary *partialWalSameId = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25A01",
            @"service": @{ @"display_name": @"Green Express 2H", @"service_type": @"EXPRESS-SAMEDAY" },
            @"fee": @{ @"total_fee": @19000, @"total_pay": @19000 },
            @"distance": @4.2,
            @"pickup_distance": @1.2
        };
        GSMSniffedOrder *walMerged = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:partialWalSameId sourceTag:@"CacheWAL"];
        ASSERT_TRUE(!walMerged.isShopeeExpress2H && walMerged.partnerId.length == 0,
                    "25B: Raw partial CacheWAL frame lacks partnerId and Shopee seller/buyer before cache merge");
        [sniffer25 cacheParsedOrder:walMerged];
        ASSERT_TRUE(walMerged.isExpress2H && walMerged.isShopeeExpress2H &&
                    [walMerged.partnerId isEqualToString:kKnownShopeePartnerUUID] &&
                    [walMerged.pickupName isEqualToString:@"Shopee seller"],
                    "25B: cacheParsedOrder MUST merge & preserve Shopee seller/buyer + partnerId UUID from earlier FSCache frame");

        // 25C: Independent Toggle — Block 100% Shopee 2H ONLY; Normal Express 2H & Sieu toc stay untouched!
        FilterConfig *cfg25 = [[FilterConfig alloc] init];
        cfg25.autoAcceptBike = YES;
        cfg25.arGuardEnabled = YES;
        cfg25.arHardFloor50Protect = YES;
        cfg25.filterExpress2HNormalEnabled = NO;
        cfg25.filterExpress2HShopeeEnabled = YES;
        cfg25.rejectAllExpress2HShopee = YES;
        [scanner setActiveARRecoveryTier:ARRecoveryTierNormal effectiveARPct:75.0 accepted:15 rejected:5];

        NSString *r25 = nil; BOOL ov25 = NO; BOOL hold25 = NO;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H19k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapRejectX && !ov25 && !hold25,
                    "25C: Shopee 2H 19k MUST be rejected when rejectAllExpress2HShopee=YES");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H75k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapRejectX,
                    "25C: Even high-fare Shopee 2H 75k MUST be rejected when rejectAllExpress2HShopee=YES");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:norm2H19k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25C: Normal customer Express 2H 19k MUST still ACCEPT when only Shopee 2H filter is ON");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:ondem20k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25C: Personal Express Sieu toc 20k MUST still ACCEPT");

        // 25D: Independent Toggle — Filter Normal Express 2H >= 35k ONLY; Shopee 2H stays untouched!
        cfg25.filterExpress2HShopeeEnabled = NO;
        cfg25.rejectAllExpress2HShopee = NO;
        cfg25.filterExpress2HNormalEnabled = YES;
        cfg25.rejectAllExpress2HNormal = NO;
        cfg25.minExpress2HNormalPriceVND = 35000;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:norm2H19k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapRejectX,
                    "25D: Normal Express 2H 19k (< 35k) MUST reject");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:norm2H40k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25D: Normal Express 2H 40k original fare (32k post-voucher >= 35k) MUST ACCEPT");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H19k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25D: Shopee 2H 19k MUST still ACCEPT when only Normal Express 2H filter is ON");

        // 25E: Both Enabled Simultaneously with Different Thresholds (Normal >= 30k, Shopee >= 50k)
        cfg25.minExpress2HNormalPriceVND = 30000;
        cfg25.filterExpress2HShopeeEnabled = YES;
        cfg25.rejectAllExpress2HShopee = NO;
        cfg25.minExpress2HShopeePriceVND = 50000;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:norm2H40k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25E: Normal 2H 40k >= 30k MUST ACCEPT");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H19k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapRejectX,
                    "25E: Shopee 2H 19k < 50k MUST reject");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H75k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25E: Shopee 2H 75k original fare >= 50k MUST ACCEPT");

        // 25F: Hard-Block 100% NEVER auto-accepts during AR Recovery (53%) and HOLDS on 50% Cliff!
        cfg25.rejectAllExpress2HShopee = YES;
        [scanner setActiveARRecoveryTier:ARRecoveryTierSoftBike effectiveARPct:53.0 accepted:16 rejected:14];
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H19k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapRejectX && !ov25 && !hold25,
                    "25F: Hard-block 100%% Shopee 2H MUST still REJECT during safe AR Recovery (53%% -> next 51.6%% >= 50%%)");
        [scanner setActiveARRecoveryTier:ARRecoveryTierSoftAllClean effectiveARPct:50.0 accepted:10 rejected:10];
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H19k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionSkipDisabled && hold25 == YES && ov25 == NO,
                    "25F: At 10/10 50%% cliff, Hard-block 100%% Shopee 2H MUST HOLD without tapping [X] or auto-accepting");

        // 25G: Daytime Price Filter DOES relax to ACCEPT on AR Recovery / 50% Cliff to protect AR > 50%
        cfg25.rejectAllExpress2HShopee = NO;
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H19k config:cfg25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept && ov25 == YES && hold25 == NO,
                    "25G: Daytime price-threshold Shopee 2H 19k MUST relax to ACCEPT at 10/10 cliff to protect AR >= 50%%");

        // 25H: Overnight Night Auto-Block Window (20:00 -> 08:00 VN) for Shopee 2H ONLY!
        [scanner setActiveARRecoveryTier:ARRecoveryTierNormal effectiveARPct:80.0 accepted:16 rejected:4];
        cfg25.filterExpress2HShopeeEnabled = YES;
        cfg25.rejectAllExpress2HShopee = NO;
        cfg25.minExpress2HShopeePriceVND = 50000;
        cfg25.express2HShopeeNightAutoBlock = YES;
        cfg25.express2HShopeeNightStartMin = 1200; // 20:00
        cfg25.express2HShopeeNightEndMin   = 480;  // 08:00
        double t1959 = vnEpoch25(2026, 12, 12, 19, 59);
        double t2000 = vnEpoch25(2026, 12, 12, 20, 0);
        double t0230 = vnEpoch25(2026, 12, 13, 2, 30);
        double t0759 = vnEpoch25(2026, 12, 13, 7, 59);
        double t0800 = vnEpoch25(2026, 12, 13, 8, 0);
        ASSERT_TRUE(![scanner isNightShopee2HBlockActiveAtEpoch:t1959 config:cfg25 tzOverride:vnTZ25], "25H: 19:59 VN must be outside 20:00->08:00 night block");
        ASSERT_TRUE([scanner isNightShopee2HBlockActiveAtEpoch:t2000 config:cfg25 tzOverride:vnTZ25],  "25H: 20:00 VN must enter night block");
        ASSERT_TRUE([scanner isNightShopee2HBlockActiveAtEpoch:t0230 config:cfg25 tzOverride:vnTZ25],  "25H: 02:30 VN (after midnight) must remain inside overnight block");
        ASSERT_TRUE([scanner isNightShopee2HBlockActiveAtEpoch:t0759 config:cfg25 tzOverride:vnTZ25],  "25H: 07:59 VN must remain inside night block");
        ASSERT_TRUE(![scanner isNightShopee2HBlockActiveAtEpoch:t0800 config:cfg25 tzOverride:vnTZ25], "25H: 08:00 VN must exit night block back to daytime fare filter");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H75k config:cfg25 nowEpoch:t1959 tzOverride:vnTZ25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25H: At 19:59 VN, Shopee 2H 75k (>= 50k) MUST ACCEPT");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H75k config:cfg25 nowEpoch:t2000 tzOverride:vnTZ25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapRejectX,
                    "25H: At 20:00 VN, Shopee 2H 75k MUST hard-block [X] automatically");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:norm2H40k config:cfg25 nowEpoch:t2000 tzOverride:vnTZ25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25H: At 20:00 VN, Normal Express 2H 40k MUST NOT be blocked by Shopee night window!");
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:shp2H75k config:cfg25 nowEpoch:t0800 tzOverride:vnTZ25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapAccept,
                    "25H: At 08:00 VN, Shopee 2H 75k MUST return to daytime price filter -> ACCEPT");

        // 25I: OCR Header Word Boundaries & Tier 1 Long Chau Precedence on High-Fare Express 2H
        ASSERT_TRUE([scanner headerNormIndicatesExpress2H:@"green express 2h"], "25I: 'green express 2h' -> YES");
        ASSERT_TRUE([scanner headerNormIndicatesExpress2H:@"combo 2h"],         "25I: 'combo 2h' -> YES");
        ASSERT_TRUE([scanner headerNormIndicatesExpress2H:@"express sameday"],  "25I: 'express sameday' -> YES");
        ASSERT_TRUE([scanner headerNormIndicatesExpress2H:@"giao trong ngay"],  "25I: 'giao trong ngay' -> YES");
        ASSERT_TRUE(![scanner headerNormIndicatesExpress2H:@"green express 1h"], "25I: 'green express 1h' -> NO");
        ASSERT_TRUE(![scanner headerNormIndicatesExpress2H:@"express 4h"],       "25I: 'express 4h' -> NO");
        ASSERT_TRUE(![scanner headerNormIndicatesExpress2H:@"sieu toc 12h trua"], "25I: '12h' must NEVER false-match 2h");
        ASSERT_TRUE(![scanner headerNormIndicatesExpress2H:@"green food"],       "25I: 'green food' -> NO");
        NSDictionary *exp2HLongChau90k = @{
            @"id": @"01HKCAB44HEK87D5KXJCF25J01",
            @"service": @{ @"display_name": @"Green Express 2H", @"service_type": @"EXPRESS-SAMEDAY" },
            @"fee": @{ @"total_fee": @90000, @"total_pay": @90000 },
            @"path": @[
                @{ @"type": @"PICK UP", @"name": @"Nguyen C", @"address_note": @"TX đến Nhà Thuốc Long Châu lấy hộp thuốc" },
                @{ @"type": @"DROP OFF", @"name": @"Tran D", @"short_address": @"45 Nguyen Chi Thanh" }
            ]
        };
        GSMSniffedOrder *lc2HOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp2HLongChau90k sourceTag:@"CacheWAL"];
        ASSERT_TRUE([scanner evaluateNonFoodActionForSniffedOrder:lc2HOrd config:cfg25 nowEpoch:t1959 tzOverride:vnTZ25 outReason:&r25 outIsARRecoveryOverride:&ov25 outIsAR50CliffHold:&hold25] == OrderActionTapRejectX &&
                    [NormalizeVNText(r25) containsString:@"long chau"],
                    "25I: Tier 1 Long Chau MUST still override high-fare 90k Express 2H");

        [scanner disarmLiveARCounters];

        // =====================================================================
        // TEST 26: v5.6.4 TelegramLogRelay Rate-Limit Guard, Batch Chunking & HTML Order Card
        // =====================================================================
        NSString *escHtml = [TelegramLogRelay escapeHTML:@"A < B & C > D"];
        ASSERT_TRUE([escHtml isEqualToString:@"A &lt; B &amp; C &gt; D"],
                    "26A: escapeHTML must escape <, >, & safely");

        NSDictionary *tgRec = @{
            @"timeStr": @"19:04:09",
            @"action": @"REJECT",
            @"source": @"SNIPE",
            @"service": @"Green Express 2H [Shopee]",
            @"orderId": @"01HKCAB44HEK87D5KXJCF25A01",
            @"origFare": @48000,
            @"payFare": @33000,
            @"discount": @15000,
            @"pickupKm": @1.2,
            @"deliveryKm": @4.2,
            @"pickupName": @"Shopee seller",
            @"pickupAddr": @"Kho Quần Áo Mỹ Đình",
            @"dropoffName": @"Shopee buyer",
            @"dropoffAddr": @"120 Trần Duy Hưng",
            @"partnerId": @"db40d73e-1a81-430b-81d0-8d9593ca9109",
            @"reason": @"Giờ tối chặn 100% Shopee 2H -> BẤM [X]"
        };
        NSString *cardHtml = [TelegramLogRelay formatOrderCardHTMLFromRecord:tgRec];
        ASSERT_TRUE([cardHtml containsString:@"48.000đ"] &&
                    [cardHtml containsString:@"33.000đ"] &&
                    [cardHtml containsString:@"15.000đ"] &&
                    [cardHtml containsString:@"Shopee seller"] &&
                    [cardHtml containsString:@"Shopee buyer"] &&
                    [cardHtml containsString:@"db40d73e-1a81-430b-81d0-8d9593ca9109"],
                    "26B: Telegram Order Card HTML must render original fare, voucher discount, Shopee seller/buyer & partner UUID");

        // Batch chunk splitting must NEVER exceed maxChunkChars (safe below 4096 Telegram limit)
        NSMutableArray<NSString *> *manyLines = [NSMutableArray array];
        for (int i = 0; i < 60; i++) {
            [manyLines addObject:[NSString stringWithFormat:@"[19:04:%02d] [LOG] Dòng thử nghiệm số %d <tag> & kiểm tra chia mảnh an toàn cho Telegram Bot API 1234567890", i, i]];
        }
        NSArray<NSString *> *chunks26 = [TelegramLogRelay buildBatchedPreHTMLChunksFromLines:manyLines maxChunkChars:1200];
        ASSERT_TRUE(chunks26.count >= 4, "26C: 60 long lines must split into >= 4 chunks at maxChunkChars=1200 (got %lu)", (unsigned long)chunks26.count);
        BOOL allChunksSafe = YES;
        for (NSString *ck in chunks26) {
            if (ck.length > 1200 || ![ck hasPrefix:@"<pre>"] || ![ck hasSuffix:@"</pre>"]) {
                allChunksSafe = NO;
            }
        }
        ASSERT_TRUE(allChunksSafe, "26C: Every batched HTML chunk must wrap in <pre>...</pre> and stay <= maxChunkChars");

        // Rate-limit pacing >= 3.5s (<= 17 msg/min) + HTTP 429 retry_after parsing
        double w1 = [TelegramLogRelay computeNextDelayWithLastSendEpoch:100.0 nowEpoch:101.0 retryAfterSec:0.0];
        double w2 = [TelegramLogRelay computeNextDelayWithLastSendEpoch:100.0 nowEpoch:104.0 retryAfterSec:0.0];
        double w3 = [TelegramLogRelay computeNextDelayWithLastSendEpoch:100.0 nowEpoch:104.0 retryAfterSec:12.0];
        ASSERT_TRUE(fabs(w1 - 2.5) < 0.05 && w2 == 0.0 && fabs(w3 - 13.0) < 0.05,
                    "26D: Telegram pacing must enforce >=3.5s spacing and retry_after+1.0s on HTTP 429 (got %.2f, %.2f, %.2f)", w1, w2, w3);
        NSData *ra429 = [@"{\"ok\":false,\"error_code\":429,\"parameters\":{\"retry_after\":19}}" dataUsingEncoding:NSUTF8StringEncoding];
        ASSERT_TRUE(fabs([TelegramLogRelay parseRetryAfterFromResponseData:ra429] - 19.0) < 0.01,
                    "26D: parseRetryAfterFromResponseData must extract retry_after=19 from Telegram 429 JSON");

        NSString *dirtyOCR = @"© Gân Men Barber Shop Ngö 279 Trân Cung Co Nhue 1 Ward, Phuròng Nghia Dô, Thänh Phö Hà Nöi, Viët Nam";
        NSString *cleanOCR = [TelegramLogRelay cleanOCRAddressText:dirtyOCR];
        ASSERT_TRUE(![cleanOCR hasPrefix:@"©"] &&
                    [cleanOCR containsString:@"Ngõ 279"] &&
                    [cleanOCR containsString:@"Phường Nghĩa Đô"] &&
                    [cleanOCR containsString:@"Thành Phố Hà Nội"] &&
                    [cleanOCR containsString:@"Việt Nam"],
                    "26E: cleanOCRAddressText must strip leading ©/• icon noise and repair Vision en-US Vietnamese misreads (got: %s)", cleanOCR.UTF8String);

        // =====================================================================
        // TEST 27: GiaGocLive v1.0 (iPhone 6s Ultra-Lite) Status Pill & 3s Fare Popup Rendering + Geometry
        // =====================================================================
        CGSize s6s = CGSizeMake(375.0, 667.0);
        CGRect pillRect27 = [FarePopupOverlayHUD pillLogicalFrameForScreenSize:s6s];
        ASSERT_TRUE(pillRect27.origin.x >= 210.0 && CGRectGetMaxX(pillRect27) <= 310.0 && CGRectGetMaxY(pillRect27) <= 20.0,
                    "27A: GiaGoc status pill must sit cleanly inside iPhone 6s/8 empty status bar slot");

        CGRect popTop = [FarePopupOverlayHUD popupLogicalFrameForPosition:0 screenSize:s6s];
        CGRect popMid = [FarePopupOverlayHUD popupLogicalFrameForPosition:1 screenSize:s6s];
        CGRect popBot = [FarePopupOverlayHUD popupLogicalFrameForPosition:2 screenSize:s6s];
        CGPoint closePt6s  = CGPointMake(339.0, 52.0);
        CGPoint acceptPt6s = CGPointMake(187.0, 640.0);
        ASSERT_TRUE(!CGRectContainsPoint(popTop, closePt6s) && !CGRectContainsPoint(popTop, acceptPt6s) &&
                    !CGRectContainsPoint(popMid, closePt6s) && !CGRectContainsPoint(popMid, acceptPt6s) &&
                    !CGRectContainsPoint(popBot, closePt6s) && !CGRectContainsPoint(popBot, acceptPt6s),
                    "27B: All 3 GiaGoc popup positions (Top/Mid/Bottom) must NEVER overlap [X] (339,52) or Accept (187,640)");

        CGImageRef ggPillImg = [FarePopupOverlayHUD createStatusPillBitmapWithText:@"SOI • 12" dotRed:0.16 dotGreen:0.88 dotBlue:0.58 scale:2.0];
        ASSERT_TRUE(ggPillImg != NULL && CGImageGetWidth(ggPillImg) == 184 && CGImageGetHeight(ggPillImg) == 33,
                    "27C: GiaGoc @2x status pill bitmap must render cleanly at 184x33px (~24KB)");
        if (ggPillImg) CGImageRelease(ggPillImg);

        CGImageRef ggPopImg = [FarePopupOverlayHUD createFarePopupBitmapWithOrigFare:48000
                                                                             payFare:33000
                                                                            discount:15000
                                                                        serviceTitle:@"Green Express 2H [SHOPEE]"
                                                                           routeMeta:@"Đón 1.2km → Giao 4.2km"
                                                                          detailLine:@"Shopee seller → Shopee buyer"
                                                                          isShopee2H:YES
                                                                              isFood:NO
                                                                               scale:2.0];
        ASSERT_TRUE(ggPopImg != NULL && CGImageGetWidth(ggPopImg) == 686 && CGImageGetHeight(ggPopImg) == 196,
                    "27D: GiaGoc @2x 1-shot Original Fare popup bitmap must render cleanly at 686x196px (~525KB)");
        if (ggPopImg) CGImageRelease(ggPopImg);

        // 27E: Compact Auto-Accepted ("Tự động nhận chuyến") array-wrapped payload using ONLY "total_fee" anchor (no fee_breakdown/service_type)
        GSMOrderPayloadSniffer *ggSniff = [[GSMOrderPayloadSniffer alloc] init];
        NSString *wal27Path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_giagoc_v11_autoaccept.wal"];
        NSString *highULID = @"01JZ999999AAABBBCCCDDD27E1";
        NSString *lowULID  = @"01JZ888888AAABBBCCCDDD27E2";
        NSString *wal27Body = [NSString stringWithFormat:
            @"RANDOM_WAL_HEADER\x01\x02{\"code\":0,\"data\":[{\"id\":\"%@\",\"status\":\"IN_PROCESS\",\"fee\":{\"total_fee\":54000,\"total_pay\":39000},\"path\":[{\"type\":\"PICK UP\",\"name\":\"Quan Pho Ha Noi\"},{\"type\":\"DROP OFF\",\"name\":\"Khach Hang A\"}]}]}TAIL_PAD"
            @"{\"id\":\"%@\",\"status\":\"ASSIGNED\",\"fee\":{\"total_fee\":72000,\"total_pay\":60000},\"path\":[{\"type\":\"PICK UP\",\"name\":\"Shopee seller\"},{\"type\":\"DROP OFF\",\"name\":\"Shopee buyer\"}]}",
            highULID, lowULID];
        [wal27Body writeToFile:wal27Path atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSMutableArray<GSMSniffedOrder *> *cands27A = [NSMutableArray array];
        [ggSniff scanFileTailAtPath:wal27Path
                          maxAgeSec:60.0
                           nowEpoch:[[NSDate date] timeIntervalSince1970]
                        targetULIDs:@[]
                          sourceTag:@"CacheWAL"
                     intoCandidates:cands27A];
        BOOL foundHigh27 = NO, foundLow27 = NO;
        for (GSMSniffedOrder *o in cands27A) {
            if ([o.orderId isEqualToString:highULID] && o.originalFareVND == 54000 && o.totalPayVND == 39000) foundHigh27 = YES;
            if ([o.orderId isEqualToString:lowULID] && o.originalFareVND == 72000 && o.totalPayVND == 60000) foundLow27 = YES;
        }
        ASSERT_TRUE(foundHigh27 && foundLow27,
                    "27E: Compact total_fee Auto-Accept array-wrapped payload (IN_PROCESS & ASSIGNED) MUST both extract cleanly from WAL");

        // 27F: Marking higher-ULID Order A handled MUST leave lower-ULID Auto-Accept Order B unhandled (never shadowed!)
        [ggSniff markOrderHandled:highULID];
        ASSERT_TRUE([ggSniff isOrderIdHandled:highULID] && ![ggSniff isOrderIdHandled:lowULID],
                    "27F: Handling higher-ULID order MUST NOT mark or shadow lower-ULID re-dispatched/auto-accepted order");
        [[NSFileManager defaultManager] removeItemAtPath:wal27Path error:nil];

        // 27G: GSM 3.21.1 MDModels auto_accept=true + shuttle_path_info fallback parsing
        NSDictionary *gsm321Payload = @{
            @"id": @"01JZZZZZZZAAABBBCCCDDD27G1",
            @"auto_accept": @YES,
            @"service": @{ @"service_type": @"BIKE", @"display_name": @"Green Bike" },
            @"fee": @{ @"total_fee": @31000, @"total_pay": @31000 },
            @"shuttle_path_info": @[
                @{ @"type": @"PICK UP", @"name": @"Quan A", @"short_address": @"279 Tran Cung" },
                @{ @"type": @"DROP OFF", @"name": @"Khach B", @"short_address": @"36 Le Duc Tho" }
            ]
        };
        GSMSniffedOrder *ord321 = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:gsm321Payload sourceTag:@"CacheWAL"];
        ASSERT_TRUE(ord321 != nil && ord321.isAutoAccept && ord321.originalFareVND == 31000 &&
                    [ord321.pickupShortAddress isEqualToString:@"279 Tran Cung"] &&
                    [ord321.dropoffShortAddress isEqualToString:@"36 Le Duc Tho"],
                    "27G: GSM 3.21.1 auto_accept=true & shuttle_path_info must parse cleanly");

        // =====================================================================
        // TEST 28: v5.6.8 Customer Phone Telemetry & VN Normalization + Standalone Pass 1D WAL Extraction
        // =====================================================================
        BOOL maskFlag = NO;
        ASSERT_TRUE([[GSMOrderPayloadSniffer normalizeVNPhoneNumber:@"+84 912-345-678" outIsMasked:&maskFlag] isEqualToString:@"0912345678"] && !maskFlag,
                    "28A-1: +84 912-345-678 must normalize to 0912345678");
        ASSERT_TRUE([[GSMOrderPayloadSniffer normalizeVNPhoneNumber:@"84345678901" outIsMasked:&maskFlag] isEqualToString:@"0345678901"] && !maskFlag,
                    "28A-2: 84345678901 must normalize to 0345678901");
        ASSERT_TRUE([[GSMOrderPayloadSniffer normalizeVNPhoneNumber:@"(024) 3812-3456" outIsMasked:&maskFlag] isEqualToString:@"02438123456"] && !maskFlag,
                    "28A-3: (024) 3812-3456 must normalize to 02438123456");
        ASSERT_TRUE([[GSMOrderPayloadSniffer normalizeVNPhoneNumber:@"091***678" outIsMasked:&maskFlag] isEqualToString:@""] && maskFlag,
                    "28A-4: Masked phone 091***678 must flag outIsMasked=YES and return empty string");
        ASSERT_TRUE([[GSMOrderPayloadSniffer normalizeVNPhoneNumber:@"1767000000000" outIsMasked:&maskFlag] isEqualToString:@""] && !maskFlag,
                    "28A-5: Epoch millisecond timestamp must NOT be mistaken for a phone number");

        NSDictionary *bikePhoneDict = @{
            @"id": @"01KZZZZZZZAAABBBCCCDDD28B1",
            @"status": @"IN_PROCESS",
            @"service": @{ @"service_type": @"BIKE", @"display_name": @"Green Bike" },
            @"fee": @{ @"total_fee": @42000, @"total_pay": @42000 },
            @"driver": @{ @"name": @"Tai Xe Tris", @"phone_number": @"+84900111222" },
            @"customer": @{ @"name": @"Anh Minh", @"customer_phone_number": @"+84987654321" },
            @"path": @[
                @{ @"type": @"PICK UP", @"name": @"279 Tran Cung", @"status": @"PICKING_UP" },
                @{ @"type": @"DROP OFF", @"name": @"36 Le Duc Tho", @"phone": @"091***999" }
            ]
        };
        GSMSniffedOrder *phoneOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:bikePhoneDict sourceTag:@"FSCache"];
        ASSERT_TRUE(phoneOrd != nil && phoneOrd.phoneProbeEvent != nil &&
                    [phoneOrd.phoneProbeEvent.primaryNormalizedPhone isEqualToString:@"0987654321"] &&
                    phoneOrd.phoneProbeEvent.phoneKeyNames.count >= 3,
                    "28B: Customer phone (0987654321) must beat driver phone and masked dropoff phone");

        // 28C: Standalone dial code + 9-digit sibling phoneNumber + standalone Pass 1D WAL extraction without fee/service keys
        GSMOrderPayloadSniffer *phoneSniff = [[GSMOrderPayloadSniffer alloc] init];
        NSMutableArray<GSMPhoneProbeEvent *> *capturedPhones = [NSMutableArray array];
        [phoneSniff setPhoneProbeHandler:^(GSMPhoneProbeEvent *event) {
            if (event) [capturedPhones addObject:event];
        }];
        NSString *wal28Path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_phone_pass1d_v568.wal"];
        NSString *wal28Body = @"BINARY_HDR\x01\x02{\"code\":0,\"data\":{\"order_id\":\"01KZZZZZZZAAABBBCCCDDD28C1\",\"status\":\"PICKING_UP\",\"customer_name\":\"Chi Lan\",\"phone_number_code\":\"+84\",\"customerPhoneNumber\":\"911223344\"}}TAIL_PAD";
        [wal28Body writeToFile:wal28Path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSMutableArray<GSMSniffedOrder *> *unusedCands = [NSMutableArray array];
        [phoneSniff scanFileTailAtPath:wal28Path
                             maxAgeSec:60.0
                              nowEpoch:[[NSDate date] timeIntervalSince1970]
                           targetULIDs:@[]
                             sourceTag:@"FSCache"
                        intoCandidates:unusedCands];
        [phoneSniff flushPendingPhoneProbes];
        [[NSFileManager defaultManager] removeItemAtPath:wal28Path error:nil];
        ASSERT_TRUE(capturedPhones.count == 1 &&
                    [capturedPhones.firstObject.primaryNormalizedPhone isEqualToString:@"0911223344"] &&
                    [capturedPhones.firstObject.orderId isEqualToString:@"01KZZZZZZZAAABBBCCCDDD28C1"] &&
                    [capturedPhones.firstObject.customerName isEqualToString:@"Chi Lan"],
                    "28C: Pass 1D must extract standalone phone JSON + sibling +84 9-digit normalization cleanly");

        // 28D: TelegramLogRelay HTML entity & UTF-16 emoji safe truncation guard (must NEVER split &amp; / &lt; / emoji surrogate)
        NSMutableString *longEntityLine = [NSMutableString stringWithCapacity:400];
        for (int k = 0; k < 55; k++) {
            [longEntityLine appendString:@"A&B<🚗>"];
        }
        NSArray<NSString *> *safeChunks = [TelegramLogRelay buildBatchedPreHTMLChunksFromLines:@[longEntityLine] maxChunkChars:256];
        NSString *c0 = safeChunks.firstObject ?: @"";
        ASSERT_TRUE(safeChunks.count == 1 && c0.length <= 256 && [c0 hasPrefix:@"<pre>"] && [c0 hasSuffix:@"...</pre>"] &&
                    ![c0 containsString:@"&am..."] && ![c0 containsString:@"&a..."] && ![c0 containsString:@"&l..."],
                    "28D: TelegramLogRelay must safely truncate long lines without breaking HTML entities or UTF-16 emojis");

        // 28E: Clickable Telegram phone contact card & Order Card customerPhone (plain text outside <code>/<pre> for iOS tap-to-call)
        NSString *phoneCard = [TelegramLogRelay formatPhoneContactCardHTMLWithPhone:@"0987654321"
                                                                          actorName:@"Anh Minh"
                                                                       serviceTitle:@"Green Bike"
                                                                            orderId:@"01KZZZZZZZAAABBBCCCDDD28B1"
                                                                          sourceTag:@"FSCache"
                                                                          statusStr:@"IN_PROCESS/PICKING_UP"
                                                                            timeStr:@"12:31:05"];
        ASSERT_TRUE([phoneCard containsString:@"☎️ 0987654321"] &&
                    ![phoneCard containsString:@"<code>0987654321</code>"] &&
                    ![phoneCard containsString:@"<pre>"],
                    "28E-1: Telegram phone contact card must render plain tappable phone outside code/pre tags");
        NSString *ordWithPhone = [TelegramLogRelay formatOrderCardHTMLFromRecord:@{
            @"action": @"ACCEPT",
            @"service": @"Green Bike",
            @"origFare": @42000,
            @"customerPhone": @"0912345678",
            @"orderId": @"01KZZZZZZZAAABBBCCCDDD28B1"
        }];
        ASSERT_TRUE([ordWithPhone containsString:@"📞 SĐT khách: 0912345678"] &&
                    ![ordWithPhone containsString:@"<code>0912345678</code>"],
                    "28E-2: Order Card must embed plain tappable customerPhone when available");

        // =====================================================================
        // TEST 29: v5.6.11 Anti-Ping-Pong AR-SYNC, Stale CacheDB Guard, Sorted partner_trip_id & % OCR Clean
        // =====================================================================
        GSMOrderPayloadSniffer *arSniff = [[GSMOrderPayloadSniffer alloc] init];
        NSMutableArray<NSNumber *> *emittedARs = [NSMutableArray array];
        [arSniff setDriverStatsProbeHandler:^(double acceptanceRatePct, NSString *rankRaw, NSString *sourceTag) {
            (void)rankRaw; (void)sourceTag;
            [emittedARs addObject:@(acceptanceRatePct)];
        }];
        NSString *wal29Path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_ar_pingpong_v5611.wal"];
        NSString *db29Path  = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_ar_stale_v5611.db"];
        // WAL buffer has BOTH older 80.0% and newer 100.0% -> must emit ONLY 100.0% once, never ping-pong 80<->100!
        NSString *wal29Body = @"HDR\x01{\"data\":{\"current_period\":{\"acceptance_rate\":80.0,\"rank\":\"good\"}}}MID\x01{\"data\":{\"current_period\":{\"acceptance_rate\":100.0,\"rank\":\"excellent\"}}}END";
        NSString *db29Body  = @"HDR\x01{\"data\":{\"current_period\":{\"acceptance_rate\":80.0,\"rank\":\"good\"}}}END";
        [wal29Body writeToFile:wal29Path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [db29Body  writeToFile:db29Path  atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSMutableArray<GSMSniffedOrder *> *cands29 = [NSMutableArray array];
        double now29 = [[NSDate date] timeIntervalSince1970];
        [arSniff scanFileTailAtPath:wal29Path maxAgeSec:60.0 nowEpoch:now29 targetULIDs:@[] sourceTag:@"CacheWAL" intoCandidates:cands29];
        [arSniff flushPendingDriverStatsProbes];
        // Re-scan same WAL after size change + scan stale CacheDB 80.0% -> must emit ZERO new events!
        [[wal29Body stringByAppendingString:@"PAD"] writeToFile:wal29Path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [arSniff scanFileTailAtPath:wal29Path maxAgeSec:60.0 nowEpoch:now29 + 1.0 targetULIDs:@[] sourceTag:@"CacheWAL" intoCandidates:cands29];
        [arSniff scanFileTailAtPath:db29Path  maxAgeSec:60.0 nowEpoch:now29 + 1.0 targetULIDs:@[] sourceTag:@"CacheDB"  intoCandidates:cands29];
        [arSniff flushPendingDriverStatsProbes];
        [[NSFileManager defaultManager] removeItemAtPath:wal29Path error:nil];
        [[NSFileManager defaultManager] removeItemAtPath:db29Path  error:nil];
        ASSERT_TRUE(emittedARs.count == 1 && fabs([emittedARs.firstObject doubleValue] - 100.0) < 0.01,
                    "29A/B: Multi-entry WAL must emit ONLY newest AR (100.0%%) once and ignore stale CacheDB 80.0%% (count=%lu)",
                    (unsigned long)emittedARs.count);

        // 29C: Permuted partner_trip_id arrays across sub-orders must sort deterministically
        NSDictionary *permA = @{
            @"id": @"01KZZZZZZZAAABBBCCCDDD29C1",
            @"service": @{ @"service_type": @"EXPRESS-SAMEDAY", @"display_name": @"Green Express 2H" },
            @"fee": @{ @"total_fee": @50000, @"total_pay": @50000 },
            @"orders": @[
                @{ @"id": @"01KZZZZZZZAAABBBCCCDDD29C2", @"partner_trip_id": @"VN_Z_222" },
                @{ @"id": @"01KZZZZZZZAAABBBCCCDDD29C3", @"partner_trip_id": @"VN_A_111" }
            ]
        };
        NSDictionary *permB = @{
            @"id": @"01KZZZZZZZAAABBBCCCDDD29C1",
            @"service": @{ @"service_type": @"EXPRESS-SAMEDAY", @"display_name": @"Green Express 2H" },
            @"fee": @{ @"total_fee": @50000, @"total_pay": @50000 },
            @"orders": @[
                @{ @"id": @"01KZZZZZZZAAABBBCCCDDD29C3", @"partner_trip_id": @"VN_A_111" },
                @{ @"id": @"01KZZZZZZZAAABBBCCCDDD29C2", @"partner_trip_id": @"VN_Z_222" }
            ]
        };
        GSMSniffedOrder *ordPermA = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:permA sourceTag:@"FSCache"];
        GSMSniffedOrder *ordPermB = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:permB sourceTag:@"FSCache"];
        ASSERT_TRUE(ordPermA && ordPermB &&
                    [ordPermA.partnerTripId isEqualToString:@"VN_A_111, VN_Z_222"] &&
                    [ordPermA.partnerTripId isEqualToString:ordPermB.partnerTripId],
                    "29C: Permuted partner_trip_id lists must sort identically to prevent log repeats");

        // 29D: Leading '%' OCR icon noise must be stripped cleanly
        ASSERT_TRUE([[TelegramLogRelay cleanOCRAddressText:@"% Green Express Instant"] isEqualToString:@"Green Express Instant"],
                    "29D: cleanOCRAddressText must strip leading '%% ' OCR icon noise");

        // =====================================================================
        // TEST 30: v5.6.12 MDStorage Prefs Customer Scope (Ignore Driver Own phoneNumber)
        // =====================================================================
        NSDictionary *mockDriverPrefs = @{
            @"phoneNumber": @"0911111111",                 // LocalPreferences.phoneNumber (driver own login phone -> MUST IGNORE!)
            @"driver_phone": @"+84922222222",              // Driver phone -> MUST IGNORE!
            @"user_profile": @{ @"phone_number": @"0933333333" },
            @"order_id": @"01KZZZZZZZAAABBBCCCDDD30A1",
            @"customer_name": @"Nguyen Van Khach",
            @"customer_phone_number": @"+84987654321"      // MDStorage persisted customer key -> MUST CAPTURE!
        };
        NSDictionary *scopedPrefs = [GSMOrderPayloadSniffer extractCustomerScopedPreferencesFromDictionary:mockDriverPrefs];
        ASSERT_TRUE(scopedPrefs[@"phoneNumber"] == nil &&
                    scopedPrefs[@"driver_phone"] == nil &&
                    scopedPrefs[@"user_profile"] == nil &&
                    [scopedPrefs[@"customer_phone_number"] isEqualToString:@"+84987654321"],
                    "30A: extractCustomerScopedPreferencesFromDictionary must exclude driver login phoneNumber and keep customer_phone_number");

        GSMPhoneProbeEvent *prefPhoneEv = [GSMOrderPayloadSniffer extractPhoneProbeFromJSONDictionary:scopedPrefs sourceTag:@"Prefs"];
        ASSERT_TRUE(prefPhoneEv != nil &&
                    [prefPhoneEv.primaryNormalizedPhone isEqualToString:@"0987654321"] &&
                    [prefPhoneEv.orderId isEqualToString:@"01KZZZZZZZAAABBBCCCDDD30A1"] &&
                    [prefPhoneEv.sniffSourceTag isEqualToString:@"Prefs"],
                    "30B: Prefs phone probe must extract normalized customer phone 0987654321 and never driver phone (got '%s')",
                    [prefPhoneEv.primaryNormalizedPhone ?: @"" UTF8String]);

        // 30C: Driver-only Prefs (no customer keys) must yield empty scope & zero phone probe
        NSDictionary *driverOnlyPrefs = @{ @"phoneNumber": @"0911111111", @"login_phone": @"0944444444" };
        NSDictionary *emptyScoped = [GSMOrderPayloadSniffer extractCustomerScopedPreferencesFromDictionary:driverOnlyPrefs];
        ASSERT_TRUE(emptyScoped.count == 0,
                    "30C: Driver-only Prefs must produce empty scoped dict (got %lu keys)", (unsigned long)emptyScoped.count);

        // 30D: Order Card HTML must strip leading '%' OCR noise on service & reason fields
        NSString *pctCard = [TelegramLogRelay formatOrderCardHTMLFromRecord:@{
            @"action": @"ACCEPT",
            @"service": @"% Green Express Instant",
            @"origFare": @57000,
            @"reason": @"% Green Express Instant (57000đ) -> NHẬN CHUYẾN"
        }];
        ASSERT_TRUE([pctCard containsString:@"<b>Green Express Instant</b>"] &&
                    ![pctCard containsString:@"% Green Express"],
                    "30D: formatOrderCardHTMLFromRecord must strip leading '%% ' from service & reason");

        // 30E: Raw binary plist/SQLite buffer containing customer_phone_number must emit RawBin phone probe
        GSMOrderPayloadSniffer *binSniff = [[GSMOrderPayloadSniffer alloc] init];
        NSMutableArray<NSString *> *binPhones = [NSMutableArray array];
        [binSniff setPhoneProbeHandler:^(GSMPhoneProbeEvent *ev) {
            if (ev.primaryNormalizedPhone.length > 0) [binPhones addObject:ev.primaryNormalizedPhone];
        }];
        NSString *binPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_rawbin_phone_v5613.plist"];
        NSString *binPayload = @"bplist00\x01\x02" @"customer_phone_number\x5c\x0b+84976543210\x03\x01\x02padding_padding_padding_padding_padding_padding_padding";
        [binPayload writeToFile:binPath atomically:YES encoding:NSISOLatin1StringEncoding error:nil];
        NSMutableArray<GSMSniffedOrder *> *binCands = [NSMutableArray array];
        [binSniff scanFileTailAtPath:binPath maxAgeSec:60.0 nowEpoch:[[NSDate date] timeIntervalSince1970] targetULIDs:@[] sourceTag:@"PrefsDir" intoCandidates:binCands];
        [binSniff flushPendingPhoneProbes];
        [[NSFileManager defaultManager] removeItemAtPath:binPath error:nil];
        ASSERT_TRUE(binPhones.count == 1 && [binPhones.firstObject isEqualToString:@"0976543210"],
                    "30E: Raw binary customer_phone_number must normalize to 0976543210 (got %lu: %s)",
                    (unsigned long)binPhones.count, [binPhones.firstObject ?: @"" UTF8String]);

        // =====================================================================
        // TEST 31: v5.6.14 Driver ONLINE Self-Phone Exclusion & Express Dual Sender/Receiver Card
        // =====================================================================
        GSMOrderPayloadSniffer *drvGuardSniff = [[GSMOrderPayloadSniffer alloc] init];
        NSMutableArray<GSMPhoneProbeEvent *> *drvGuardEvs = [NSMutableArray array];
        [drvGuardSniff setPhoneProbeHandler:^(GSMPhoneProbeEvent *ev) {
            if (ev) [drvGuardEvs addObject:ev];
        }];

        // 31A: Driver profile st=ONLINE JSON (real CacheWAL shape: data.phone_number + phone_number_code, no orderId) -> MUST DROP!
        NSString *wal31Path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"test_driver_online_v5614.wal"];
        NSString *wal31Body = @"HDR\x01\x02{\"data\":{\"status\":\"ONLINE\",\"phone_number\":\"0898836336\",\"phone_number_code\":\"+84\"}}MID\x01\x02"
                              @"{\"data\":{\"id\":\"01KZZZZZZZAAABBBCCCDDD31B1\",\"status\":\"IN_PROCESS\","
                              @"\"service\":{\"display_name\":\"Green Express Instant\",\"service_type\":\"EXPRESS-ONDEMAND\"},"
                              @"\"fee\":{\"total_fee\":35000,\"total_pay\":35000},"
                              @"\"driver\":{\"phone_number\":\"0898836336\"},"
                              @"\"customer\":{\"phone_number\":\"0911222333\"},"
                              @"\"path\":[{\"type\":\"PICK UP\",\"status\":\"ARRIVING\",\"phone_number\":\"0911222333\"},"
                              @"{\"type\":\"DROP OFF\",\"status\":\"CREATED\",\"phone_number\":\"0988777666\"}]}}END";
        [wal31Body writeToFile:wal31Path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSMutableArray<GSMSniffedOrder *> *cands31 = [NSMutableArray array];
        [drvGuardSniff scanFileTailAtPath:wal31Path maxAgeSec:60.0 nowEpoch:[[NSDate date] timeIntervalSince1970] targetULIDs:@[] sourceTag:@"CacheWAL" intoCandidates:cands31];
        [drvGuardSniff flushPendingPhoneProbes];
        [[NSFileManager defaultManager] removeItemAtPath:wal31Path error:nil];

        BOOL sawDriverSelfPhone = NO;
        GSMPhoneProbeEvent *expressEv = nil;
        for (GSMPhoneProbeEvent *e in drvGuardEvs) {
            if ([e.primaryNormalizedPhone isEqualToString:@"0898836336"]) sawDriverSelfPhone = YES;
            if ([e.orderId isEqualToString:@"01KZZZZZZZAAABBBCCCDDD31B1"]) expressEv = e;
        }
        ASSERT_TRUE(!sawDriverSelfPhone && expressEv != nil &&
                    [expressEv.pickupPhone isEqualToString:@"0911222333"] &&
                    [expressEv.dropoffPhone isEqualToString:@"0988777666"] &&
                    [expressEv.customerPhone isEqualToString:@"0911222333"],
                    "31A/B: Driver ONLINE self-phone (0898836336) must be blocked; Express pickup (0911222333) & dropoff (0988777666) must both extract cleanly");

        // 31B-2: Dual sender/receiver Express card must show BOTH numbers as plain tappable lines
        NSString *dualCard = [TelegramLogRelay formatPhoneContactCardHTMLWithPrimaryPhone:expressEv.primaryNormalizedPhone
                                                                            customerPhone:expressEv.customerPhone
                                                                              pickupPhone:expressEv.pickupPhone
                                                                             dropoffPhone:expressEv.dropoffPhone
                                                                                actorName:@""
                                                                             serviceTitle:@"Green Express Instant"
                                                                                  orderId:expressEv.orderId
                                                                                sourceTag:@"FSCache"
                                                                                statusStr:@"IN_PROCESS/ARRIVING"
                                                                                  timeStr:@"19:23:29"];
        ASSERT_TRUE([dualCard containsString:@"🟢 Lấy hàng (Gửi): 0911222333"] &&
                    [dualCard containsString:@"🔵 Giao hàng (Nhận): 0988777666"] &&
                    ![dualCard containsString:@"0898836336"],
                    "31B-2: Dual Express Telegram card must format both sender & receiver phones outside code tags");

        // 31C: Identical customer/pickup/dropoff phone must collapse to 1 single clean line
        NSString *singleCard = [TelegramLogRelay formatPhoneContactCardHTMLWithPrimaryPhone:@"0962611940"
                                                                              customerPhone:@"0962611940"
                                                                                pickupPhone:@"0962611940"
                                                                               dropoffPhone:@"0962611940"
                                                                                  actorName:@""
                                                                               serviceTitle:@"Green Express Instant"
                                                                                    orderId:@"01KZZZZZZZAAABBBCCCDDD31C1"
                                                                                  sourceTag:@"FSCache"
                                                                                  statusStr:@"ASSIGNED/ARRIVING"
                                                                                    timeStr:@"19:23:29"];
        ASSERT_TRUE([singleCard containsString:@"☎️ 0962611940"] &&
                    ![singleCard containsString:@"Lấy hàng (Gửi)"] &&
                    ![singleCard containsString:@"Giao hàng (Nhận)"],
                    "31C: Identical customer/pickup/dropoff phones must collapse into 1 clean tappable line");

        // 31D: Nested data[0] array payload (depth 3-4 service/orderId + ACTIVE status) must NEVER be misclassified as driver profile
        NSDictionary *nestedArrayOrder = @{
            @"code": @0,
            @"data": @[
                @{
                    @"status": @"ACTIVE",
                    @"service": @{ @"display_name": @"Green Bike" },
                    @"driver": @{ @"phone_number": @"0898836336" },
                    @"path": @[
                        @{ @"type": @"PICK UP", @"phone_number": @"0902811740" },
                        @{ @"type": @"DROP OFF", @"phone_number": @"0902811740" }
                    ]
                }
            ]
        };
        GSMPhoneProbeEvent *arrEv = [GSMOrderPayloadSniffer extractPhoneProbeFromJSONDictionary:nestedArrayOrder sourceTag:@"FSCache"];
        ASSERT_TRUE(arrEv != nil &&
                    ![GSMOrderPayloadSniffer isDriverProfilePhoneProbe:arrEv] &&
                    [arrEv.primaryNormalizedPhone isEqualToString:@"0902811740"] &&
                    [arrEv.serviceDisplayName isEqualToString:@"Green Bike"],
                    "31D: Nested data[0] ACTIVE order without ULID must NOT be dropped as driver profile and must resolve service & customer phone");

        // =====================================================================
        // TEST 32: v5.6.16 Express Pickup vs Delivery Distance Audit (3.21.1 Fields, <=120m Meter Cutoff, GPS Fallback & Card Formatting)
        // =====================================================================
        cfg.autoAcceptBike             = YES;
        cfg.expressRejectCloserDropoff = YES;
        cfg.expressCloserExemptFareVND = 50000;
        cfg.expressCloserApplyToGroup  = NO;
        [scanner setActiveARRecoveryTier:ARRecoveryTierNormal effectiveARPct:-1.0];

        // 32A: GSM 3.21.1 delivery_distance + distance_to_pickup=85 (meters -> 0.085km, NEVER 85.0km!) -> MUST ACCEPT!
        NSDictionary *exp32aJson = @{
            @"id": @"01KZZZZZZZAAABBBCCCDDD32A1",
            @"delivery_distance": @(2.4),
            @"distance_to_pickup": @(85),
            @"fee": @{ @"total_fee": @(22000), @"total_pay": @(22000) },
            @"service": @{ @"display_name": @"Green Express Instant", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"Trieu Khuc" },
                @{ @"type": @"DROP OFF", @"short_address": @"Nguyen Trai" }
            ]
        };
        GSMSniffedOrder *exp32aOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp32aJson sourceTag:@"TestV32A"];
        NSString *r32 = nil;
        ASSERT_TRUE(exp32aOrd != nil &&
                    fabs(exp32aOrd.pickupDistanceKm - 0.085) < 0.005 &&
                    fabs(exp32aOrd.serverDistanceKm - 2.4) < 0.01 &&
                    [scanner evaluateNonFoodActionForSniffedOrder:exp32aOrd config:cfg outReason:&r32] == OrderActionTapAccept,
                    "32A: distance_to_pickup=85 (meters) must normalize to 0.085km (not 85km) & ACCEPT vs 2.4km delivery (got p=%.3f d=%.2f)",
                    exp32aOrd ? exp32aOrd.pickupDistanceKm : -1.0, exp32aOrd ? exp32aOrd.serverDistanceKm : -1.0);

        // 32B: Express JSON with pickup+dropoff GPS (Trieu Khuc -> DOJI Le Duan ~9.5km) and missing distance field -> Haversine*1.32 fallback (~9-11km) -> ACCEPT vs 0.4km pickup!
        NSDictionary *exp32bJson = @{
            @"id": @"01KZZZZZZZAAABBBCCCDDD32B1",
            @"trip_data": @{ @"estimate_distance_arrival": @(0.4) },
            @"fee": @{ @"total_fee": @(35000), @"total_pay": @(35000) },
            @"service": @{ @"display_name": @"Green Express Instant", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"Lang Nghe Trieu Khuc", @"lat": @(20.9805), @"lng": @(105.7990) },
                @{ @"type": @"DROP OFF", @"short_address": @"DOJI Tower 5 Le Duan", @"lat": @(21.0288), @"lng": @(105.8412) }
            ]
        };
        GSMSniffedOrder *exp32bOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp32bJson sourceTag:@"TestV32B"];
        ASSERT_TRUE(exp32bOrd != nil &&
                    exp32bOrd.serverDistanceKm > 6.5 && exp32bOrd.serverDistanceKm < 14.0 &&
                    fabs(exp32bOrd.pickupDistanceKm - 0.4) < 0.01 &&
                    [scanner evaluateNonFoodActionForSniffedOrder:exp32bOrd config:cfg outReason:&r32] == OrderActionTapAccept,
                    "32B: Missing distance field with Trieu Khuc->DOJI GPS coords must estimate ~9km delivery & ACCEPT vs 0.4km pickup (got d=%.2f)",
                    exp32bOrd ? exp32bOrd.serverDistanceKm : -1.0);

        // 32C: Short GPS delivery (~1.1km) vs far pickup (2.8km, fare 18k) -> MUST REJECT [X]!
        NSDictionary *exp32cJson = @{
            @"id": @"01KZZZZZZZAAABBBCCCDDD32C1",
            @"trip_data": @{ @"estimate_distance_arrival": @(2.8) },
            @"fee": @{ @"total_fee": @(18000), @"total_pay": @(18000) },
            @"service": @{ @"display_name": @"Green Express Instant", @"service_type": @"EXPRESS-ONDEMAND" },
            @"path": @[
                @{ @"type": @"PICK UP", @"short_address": @"Trung Kinh", @"lat": @(21.0160), @"lng": @(105.7930) },
                @{ @"type": @"DROP OFF", @"short_address": @"Yen Hoa", @"lat": @(21.0235), @"lng": @(105.7945) }
            ]
        };
        GSMSniffedOrder *exp32cOrd = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:exp32cJson sourceTag:@"TestV32C"];
        ASSERT_TRUE(exp32cOrd != nil &&
                    exp32cOrd.serverDistanceKm > 0.5 && exp32cOrd.serverDistanceKm < 2.0 &&
                    [scanner evaluateNonFoodActionForSniffedOrder:exp32cOrd config:cfg outReason:&r32] == OrderActionTapRejectX,
                    "32C: Short GPS delivery (~1.1km) < 2.8km pickup (18k) MUST REJECT [X] (got d=%.2f reason=%s)",
                    exp32cOrd ? exp32cOrd.serverDistanceKm : -1.0, [r32 ?: @"" UTF8String]);

        // 32D: Telegram Order Card must render '?' instead of misleading '0.0 km' when one side is unknown
        NSString *card32d = [TelegramLogRelay formatOrderCardHTMLFromRecord:@{
            @"action": @"ACCEPT",
            @"service": @"Green Express Instant",
            @"origFare": @57000,
            @"pickupKm": @0.4,
            @"deliveryKm": @0.0
        }];
        ASSERT_TRUE([card32d containsString:@"📍 Đón: <b>0.4 km</b>  |  Giao: <b>?</b>"],
                    "32D: Telegram Order Card must render '?' for unknown delivery distance instead of misleading 0.0 km");

        printf("==> Verification Suite Complete: %d passed, %d failed.\n", gPasses, gFailures);
        return (gFailures == 0) ? 0 : 1;
    }
}
