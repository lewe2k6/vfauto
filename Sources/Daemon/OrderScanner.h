#ifndef OrderScanner_h
#define OrderScanner_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreImage/CoreImage.h>
#import "SharedConfig.h"

@class GSMSniffedOrder;

typedef NS_ENUM(NSInteger, OrderActionType) {
    OrderActionNone           = 0,
    OrderActionWaitRetryPrice = 1,
    OrderActionHeaderCovered  = 2,
    OrderActionSkipDisabled   = 3,
    OrderActionTapAccept      = 4,
    OrderActionTapRejectX     = 5
};

@interface ScreenAnalysis : NSObject

// 1. Order Popup State
@property (nonatomic, assign) BOOL hasOrderPopup;
@property (nonatomic, assign) OrderActionType orderAction;
@property (nonatomic, assign) BOOL isGreenFood;
@property (nonatomic, assign) BOOL isPassengerBike;
@property (nonatomic, assign) BOOL isExpress2H;
@property (nonatomic, assign) BOOL isShopeeExpress2H;
@property (nonatomic, copy)   NSString *detectedServiceTitle;
@property (nonatomic, assign) NSInteger detectedPriceVND;
@property (nonatomic, assign) CGPoint orderTargetPoint;
@property (nonatomic, copy)   NSString *orderReason;
@property (nonatomic, copy)   NSString *pickupTitle;
@property (nonatomic, copy)   NSString *pickupSubtitle;
@property (nonatomic, copy)   NSString *dropoffTitle;
@property (nonatomic, copy)   NSString *dropoffSubtitle;
@property (nonatomic, assign) double estimatedDistanceKm;
@property (nonatomic, assign) double detectedPickupDistanceKm; // Driver -> Pickup approach distance (km)
@property (nonatomic, copy)   NSString *orderFingerprint;
@property (nonatomic, assign) BOOL priceVerifiedByPayload; // YES when fare came directly from GSM JSON payload
@property (nonatomic, copy)   NSString *sniffedOrderId;    // 26-char ULID from GSMOrderPayloadSniffer (if matched)
@property (nonatomic, assign) BOOL isARRecoveryOverride;   // YES when AR Guard relaxed a soft filter to accept & recover AR > 50%
@property (nonatomic, assign) BOOL isAR50CliffHold;        // YES when Tier 1 Hard Reject held back (no [X]) to avoid dropping AR < 50%

// 2. Lobby & Payment States
@property (nonatomic, assign) BOOL isLobbyOnline;          // 'Đang trực tuyến'
@property (nonatomic, assign) BOOL isLobbyOffline;         // 'Mở nhận chuyến'
@property (nonatomic, assign) BOOL isPaymentConfirmScreen; // 'Xác nhận hoàn thành'
@property (nonatomic, assign) BOOL hasOfflineConfirmPopup; // Hộp thoại hỏi xác nhận tắt trực tuyến
@property (nonatomic, assign) BOOL hasRejectConfirmPopup;  // Hộp thoại hỏi xác nhận từ chối chuyến (nếu có)
@property (nonatomic, assign) BOOL hasBlockingBottomSheet; // Bảng phụ che sảnh ('0.0/8 — Bạn đã lái xe liên tục', v.v.)
@property (nonatomic, assign) BOOL hasAnyLobbyMarker;      // Bất kỳ dấu hiệu sảnh chính nào (chống chạm nhầm nút 0.0/8)

@property (nonatomic, assign) CGPoint offlinePowerPoint;   // (40, 455)
@property (nonatomic, assign) CGPoint onlineStartPoint;    // (187, 307) hoặc tâm chữ 'Mở nhận chuyến'
@property (nonatomic, assign) CGPoint confirmPopupPoint;
@property (nonatomic, assign) CGPoint rejectConfirmPoint;

// 3. Active Trip State (protects against killing Driver App when rejecting chained Food mid-trip!)
@property (nonatomic, assign) BOOL isAnyActiveTripScreen;  // Đang trong bất kỳ cuốc Bike / Express / Food nào

// 4. Live Diagnostic Info
@property (nonatomic, assign) NSInteger ocrBlockCount;
@property (nonatomic, copy)   NSString *ocrSampleSummary;

@end

@interface OrderScanner : NSObject

+ (instancetype)sharedScanner;

// Acceptance-Rate (AR > 50%) Guard state machine — pure deterministic function shared by daemon & unit tests
+ (BOOL)computeARRecoveryWithAccepted:(NSInteger)accepted
                             rejected:(NSInteger)rejected
                          serverARPct:(double)serverARPct
                         serverAgeSec:(double)serverAgeSec
                    wasRecoveryActive:(BOOL)wasRecoveryActive
                               config:(FilterConfig *)config
                      outEffectivePct:(double *)outEffectivePct
                              outTier:(ARRecoveryTier *)outTier;

+ (BOOL)wouldRejectBreach50FloorWithAccepted:(NSInteger)accepted
                                    rejected:(NSInteger)rejected
                                      config:(FilterConfig *)config
                                   outNextAR:(double *)outNextAR;

