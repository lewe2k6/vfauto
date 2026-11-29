#import <Foundation/Foundation.h>
#import "SharedConfig.h"
#import "GSMOrderPayloadSniffer.h"
#import "HanoiFoodFilterEngine.h"
#import "OrderScanner.h"
#import "StealthStatusPillHUD.h"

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
        _rejectAllFood              = NO;
        _minFoodPriceVND           = 25000;
        _foodBlockMallAndBasement  = YES;
        _foodBlockCrowdedChains    = YES;
        _foodMaxMerchantOrders     = 8000;
        _foodMallKeywords          = kDefaultFoodMallKeywords;
        _foodChainKeywords         = kDefaultFoodChainKeywords;
        _foodAcceptLongDistance    = YES;
        _minFoodDistanceKm         = 3.0;
    }
    return self;
}
+ (instancetype)loadFromDisk {
    return [[FilterConfig alloc] init];
}
- (void)saveToDiskAndNotify:(BOOL)sendNotify {}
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
        // TEST 11: v5.5.2 Regression Guards — Food Pause 'NGHỈ 120s' & Active Trip 'TRONG CUỐC' Pill Rendering
        // ---------------------------------------------------------------------
        ASSERT_TRUE([kCurrentDaemonVersion isEqualToString:@"5.5.2"],
                    "kCurrentDaemonVersion must be 5.5.2 (got %s)", [kCurrentDaemonVersion UTF8String]);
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

        printf("==> Verification Suite Complete: %d passed, %d failed.\n", gPasses, gFailures);
        return (gFailures == 0) ? 0 : 1;
    }
}
