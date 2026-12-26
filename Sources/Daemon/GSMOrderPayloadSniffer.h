#ifndef GSMOrderPayloadSniffer_h
#define GSMOrderPayloadSniffer_h

#import <Foundation/Foundation.h>
#import "SharedConfig.h"

@class GSMPhoneProbeEvent;

@interface GSMSniffedOrder : NSObject

@property (nonatomic, copy)   NSString *orderId;             // 26-char ULID (e.g. "01HJN66X4T48BY3M7NA34XZZJW")
@property (nonatomic, copy)   NSArray<NSString *> *subOrderIds; // Child 26-char ULIDs when isGroupOrder == YES
@property (nonatomic, assign) BOOL isGreenFood;              // YES = Green Food; NO = Bike / Express / Ride
@property (nonatomic, assign) BOOL isBikeOrExpress;          // YES = Bike / Express / Express 2H / Taxi / Car (isPassengerBike || isExpressDelivery)
@property (nonatomic, assign) BOOL isPassengerBike;          // YES = Passenger ride (Green Bike, Bike Plus, Tiết kiệm, Ưu tiên, Taxi/Car) — NOT Express/Food
@property (nonatomic, assign) BOOL isExpressDelivery;        // YES = Parcel/Cargo delivery (Express, Express 1h/2h/4h, Siêu tốc, Giao hàng, Đơn ghép)
@property (nonatomic, assign) BOOL isExpress2H;              // YES = Green Express 2H / Express 2H / Combo 2H / EXPRESS-SAMEDAY / Trong ngày (NEVER 1H/4H/Siêu tốc)
@property (nonatomic, assign) BOOL isShopeeExpress2H;        // YES = isExpress2H && (sender "Shopee seller" || receiver "Shopee buyer" || Shopee partner UUID)
@property (nonatomic, assign) BOOL isGroupOrder;             // YES = MDModels.GroupOrder (Express 2H / Grouped Food)
@property (nonatomic, assign) BOOL isAutoAccept;             // YES = MDModels auto_accept == true (Tự động nhận chuyến)
@property (nonatomic, copy)   NSString *serviceTypeRaw;      // e.g. "EXPRESS-ONDEMAND", "FOOD-DELIVERY", "RIDE-TAXI"
@property (nonatomic, copy)   NSString *serviceDisplayName;  // e.g. "Green Bike", "Express", "Green Food"
@property (nonatomic, assign) NSInteger originalFareVND;     // Canonical pre-discount original fare (fee.total_fee -> total_pay+discount -> total_pay -> base_fee)
@property (nonatomic, assign) NSInteger totalFeeVND;         // fee.total_fee (pre-discount original fare)
@property (nonatomic, assign) NSInteger totalPayVND;         // fee.total_pay (post-discount customer payment, fallback to totalFeeVND)
@property (nonatomic, assign) NSInteger baseFeeVND;          // fee.fee_breakdown.base_fee
@property (nonatomic, assign) NSInteger discountVND;         // Parsed voucher discount in VND (0 when no voucher applied)
@property (nonatomic, assign) double serverDistanceKm;       // Delivery distance (Pickup -> Dropoff, km: distance / group_distance)
@property (nonatomic, assign) double pickupDistanceKm;       // Driver -> Pickup approach distance (km: trip_data.estimate_distance_arrival / pickup_distance)

// Express / Partner order diagnostic metadata (e.g. Shopee Express 2H partner_trip_id probe)
@property (nonatomic, copy)   NSString *partnerId;           // partner_id (non-empty for Shopee / partner orders)
@property (nonatomic, copy)   NSString *partnerTripId;       // partner_trip_id (Shopee order/package code if returned by server)
@property (nonatomic, assign) BOOL hasPartnerTripIdKey;      // YES if JSON contained partner_trip_id key (even if empty/null)
@property (nonatomic, copy)   NSString *orderStatus;         // Top-level order / group status (e.g. IN_PROCESS)
@property (nonatomic, copy)   NSString *pickupStatus;        // PICK UP stop status (CREATED / ARRIVING / NEARED / ARRIVED)

// Pickup ("PICK UP" in path[]) — 100% untruncated without "..."
@property (nonatomic, copy)   NSString *pickupName;          // Merchant or sender name
@property (nonatomic, copy)   NSString *pickupShortAddress;  // Landmark / building / shop title
@property (nonatomic, copy)   NSString *pickupFullAddress;   // Full street, ward, district address
@property (nonatomic, copy)   NSString *pickupNote;          // address_note
@property (nonatomic, assign) BOOL hasPickupCoords;
@property (nonatomic, assign) double pickupLat;
@property (nonatomic, assign) double pickupLng;