- (void)setActiveARRecoveryTier:(ARRecoveryTier)tier effectiveARPct:(double)effectivePct;
- (void)setActiveARRecoveryTier:(ARRecoveryTier)tier
                 effectiveARPct:(double)effectivePct
                       accepted:(NSInteger)accepted
                       rejected:(NSInteger)rejected;
- (void)disarmLiveARCounters;
- (ARRecoveryTier)activeARRecoveryTier;
- (double)activeAREffectivePct;

- (void)preEvaluateSniffedOrder:(GSMSniffedOrder *)sniffedOrder
                     withConfig:(FilterConfig *)config;

- (NSString *)matchedBlockedExpressNoteInSniffedOrder:(GSMSniffedOrder *)sniffed
                                               config:(FilterConfig *)config;

- (OrderActionType)evaluateNonFoodActionForSniffedOrder:(GSMSniffedOrder *)sniffed
                                                 config:(FilterConfig *)config
                                              outReason:(NSString * __strong *)outReason;

- (OrderActionType)evaluateNonFoodActionForSniffedOrder:(GSMSniffedOrder *)sniffed
                                                 config:(FilterConfig *)config
                                              outReason:(NSString * __strong *)outReason
                                outIsARRecoveryOverride:(BOOL *)outAROverride
                                    outIsAR50CliffHold:(BOOL *)outCliffHold;

- (OrderActionType)evaluateNonFoodActionForSniffedOrder:(GSMSniffedOrder *)sniffed
                                                 config:(FilterConfig *)config
                                               nowEpoch:(double)nowEpoch
                                             tzOverride:(NSTimeZone *)tzOverride
                                              outReason:(NSString * __strong *)outReason
                                outIsARRecoveryOverride:(BOOL *)outAROverride
                                    outIsAR50CliffHold:(BOOL *)outCliffHold;

- (BOOL)headerNormIndicatesExpress2H:(NSString *)hNorm;
- (BOOL)isNightShopee2HBlockActiveAtEpoch:(double)epoch
                                   config:(FilterConfig *)config
                               tzOverride:(NSTimeZone *)tzOverride;

- (OrderActionType)evaluateGreenFoodSniffedOrder:(GSMSniffedOrder *)sniffed
                                          config:(FilterConfig *)config
                                       outReason:(NSString * __strong *)outReason
                         outIsARRecoveryOverride:(BOOL *)outAROverride;

- (OrderActionType)evaluateGreenFoodSniffedOrder:(GSMSniffedOrder *)sniffed
                                          config:(FilterConfig *)config
                                       outReason:(NSString * __strong *)outReason
                         outIsARRecoveryOverride:(BOOL *)outAROverride
                             outIsAR50CliffHold:(BOOL *)outCliffHold;

// Exposed for native verification suite (Express 2H / SameDay vs Green Food header & 3.20 incentive fare guards)
- (BOOL)headerNormMatchesFood:(NSString *)hNorm;
- (BOOL)headerNormMatchesNonFoodService:(NSString *)hNorm;
- (NSInteger)extractFareVNDFromString:(NSString *)str;
- (double)extractDistanceKmFromString:(NSString *)str;

- (ScreenAnalysis *)analyzeScreenImage:(CIImage *)ciImage
                            screenSize:(CGSize)screenSize
                                config:(FilterConfig *)config
                       priceRetryCount:(NSInteger)retryCount;

- (ScreenAnalysis *)analyzeScreenImage:(CIImage *)ciImage
                            screenSize:(CGSize)screenSize
                            yellowDotY:(double)yellowDotY
                                config:(FilterConfig *)config
                       priceRetryCount:(NSInteger)retryCount;

- (ScreenAnalysis *)analyzeScreenImage:(CIImage *)ciImage
                            screenSize:(CGSize)screenSize
                            yellowDotY:(double)yellowDotY
                      hasBottomTealBar:(BOOL)hasBottomTealBar
                     hasTopWhiteHeader:(BOOL)hasTopWhiteHeader
                    headerIconWarmFood:(BOOL)headerIconWarmFood
                    headerIconCoolRide:(BOOL)headerIconCoolRide
                                config:(FilterConfig *)config
                       priceRetryCount:(NSInteger)retryCount;

- (ScreenAnalysis *)analyzeScreenImage:(CIImage *)ciImage
                            screenSize:(CGSize)screenSize
                            yellowDotY:(double)yellowDotY
                      hasBottomTealBar:(BOOL)hasBottomTealBar
                     hasTopWhiteHeader:(BOOL)hasTopWhiteHeader
                    headerIconWarmFood:(BOOL)headerIconWarmFood
                    headerIconCoolRide:(BOOL)headerIconCoolRide
                   hasLobbyPowerButton:(BOOL)hasLobbyPowerButton
                                config:(FilterConfig *)config
                       priceRetryCount:(NSInteger)retryCount;

@end

#endif /* OrderScanner_h */