// Dropoff ("DROP OFF" in path[]) — 100% untruncated without "..."
@property (nonatomic, copy)   NSString *dropoffName;
@property (nonatomic, copy)   NSString *dropoffShortAddress;
@property (nonatomic, copy)   NSString *dropoffFullAddress;
@property (nonatomic, copy)   NSString *dropoffNote;
@property (nonatomic, copy)   NSString *allNotesCombined;    // Aggregated address_note / note / instructions across all stops & sub-orders
@property (nonatomic, copy)   NSString *allAddressesCombined;// Aggregated addresses across all stops & sub-orders (for GroupOrder coherence)
@property (nonatomic, copy)   NSString *allStopNamesCombined;// Aggregated sender/receiver names across all stops & sub-orders (for Shopee seller/buyer detection)
@property (nonatomic, assign) BOOL hasDropoffCoords;
@property (nonatomic, assign) double dropoffLat;
@property (nonatomic, assign) double dropoffLng;

@property (nonatomic, assign) double orderTimestampEpoch;    // Decoded from dispatch_time or ULID 48-bit ms timestamp
@property (nonatomic, assign) double sniffedAtEpoch;         // Local wall-clock time when first sniffed
@property (nonatomic, copy)   NSString *sniffSourceTag;      // "CacheWAL", "CacheDB", "FSCache", "RAMHeap"
@property (nonatomic, strong) GSMPhoneProbeEvent *phoneProbeEvent;

@end

@interface GSMPhoneProbeEvent : NSObject

@property (nonatomic, copy)   NSString *orderId;               // 26-char ULID if present in JSON, else @""
@property (nonatomic, copy)   NSString *serviceDisplayName;    // e.g. "Green Bike", "Express", "StandaloneJSON"
@property (nonatomic, copy)   NSString *orderStatus;           // e.g. "CREATED", "ASSIGNED", "IN_PROCESS", "ARRIVED", "?"
@property (nonatomic, copy)   NSString *pickupStatus;          // PICK UP stop status if present
@property (nonatomic, copy)   NSString *customerName;          // Customer / passenger / pickup/dropoff contact label
@property (nonatomic, copy)   NSString *primaryNormalizedPhone;// Callable VN local phone ("09..."), @"" if driver-only/masked/absent
@property (nonatomic, copy)   NSString *customerPhone;         // data.customer.phone_number / passenger phone (if present)
@property (nonatomic, copy)   NSString *pickupPhone;           // path[0] / PICK UP / sender phone (if present)
@property (nonatomic, copy)   NSString *dropoffPhone;          // path[1] / DROP OFF / receiver phone (if present)
@property (nonatomic, copy)   NSArray<NSString *> *driverPhones;  // Any [DRV] driver phone(s) seen in JSON (learned & excluded!)
@property (nonatomic, copy)   NSArray<NSString *> *phoneFindings; // Formatted "keyPath=val" entries (customer, driver, masked, empty)
@property (nonatomic, copy)   NSArray<NSString *> *phoneKeyNames; // Unique phone-related key names found in JSON
@property (nonatomic, copy)   NSString *sniffSourceTag;        // "FSCache", "CacheWAL", "CacheDB", "RAMHeap"

@end

@interface GSMOrderPayloadSniffer : NSObject

+ (instancetype)sharedSniffer;

// Main entry point called ONLY when an Order Popup is visually present on screen.
// Performs 3-Lock Verification (Consumed Blacklist + Freshness Window + OCR Coherence Cross-Check).
- (GSMSniffedOrder *)sniffActiveOrderWithConfig:(FilterConfig *)config
                                   ocrPriceVND:(NSInteger)ocrPriceVND
                               isOCRHeaderFood:(BOOL)isOCRHeaderFood
                            isOCRHeaderNonFood:(BOOL)isOCRHeaderNonFood
                                    pickupText:(NSString *)pickupText
                                   dropoffText:(NSString *)dropoffText;

// Marks an orderId as already acted upon (Accepted or Rejected) so it can never match a future popup.
- (void)markOrderHandled:(NSString *)orderId;
- (BOOL)isOrderIdHandled:(NSString *)orderId;
- (GSMSniffedOrder *)cachedOrderForId:(NSString *)orderId;

// Fast (<0.15ms) pre-UI peek for OrderScanner's Dual-Strip Micro-OCR fast path.
// Returns a fresh, unhandled GSMSniffedOrder if one arrived within maxAgeSec (or is currently active in Preferences).
- (GSMSniffedOrder *)peekFreshUnverifiedOrderWithConfig:(FilterConfig *)config
                                              maxAgeSec:(double)maxAgeSec;

// One-shot startup warmup for standalone monitors (GiaGocLive): scans existing disk caches and marks historical
// orders older than staleSec as handled so daemon boot never replays old orders, while returning any live ones.
- (NSArray<GSMSniffedOrder *> *)warmupMarkExistingDiskOrdersWithConfig:(FilterConfig *)config
                                                   staleOlderThanSec:(double)staleSec;

// Returns a human-readable connection diagnostic for the target Green SM Driver container & cache files.
- (NSString *)resolvedContainerSummaryWithConfig:(FilterConfig *)config;

// Runs a fast (<50ms) live diagnostic sweep of vn.gsm.md container (top 5 newest files, CacheWAL/FSCache ages,
// customer-scoped UserDefaults keys, and Layer-2 task_for_pid probe status) formatted as plain text lines.
- (NSString *)buildLivePhoneDiagnosticReportWithConfig:(FilterConfig *)config
                                    outDetectedPhone:(NSString * __strong *)outDetectedPhone;

// Starts the 0%-CPU kernel kqueue (EVFILT_VNODE) 2-Phase monitor on Preferences & Cache.db-wal / fsCachedData.
// Phase 1 fires when a new ULID lands in vn.gsm.md.plist; Phase 2 fires when the full Order JSON lands in Cache.db-wal.
- (void)startRealtimeKernelMonitorWithConfigProvider:(FilterConfig *(^)(void))configProvider
                                        eventHandler:(void (^)(NSString *ambushULID, GSMSniffedOrder *preSniffedOrder))eventHandler;
- (void)stopRealtimeKernelMonitor;

// Optional passive diagnostic callback fired (deduplicated per orderId+status+code) when an Express/Group/Partner JSON
// lands in disk cache — logs partner_id / partner_trip_id across offer -> post-accept -> ARRIVED without affecting auto-tap locks.
- (void)setPartnerProbeHandler:(void (^)(GSMSniffedOrder *order))handler;
- (void)flushPendingPartnerProbes;

// Optional passive GSM 3.20.0 Statistics / DriverIndexInfo probe — extracts real server acceptance_rate & DriverIndexRank
// from Cache.db-wal without extra network calls or affecting auto-tap locks.
- (void)setDriverStatsProbeHandler:(void (^)(double acceptanceRatePct, NSString *rankRaw, NSString *sourceTag))handler;
- (void)flushPendingDriverStatsProbes;

// Optional passive customer phone / contact telemetry probe — inspects FSCache & Cache.db-wal (both order JSONs
// and standalone call/contact JSONs) for customer/sender/receiver phone keys & callable numbers.
- (void)setPhoneProbeHandler:(void (^)(GSMPhoneProbeEvent *event))handler;
- (void)flushPendingPhoneProbes;

// Exposed for unit/self-test verification of JSON parsing, phone normalization, raw buffer extraction & ULID decoding
+ (NSString *)normalizeVNPhoneNumber:(NSString *)rawValue outIsMasked:(BOOL *)outIsMasked;
+ (NSDictionary *)extractCustomerScopedPreferencesFromDictionary:(NSDictionary *)rawPrefs;
+ (BOOL)isDriverProfilePhoneProbe:(GSMPhoneProbeEvent *)ev;
+ (GSMPhoneProbeEvent *)extractPhoneProbeFromJSONDictionary:(NSDictionary *)rootDict
                                                  sourceTag:(NSString *)sourceTag;
+ (BOOL)textIndicatesShopeeSellerOrBuyer:(NSString *)rawText;
+ (BOOL)partnerIdIndicatesShopee:(NSString *)partnerId;
+ (double)decodeULIDTimestampEpoch:(NSString *)ulid;
+ (GSMSniffedOrder *)parseOrderFromJSONDictionary:(NSDictionary *)rootDict
                                        sourceTag:(NSString *)sourceTag;
+ (BOOL)parseDriverStatsFromJSONDictionary:(NSDictionary *)rootDict
                      outAcceptanceRatePct:(double *)outPct
                                   outRank:(NSString * __strong *)outRank;
- (GSMSniffedOrder *)extractOrderAroundOffset:(size_t)hitOffset
                                     inBuffer:(const uint8_t *)buf
                                       length:(size_t)bufLen
                                    sourceTag:(NSString *)sourceTag;
- (void)scanFileTailAtPath:(NSString *)filePath
                 maxAgeSec:(double)maxAgeSec
                  nowEpoch:(double)now
               targetULIDs:(NSArray<NSString *> *)targetULIDs
                 sourceTag:(NSString *)sourceTag
            intoCandidates:(NSMutableArray<GSMSniffedOrder *> *)candidates;
- (void)cacheParsedOrder:(GSMSniffedOrder *)ord;

@end

#endif /* GSMOrderPayloadSniffer_h */
