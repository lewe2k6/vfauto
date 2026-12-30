#import "GSMOrderPayloadSniffer.h"
#import <CoreFoundation/CoreFoundation.h>
#import <mach/mach.h>
#import <dlfcn.h>
#import <sys/event.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <pthread.h>
#import <signal.h>
#import <dirent.h>
#import <fcntl.h>
#import <unistd.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>

#ifndef O_EVTONLY
#define O_EVTONLY 0x8000
#endif

typedef kern_return_t (*task_for_pid_f)(
    mach_port_name_t target_tport,
    int pid,
    mach_port_name_t *t
);

typedef kern_return_t (*mach_vm_region_recurse_f)(
    vm_map_read_t target_task,
    mach_vm_address_t *address,
    mach_vm_size_t *size,
    natural_t *nesting_depth,
    vm_region_recurse_info_t info,
    mach_msg_type_number_t *infoCnt
);

typedef kern_return_t (*mach_vm_read_overwrite_f)(
    vm_map_read_t target_task,
    mach_vm_address_t address,
    mach_vm_size_t size,
    mach_vm_address_t data,
    mach_vm_size_t *outsize
);

@implementation GSMSniffedOrder
@end

@implementation GSMPhoneProbeEvent
@end

static BOOL gsmNormHasExplicit1hOr4h(NSString *normStr) {
    if (!normStr || normStr.length == 0) return NO;
    static NSRegularExpression *re14h = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        re14h = [NSRegularExpression regularExpressionWithPattern:
                 @"(?:^|[^0-9a-z])[14]\\s*h(?:$|[^0-9a-z])|(?:express|expres|expre|giao|xanh|nhanh|combo|sm)[\\s\\-_]*[14]\\s*h(?:$|[^0-9a-z])"
                                                          options:0
                                                            error:nil];
    });
    return ([re14h firstMatchInString:normStr options:0 range:NSMakeRange(0, normStr.length)] != nil);
}

static BOOL gsmNormMatchesExpress2H(NSString *normStr) {
    if (!normStr || normStr.length == 0) return NO;
    if (gsmNormHasExplicit1hOr4h(normStr)) return NO;
    if ([normStr containsString:@"sameday"] ||
        [normStr containsString:@"same day"] ||
        [normStr containsString:@"same_day"] ||
        [normStr containsString:@"2hour"] ||
        [normStr containsString:@"2 gio"] ||
        [normStr containsString:@"trong ngay"]) {
        return YES;
    }
    static NSRegularExpression *re2h = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        re2h = [NSRegularExpression regularExpressionWithPattern:
                @"(?:^|[^0-9a-z])2\\s*h(?:$|[^0-9a-z])|(?:express|expres|expre|giao|xanh|nhanh|combo|sm)[\\s\\-_]*2\\s*h(?:$|[^0-9a-z])"
                                                         options:0
                                                           error:nil];
    });
    return ([re2h firstMatchInString:normStr options:0 range:NSMakeRange(0, normStr.length)] != nil);
}

#pragma mark - Low-Level C Helpers (ULID & Fast Byte Search)

static inline int crockfordBase32Value(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
    switch (c) {
        case 'A': return 10;
        case 'B': return 11;
        case 'C': return 12;
        case 'D': return 13;
        case 'E': return 14;
        case 'F': return 15;
        case 'G': return 16;
        case 'H': return 17;
        case 'J': return 18;
        case 'K': return 19;
        case 'M': return 20;
        case 'N': return 21;
        case 'P': return 22;
        case 'Q': return 23;
        case 'R': return 24;
        case 'S': return 25;
        case 'T': return 26;
        case 'V': return 27;
        case 'W': return 28;
        case 'X': return 29;
        case 'Y': return 30;
        case 'Z': return 31;
        default:  return -1;
    }
}

static BOOL isValidGSMOrderULIDCBytes(const char *s, size_t len) {
    if (!s || len != 26) return NO;
    // GSM order ULIDs always start with "01" (timestamps from 2020..2038)
    if (s[0] != '0' || s[1] != '1') return NO;
    for (size_t i = 0; i < 26; i++) {
        if (crockfordBase32Value(s[i]) < 0) return NO;
    }
    return YES;
}

static BOOL isValidGSMOrderULIDString(NSString *str) {
    if (![str isKindOfClass:[NSString class]] || str.length != 26) return NO;
    const char *c = [str UTF8String];
    if (!c) return NO;
    return isValidGSMOrderULIDCBytes(c, strlen(c));
}

static inline BOOL isLikelyJSONTextByte(uint8_t b) {
    // Valid UTF-8 JSON bytes: printable ASCII, tab/CR/LF, or UTF-8 multi-byte sequence (0x80..0xF4)
    return (b >= 0x20 && b <= 0x7E) || b == '\n' || b == '\r' || b == '\t' || (b >= 0x80 && b <= 0xF4);
}

#ifdef GIAGOC_ULTRA_LITE
#define kMaxOrderJSONBytes    (48 * 1024)
#define kMaxDiskTailReadBytes (256 * 1024)
#else
#define kHeapScanChunkBytes   (64 * 1024)
#define kHeapScanOverlap      (8 * 1024)
#define kMaxOrderJSONBytes    (48 * 1024)
#define kMaxDiskTailReadBytes (256 * 1024)
#endif

static BOOL gsmIsPhoneCandidateKeyName(NSString *keyName) {
    if (![keyName isKindOfClass:[NSString class]] || keyName.length == 0) return NO;
    NSString *k = [keyName lowercaseString];
    if ([k hasPrefix:@"is_"] || [k hasPrefix:@"has_"] || [k hasPrefix:@"can_"] || [k hasPrefix:@"show_"]) {
        return NO;
    }
    if ([k isEqualToString:@"phone_verified"] || [k isEqualToString:@"phoneverified"]) return NO;
    if ([k containsString:@"phone"] ||
        [k containsString:@"mobile"] ||
        [k containsString:@"hotline"] ||
        [k containsString:@"caller"]) {
        return YES;
    }
    if ([k isEqualToString:@"tel"] || [k hasSuffix:@"_tel"] || [k hasPrefix:@"tel_"]) {
        return YES;
    }
    return NO;
}

@interface GSMPhoneWalkState : NSObject
@property (nonatomic, strong) NSMutableArray<NSString *> *findings;
@property (nonatomic, strong) NSMutableArray<NSString *> *keyNames;
@property (nonatomic, strong) NSMutableSet<NSString *>   *seenKeys;
@property (nonatomic, strong) NSMutableArray<NSString *> *driverPhones;
@property (nonatomic, copy)   NSString *bestPhone;
@property (nonatomic, copy)   NSString *customerPhone;
@property (nonatomic, copy)   NSString *pickupPhone;
@property (nonatomic, copy)   NSString *dropoffPhone;
@property (nonatomic, assign) NSInteger bestPriority;
@property (nonatomic, copy)   NSString *bestOrderId;
@property (nonatomic, copy)   NSString *bestStatus;
@property (nonatomic, copy)   NSString *bestPickupStatus;
@property (nonatomic, copy)   NSString *bestService;
@property (nonatomic, copy)   NSString *bestCustomerName;
@property (nonatomic, assign) NSInteger visitedNodes;
@property (nonatomic, assign) Class boolClass;
@end

@implementation GSMPhoneWalkState
@end

static void gsmWalkPhoneJSONNode(id node,
                                 NSString *pathPrefix,
                                 int depth,
                                 GSMPhoneWalkState *st) {
    if (!node || depth > 6 || st.visitedNodes >= 320) return;
    st.visitedNodes++;

    if ([node isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)node;
        NSUInteger limit = MIN(arr.count, (NSUInteger)12);
        for (NSUInteger idx = 0; idx < limit; idx++) {
            NSString *subPath = pathPrefix.length > 0
                ? [NSString stringWithFormat:@"%@[%lu]", pathPrefix, (unsigned long)idx]
                : [NSString stringWithFormat:@"[%lu]", (unsigned long)idx];
            gsmWalkPhoneJSONNode(arr[idx], subPath, depth + 1, st);
        }
        return;
    }

    if (![node isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *dict = (NSDictionary *)node;

    BOOL isPickStopDict = ([dict[@"type"] isKindOfClass:[NSString class]] && [[dict[@"type"] uppercaseString] containsString:@"PICK"]);
    BOOL isDropStopDict = ([dict[@"type"] isKindOfClass:[NSString class]] && [[dict[@"type"] uppercaseString] containsString:@"DROP"]);
    BOOL isStopNode = (isPickStopDict || isDropStopDict);

    if (depth <= 4) {
        for (NSString *ik in @[@"id", @"order_id", @"orderId", @"group_id", @"groupId", @"trip_id", @"tripId"]) {
            if (st.bestOrderId.length == 0 && isValidGSMOrderULIDString(dict[ik])) {
                st.bestOrderId = dict[ik];
            }
        }
        if (!isStopNode) {
            for (NSString *sk in @[@"status", @"group_status", @"groupStatus", @"trip_status", @"tripStatus"]) {
                if (st.bestStatus.length == 0 && [dict[sk] isKindOfClass:[NSString class]] && [dict[sk] length] > 0) {
                    st.bestStatus = dict[sk];
                }
            }
        }
        if (st.bestService.length == 0 && [dict[@"display_name"] isKindOfClass:[NSString class]] && [dict[@"display_name"] length] > 0) {
            st.bestService = dict[@"display_name"];
        }
        if (st.bestService.length == 0 && [dict[@"service_type"] isKindOfClass:[NSString class]] && [dict[@"service_type"] length] > 0) {
            st.bestService = dict[@"service_type"];
        }
        for (NSString *nk in @[@"customer_name", @"customerName", @"passenger_name", @"passengerName", @"receiver_name", @"receiverName"]) {
            if (st.bestCustomerName.length == 0 && [dict[nk] isKindOfClass:[NSString class]] && [dict[nk] length] > 0) {
                st.bestCustomerName = dict[nk];
            }
        }
    }
    if (st.bestPickupStatus.length == 0 &&
        isPickStopDict &&
        [dict[@"status"] isKindOfClass:[NSString class]] &&
        [dict[@"status"] length] > 0) {
        st.bestPickupStatus = dict[@"status"];
    }

    NSString *siblingDialCode = nil;
    for (NSString *ck in @[@"phone_number_code", @"phoneNumberCode", @"phone_code", @"phoneCode", @"country_code", @"countryCode"]) {
        if ([dict[ck] isKindOfClass:[NSString class]] && [dict[ck] length] > 0) {
            siblingDialCode = dict[ck];
            break;
        }
    }

    for (id rawKey in dict) {
        if (![rawKey isKindOfClass:[NSString class]]) continue;
        NSString *k = (NSString *)rawKey;
        id val = dict[k];
        NSString *fullPath = pathPrefix.length > 0 ? [NSString stringWithFormat:@"%@.%@", pathPrefix, k] : k;

        if (gsmIsPhoneCandidateKeyName(k)) {
            if (st.boolClass && [val isKindOfClass:st.boolClass]) {
                continue;
            }
            if (![st.seenKeys containsObject:k] && st.keyNames.count < 12) {
                [st.seenKeys addObject:k];
                [st.keyNames addObject:k];
            }

            if (!val || [val isKindOfClass:[NSNull class]]) {
                if (st.findings.count < 8) {
                    [st.findings addObject:[NSString stringWithFormat:@"%@=(NULL)", fullPath]];
                }
                continue;
            }

            if ([val isKindOfClass:[NSDictionary class]] || [val isKindOfClass:[NSArray class]]) {
                gsmWalkPhoneJSONNode(val, fullPath, depth + 1, st);
                continue;
            }

            NSString *rawStr = nil;
            if ([val isKindOfClass:[NSString class]]) {
                rawStr = [(NSString *)val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            } else if ([val isKindOfClass:[NSNumber class]]) {
                long long numV = [val longLongValue];
                if (numV >= 100000000LL) {
                    rawStr = [NSString stringWithFormat:@"%lld", numV];
                } else {
                    rawStr = [val stringValue];
                }
            }

            if (!rawStr || rawStr.length == 0) {
                if (st.findings.count < 8) {
                    [st.findings addObject:[NSString stringWithFormat:@"%@=(RỖNG)", fullPath]];
                }
                continue;
            }

            NSString *lk = [k lowercaseString];
            BOOL isCodeOnlyKey = ([lk containsString:@"code"] && ([rawStr isEqualToString:@"+84"] || [rawStr isEqualToString:@"84"] || rawStr.length <= 5));

            NSString *candidateRaw = rawStr;
            if (!isCodeOnlyKey && rawStr.length == 9) {
                unichar firstDigit = [rawStr characterAtIndex:0];
                BOOL allDigits = ([rawStr rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound);
                if (allDigits && (firstDigit == '3' || firstDigit == '5' || firstDigit == '7' || firstDigit == '8' || firstDigit == '9')) {
                    if (!siblingDialCode || [siblingDialCode containsString:@"84"]) {
                        candidateRaw = [@"0" stringByAppendingString:rawStr];
                    }
                }
            }

            BOOL isMasked = NO;
            NSString *normPhone = isCodeOnlyKey ? @"" : [GSMOrderPayloadSniffer normalizeVNPhoneNumber:candidateRaw outIsMasked:&isMasked];
            NSString *normPath = [fullPath lowercaseString];
            BOOL isCustomerContext = ([normPath containsString:@"customer"] ||
                                      [normPath containsString:@"passenger"] ||
                                      [normPath containsString:@"receiver"] ||
                                      [normPath containsString:@"recipient"] ||
                                      [normPath containsString:@"sender"] ||
                                      [normPath containsString:@"client"] ||
                                      [normPath containsString:@"user"]);
            BOOL isDriverContext = (!isCustomerContext &&
                                    ([normPath containsString:@"driver"] ||
                                     [normPath containsString:@"biker"] ||
                                     [normPath containsString:@"shipper"] ||
                                     [normPath containsString:@"courier"]));

            if (normPhone.length > 0) {
                NSString *tagPrefix = isDriverContext ? @"[DRV]" : @"";
                if (st.findings.count < 8) {
                    [st.findings addObject:[NSString stringWithFormat:@"%@%@=%@", tagPrefix, fullPath, normPhone]];
                }
                if (isDriverContext) {
                    if (![st.driverPhones containsObject:normPhone]) {
                        [st.driverPhones addObject:normPhone];
                    }
                } else {
                    if (st.customerPhone.length == 0 &&
                        ([normPath containsString:@"customer"] || [normPath containsString:@"passenger"] || [normPath containsString:@"client"])) {
                        st.customerPhone = normPhone;
                    }
                    if (st.pickupPhone.length == 0 &&
                        (isPickStopDict || [normPath containsString:@"path[0]"] || [normPath containsString:@"sender"] || [normPath containsString:@"pickup"] || [normPath containsString:@"merchant"])) {
                        st.pickupPhone = normPhone;
                    }
                    if (st.dropoffPhone.length == 0 &&
                        (isDropStopDict || [normPath containsString:@"path[1]"] || [normPath containsString:@"receiver"] || [normPath containsString:@"recipient"] || [normPath containsString:@"dropoff"])) {
                        st.dropoffPhone = normPhone;
                    }

                    NSInteger prio = 50;
                    if ([normPath containsString:@"customer"] || [normPath containsString:@"passenger"] || [normPath containsString:@"client"]) {
                        prio = 100;
                    } else if ([normPath containsString:@"receiver"] || [normPath containsString:@"recipient"] || [normPath containsString:@"dropoff"] || isDropStopDict || [normPath containsString:@"path[1]"]) {
                        prio = 85;
                    } else if ([normPath containsString:@"sender"] || [normPath containsString:@"pickup"] || [normPath containsString:@"merchant"] || isPickStopDict || [normPath containsString:@"path[0]"]) {
                        prio = 75;
                    } else if ([normPath containsString:@"user"]) {
                        prio = 65;
                    }
                    if (prio > st.bestPriority) {
                        st.bestPriority = prio;
                        st.bestPhone = normPhone;
                    }
                }
            } else if (isMasked) {
                if (st.findings.count < 8) {
                    [st.findings addObject:[NSString stringWithFormat:@"%@[CHE]=%@", fullPath, rawStr]];
                }
            } else {
                if (st.findings.count < 8) {
                    NSString *clip = (rawStr.length > 24) ? [[rawStr substringToIndex:24] stringByAppendingString:@"..."] : rawStr;
                    [st.findings addObject:[NSString stringWithFormat:@"%@=%@", fullPath, clip]];
                }
            }
        } else if ([val isKindOfClass:[NSDictionary class]] || [val isKindOfClass:[NSArray class]]) {
            gsmWalkPhoneJSONNode(val, fullPath, depth + 1, st);
        }
    }
}

@implementation GSMOrderPayloadSniffer {
    NSLock *_lock;
    NSString *_cachedContainerPath;
    NSString *_cachedPrefsPlistPath;
    NSString *_cachedCacheDirPath;
    double _lastContainerLookupEpoch;

    NSMutableSet<NSString *> *_handledOrderIds;
    NSMutableArray<NSString *> *_handledOrderQueue;
    NSMutableDictionary<NSString *, GSMSniffedOrder *> *_parsedOrderCache;
    NSMutableArray<NSString *> *_parsedOrderLRU;
    NSMutableDictionary<NSString *, NSString *> *_fileStatCache;
    NSMutableDictionary<NSString *, NSNumber *> *_fileLastSizeMap;

    GSMSniffedOrder *_latestSniffedOrder;
    NSString *_lastNotifiedAmbushULID;
    NSString *_lastNotifiedOrderJSONId;
    double _lastHeapScanEpoch;
    double _lastDeepDirScanEpoch;
    pid_t _cachedDriverPid;
    pid_t _deniedTaskForPid;
    double _lastPidLookupEpoch;
    uint8_t *_reusableScanBuf;
    uint8_t *_reusableFileBuf;

    volatile BOOL _kqueueMonitorRunning;
    int _kqueueFd;

    // Passive diagnostic probe for Express / Partner partner_trip_id visibility across offer -> post-accept -> ARRIVED
    void (^_partnerProbeHandler)(GSMSniffedOrder *order);
    NSMutableSet<NSString *> *_seenPartnerProbeKeys;
    NSMutableArray<NSString *> *_seenPartnerProbeLRU;
    NSMutableArray<GSMSniffedOrder *> *_pendingPartnerProbes;

    // Passive GSM 3.20.0 Statistics / DriverIndexInfo acceptance_rate probe
    void (^_driverStatsProbeHandler)(double acceptanceRatePct, NSString *rankRaw, NSString *sourceTag);
    NSString *_lastDriverStatsSig;
    double _lastFreshDriverStatsEpoch;
    NSMutableArray<NSDictionary *> *_pendingDriverStatsProbes;

    // Passive customer phone / contact telemetry probe
    void (^_phoneProbeHandler)(GSMPhoneProbeEvent *event);
    NSMutableSet<NSString *> *_seenPhoneProbeKeys;
    NSMutableArray<NSString *> *_seenPhoneProbeLRU;
    NSMutableArray<GSMPhoneProbeEvent *> *_pendingPhoneProbes;
    NSMutableSet<NSString *> *_knownDriverPhones;
}

+ (instancetype)sharedSniffer {
    static GSMOrderPayloadSniffer *sInst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sInst = [[GSMOrderPayloadSniffer alloc] init];
    });
    return sInst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock               = [[NSLock alloc] init];
        _handledOrderIds    = [NSMutableSet setWithCapacity:40];
        _handledOrderQueue  = [NSMutableArray arrayWithCapacity:40];
        _parsedOrderCache   = [NSMutableDictionary dictionaryWithCapacity:24];
        _parsedOrderLRU     = [NSMutableArray arrayWithCapacity:24];
        _fileStatCache      = [NSMutableDictionary dictionaryWithCapacity:128];
        _fileLastSizeMap    = [NSMutableDictionary dictionaryWithCapacity:64];
        _deniedTaskForPid   = 0;
#ifdef GIAGOC_ULTRA_LITE
        _reusableScanBuf    = NULL;
#else
        _reusableScanBuf    = (uint8_t *)malloc(kHeapScanChunkBytes + kHeapScanOverlap + 64);
#endif
        _reusableFileBuf    = (uint8_t *)malloc(kMaxDiskTailReadBytes + 64);
        _kqueueMonitorRunning = NO;
        _kqueueFd           = -1;
        _seenPartnerProbeKeys = [NSMutableSet setWithCapacity:96];
        _seenPartnerProbeLRU  = [NSMutableArray arrayWithCapacity:96];
        _pendingPartnerProbes = [NSMutableArray arrayWithCapacity:8];
        _lastDriverStatsSig   = nil;
        _lastFreshDriverStatsEpoch = 0.0;
        _pendingDriverStatsProbes = [NSMutableArray arrayWithCapacity:4];
        _seenPhoneProbeKeys   = [NSMutableSet setWithCapacity:128];
        _seenPhoneProbeLRU    = [NSMutableArray arrayWithCapacity:128];
        _pendingPhoneProbes   = [NSMutableArray arrayWithCapacity:16];
        _knownDriverPhones    = [NSMutableSet setWithCapacity:8];
    }
    return self;
}

- (void)dealloc {
    [self stopRealtimeKernelMonitor];
    if (_reusableScanBuf) {
        free(_reusableScanBuf);
        _reusableScanBuf = NULL;
    }
    if (_reusableFileBuf) {
        free(_reusableFileBuf);
        _reusableFileBuf = NULL;
    }
}

#pragma mark - ULID Timestamp & JSON Parser

+ (BOOL)textIndicatesShopeeSellerOrBuyer:(NSString *)rawText {
    if (!rawText || rawText.length == 0) return NO;
    NSString *norm = NormalizeVNText(rawText);
    if (norm.length == 0) return NO;
    return ([norm containsString:@"shopee seller"] ||
            [norm containsString:@"shoppe seller"] ||
            [norm containsString:@"shopeeseller"] ||
            [norm containsString:@"shopee buyer"] ||
            [norm containsString:@"shoppe buyer"] ||
            [norm containsString:@"shopeebuyer"]);
}

+ (BOOL)partnerIdIndicatesShopee:(NSString *)partnerId {
    if (!partnerId || partnerId.length == 0) return NO;
    NSString *low = [partnerId.lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (low.length == 0) return NO;
    return ([low containsString:kKnownShopeePartnerUUID] ||
            [low containsString:@"shopee"]);
}

+ (double)decodeULIDTimestampEpoch:(NSString *)ulid {
    if (!isValidGSMOrderULIDString(ulid)) return 0.0;
    const char *c = [ulid UTF8String];
    uint64_t ms = 0;
    for (int i = 0; i < 10; i++) {
        int v = crockfordBase32Value(c[i]);
        if (v < 0) return 0.0;
        ms = (ms << 5) | (uint64_t)v;
    }
    double sec = (double)ms / 1000.0;
    // Sanity range: 2023-01-01 (1672531200) .. 2036-01-01 (2082758400)
    if (sec < 1672531200.0 || sec > 2082758400.0) return 0.0;
    return sec;
}

+ (NSInteger)extractFareIntegerFromValue:(id)val {
    if (!val || val == [NSNull null]) return 0;
    if ([val isKindOfClass:[NSNumber class]]) {
        double d = [(NSNumber *)val doubleValue];
        if (d >= 1000.0 && d <= 5000000.0) {
            return (NSInteger)llround(d);
        }
        return 0;
    }
    if ([val isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)val;
        NSMutableString *digits = [NSMutableString stringWithCapacity:s.length];
        for (NSUInteger i = 0; i < s.length; i++) {
            unichar ch = [s characterAtIndex:i];
            if (ch >= '0' && ch <= '9') {
                [digits appendFormat:@"%C", ch];
            }
        }
        if (digits.length >= 4 && digits.length <= 7) {
            NSInteger v = [digits integerValue];
            if (v >= 1000 && v <= 5000000) return v;
        }
    }
    return 0;
}

+ (GSMSniffedOrder *)parseOrderFromJSONDictionary:(NSDictionary *)rootDict
                                        sourceTag:(NSString *)sourceTag {
    if (![rootDict isKindOfClass:[NSDictionary class]]) return nil;

    NSDictionary *d = rootDict;
    if ([rootDict[@"data"] isKindOfClass:[NSDictionary class]]) {
        NSDictionary *inner = (NSDictionary *)rootDict[@"data"];
        if (inner[@"id"] || inner[@"path"] || inner[@"service"] ||
            inner[@"orders"] || inner[@"group_data"] || inner[@"groupData"] ||
            inner[@"shuttle_path"] || inner[@"shuttlePath"] || inner[@"fee_data"] || inner[@"feeData"]) {
            d = inner;
        }
    }

    // Support MDModels.GroupOrder (Express 2H / Grouped Food: group_data, orders[], fee_data, shuttle_path[])
    NSDictionary *groupDataDict = [d[@"group_data"] isKindOfClass:[NSDictionary class]]
        ? d[@"group_data"]
        : ([d[@"groupData"] isKindOfClass:[NSDictionary class]] ? d[@"groupData"] : nil);
    NSArray *ordersArr = [d[@"orders"] isKindOfClass:[NSArray class]] ? d[@"orders"] : nil;
    if (!ordersArr && groupDataDict && [groupDataDict[@"orders"] isKindOfClass:[NSArray class]]) {
        ordersArr = groupDataDict[@"orders"];
    }
    NSDictionary *firstSubOrder = (ordersArr.count > 0 && [ordersArr.firstObject isKindOfClass:[NSDictionary class]])
        ? (NSDictionary *)ordersArr.firstObject
        : nil;
    NSDictionary *lastSubOrder = (ordersArr.count > 0 && [ordersArr.lastObject isKindOfClass:[NSDictionary class]])
        ? (NSDictionary *)ordersArr.lastObject
        : firstSubOrder;
    BOOL isGroup = (groupDataDict != nil || ordersArr.count > 0 ||
                    [d[@"shuttle_path"] isKindOfClass:[NSArray class]] ||
                    [d[@"shuttlePath"] isKindOfClass:[NSArray class]] ||
                    ([d[@"is_group_order"] respondsToSelector:@selector(boolValue)] && [d[@"is_group_order"] boolValue]));

    NSString *orderId = [d[@"id"] isKindOfClass:[NSString class]] ? d[@"id"] : nil;
    if (!isValidGSMOrderULIDString(orderId) && [d[@"order_id"] isKindOfClass:[NSString class]]) {
        orderId = d[@"order_id"];
    }
    if (!isValidGSMOrderULIDString(orderId) && groupDataDict) {
        if ([groupDataDict[@"id"] isKindOfClass:[NSString class]]) orderId = groupDataDict[@"id"];
        else if ([groupDataDict[@"group_id"] isKindOfClass:[NSString class]]) orderId = groupDataDict[@"group_id"];
    }
    if (!isValidGSMOrderULIDString(orderId) && firstSubOrder) {
        if ([firstSubOrder[@"id"] isKindOfClass:[NSString class]]) orderId = firstSubOrder[@"id"];
    }
    if (!isValidGSMOrderULIDString(orderId)) {
        return nil;
    }

    NSDictionary *serviceDict = [d[@"service"] isKindOfClass:[NSDictionary class]] ? d[@"service"] : nil;
    if (!serviceDict && groupDataDict && [groupDataDict[@"service"] isKindOfClass:[NSDictionary class]]) {
        serviceDict = groupDataDict[@"service"];
    }
    if (!serviceDict && firstSubOrder && [firstSubOrder[@"service"] isKindOfClass:[NSDictionary class]]) {
        serviceDict = firstSubOrder[@"service"];
    }

    NSArray *pathArr = [d[@"path"] isKindOfClass:[NSArray class]] ? d[@"path"] : nil;
    if (!pathArr && [d[@"shuttle_path"] isKindOfClass:[NSArray class]]) {
        pathArr = d[@"shuttle_path"];
    }
    if (!pathArr && [d[@"shuttlePath"] isKindOfClass:[NSArray class]]) {
        pathArr = d[@"shuttlePath"];
    }
    if (!pathArr && [d[@"shuttle_path_info"] isKindOfClass:[NSArray class]]) {
        pathArr = d[@"shuttle_path_info"];
    }
    if (!pathArr && [d[@"shuttlePathInfo"] isKindOfClass:[NSArray class]]) {
        pathArr = d[@"shuttlePathInfo"];
    }
    if (!pathArr && groupDataDict) {
        if ([groupDataDict[@"shuttle_path"] isKindOfClass:[NSArray class]]) pathArr = groupDataDict[@"shuttle_path"];
        else if ([groupDataDict[@"shuttlePath"] isKindOfClass:[NSArray class]]) pathArr = groupDataDict[@"shuttlePath"];
        else if ([groupDataDict[@"shuttle_path_info"] isKindOfClass:[NSArray class]]) pathArr = groupDataDict[@"shuttle_path_info"];
        else if ([groupDataDict[@"shuttlePathInfo"] isKindOfClass:[NSArray class]]) pathArr = groupDataDict[@"shuttlePathInfo"];
        else if ([groupDataDict[@"path"] isKindOfClass:[NSArray class]]) pathArr = groupDataDict[@"path"];
    }
    if ((!pathArr || pathArr.count == 0) && firstSubOrder) {
        NSMutableArray *combinedSubPath = [NSMutableArray arrayWithCapacity:4];
        NSArray *firstPath = [firstSubOrder[@"path"] isKindOfClass:[NSArray class]] ? firstSubOrder[@"path"] : nil;
        if (firstPath.count > 0) {
            [combinedSubPath addObject:firstPath.firstObject];
        }
        NSArray *lastPath = [lastSubOrder[@"path"] isKindOfClass:[NSArray class]] ? lastSubOrder[@"path"] : nil;
        if (lastPath.count > 1) {
            [combinedSubPath addObject:lastPath.lastObject];
        } else if (firstPath.count > 1) {
            [combinedSubPath addObject:firstPath.lastObject];
        }
        if (combinedSubPath.count > 0) {
            pathArr = combinedSubPath;
        }
    }

    NSDictionary *feeDict = [d[@"fee"] isKindOfClass:[NSDictionary class]] ? d[@"fee"] : nil;
    if (!feeDict && [d[@"fee_data"] isKindOfClass:[NSArray class]] == NO && [d[@"fee_data"] isKindOfClass:[NSDictionary class]]) {
        feeDict = d[@"fee_data"];
    }
    if (!feeDict && [d[@"feeData"] isKindOfClass:[NSDictionary class]]) {
        feeDict = d[@"feeData"];
    }
    if (!feeDict && groupDataDict) {
        if ([groupDataDict[@"fee"] isKindOfClass:[NSDictionary class]]) feeDict = groupDataDict[@"fee"];
        else if ([groupDataDict[@"fee_data"] isKindOfClass:[NSDictionary class]]) feeDict = groupDataDict[@"fee_data"];
        else if ([groupDataDict[@"feeData"] isKindOfClass:[NSDictionary class]]) feeDict = groupDataDict[@"feeData"];
    }
    if (!feeDict && ordersArr.count == 1 && firstSubOrder && [firstSubOrder[@"fee"] isKindOfClass:[NSDictionary class]]) {
        feeDict = firstSubOrder[@"fee"];
    }

    // Must be an actual Order / GroupOrder object (not a bare Path stop or sub-object)
    if (!serviceDict && !pathArr && !feeDict && !ordersArr) {
        return nil;
    }

    GSMSniffedOrder *ord = [[GSMSniffedOrder alloc] init];
    ord.orderId          = orderId;
    ord.isGroupOrder     = isGroup;
    ord.sniffSourceTag   = sourceTag ?: @"JSON";
    ord.sniffedAtEpoch   = [[NSDate date] timeIntervalSince1970];

    // 1. Classify Service Type (Bike / Express vs Green Food)
    // CRITICAL: Check service.service_type & service.display_name FIRST!
    // (In Express orders, express_detail.package_types can contain {"id":"food","title":"Thức ăn"},
    // and Express SameDay / 2H Shopee combos can have placeholder empty food_detail objects — NEVER misclassify Express as Food!)
    NSString *svcTypeRaw = [serviceDict[@"service_type"] isKindOfClass:[NSString class]] ? serviceDict[@"service_type"] : @"";
    NSString *svcDispRaw = [serviceDict[@"display_name"] isKindOfClass:[NSString class]] ? serviceDict[@"display_name"] : @"";
    if (svcTypeRaw.length == 0 && [d[@"service_type"] isKindOfClass:[NSString class]]) {
        svcTypeRaw = d[@"service_type"];
    }
    if (svcTypeRaw.length == 0 && groupDataDict && [groupDataDict[@"service_type"] isKindOfClass:[NSString class]]) {
        svcTypeRaw = groupDataDict[@"service_type"];
    }
    if (svcDispRaw.length == 0 && groupDataDict && [groupDataDict[@"display_name"] isKindOfClass:[NSString class]]) {
        svcDispRaw = groupDataDict[@"display_name"];
    }
    // Scan all sub-orders in GroupOrder if top-level/firstSubOrder omitted service_type or display_name
    if ((svcTypeRaw.length == 0 || svcDispRaw.length == 0) && ordersArr.count > 0) {
        for (id subObj in ordersArr) {
            if (![subObj isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *subSvc = [subObj[@"service"] isKindOfClass:[NSDictionary class]] ? subObj[@"service"] : nil;
            if (svcTypeRaw.length == 0 && [subSvc[@"service_type"] isKindOfClass:[NSString class]] && [(NSString *)subSvc[@"service_type"] length] > 0) {
                svcTypeRaw = subSvc[@"service_type"];
            }
            if (svcDispRaw.length == 0 && [subSvc[@"display_name"] isKindOfClass:[NSString class]] && [(NSString *)subSvc[@"display_name"] length] > 0) {
                svcDispRaw = subSvc[@"display_name"];
            }
            if (svcTypeRaw.length > 0 && svcDispRaw.length > 0) break;
        }
    }
    ord.serviceTypeRaw     = svcTypeRaw;
    ord.serviceDisplayName = svcDispRaw;

    NSString *normType = NormalizeVNText(svcTypeRaw);
    NSString *normDisp = NormalizeVNText(svcDispRaw);

    BOOL hasExpressDetailObj = ([d[@"express_detail"] isKindOfClass:[NSDictionary class]] && [(NSDictionary *)d[@"express_detail"] count] > 0);
    if (!hasExpressDetailObj && ordersArr.count > 0) {
        for (id subObj in ordersArr) {
            if ([subObj isKindOfClass:[NSDictionary class]] &&
                [subObj[@"express_detail"] isKindOfClass:[NSDictionary class]] &&
                [(NSDictionary *)subObj[@"express_detail"] count] > 0) {
                hasExpressDetailObj = YES;
                break;
            }
        }
    }

    BOOL explicitExpress = ([normType containsString:@"express"] ||
                            [normType containsString:@"sameday"] ||
                            [normType containsString:@"same day"] ||
                            [normType containsString:@"truck"] ||
                            ([normType containsString:@"delivery"] && ![normType containsString:@"food"]) ||
                            [normDisp containsString:@"express"] ||
                            [normDisp containsString:@"sameday"] ||
                            [normDisp containsString:@"same day"] ||
                            [normDisp containsString:@"trong ngay"] ||
                            [normDisp containsString:@"sieu toc"] ||
                            [normDisp containsString:@"hoa toc"] ||
                            [normDisp containsString:@"giao nhanh"] ||
                            [normDisp containsString:@"giao hang"] ||
                            [normDisp containsString:@"gui hang"] ||
                            [normDisp containsString:@"dong gia"] ||
                            [normDisp containsString:@"combo"] ||
                            [normDisp containsString:@"shopee"] ||
                            [normDisp containsString:@"don ghep"] ||
                            [normDisp containsString:@"chuyen ghep"] ||
                            [normDisp containsString:@"gom don"] ||
                            [normDisp containsString:@"1h"] ||
                            [normDisp containsString:@"2h"] ||
                            [normDisp containsString:@"4h"] ||
                            hasExpressDetailObj);

    BOOL explicitPassenger = (!explicitExpress &&
                              ([normType containsString:@"bike"] ||
                               [normType containsString:@"ride"] ||
                               [normType containsString:@"taxi"] ||
                               [normType containsString:@"car"] ||
                               [normType containsString:@"shuttle"] ||
                               [normType containsString:@"share"] ||
                               [normDisp containsString:@"bike"] ||
                               [normDisp containsString:@"tiet kiem"] ||
                               [normDisp containsString:@"uu tien"] ||
                               [normDisp containsString:@"cho khach"] ||
                               [normDisp containsString:@"xe may"] ||
                               [normDisp containsString:@"taxi"] ||
                               [normDisp containsString:@"car"]));

    BOOL explicitNonFood = (explicitExpress || explicitPassenger);

    BOOL (^isPopulatedFoodDetail)(id) = ^BOOL(id rawFD) {
        if (![rawFD isKindOfClass:[NSDictionary class]]) return NO;
        NSDictionary *fd = (NSDictionary *)rawFD;
        if (fd.count == 0) return NO;
        for (NSString *k in @[@"cart_id", @"mc_id", @"code", @"food_delivery_type"]) {
            if ([fd[k] isKindOfClass:[NSString class]] && [(NSString *)fd[k] length] > 0) return YES;
        }
        if ([fd[@"cart"] isKindOfClass:[NSDictionary class]] && [(NSDictionary *)fd[@"cart"] count] > 0) return YES;
        if ([fd[@"merchant_detail"] isKindOfClass:[NSDictionary class]]) {
            NSDictionary *md = (NSDictionary *)fd[@"merchant_detail"];
            if (([md[@"name"] isKindOfClass:[NSString class]] && [(NSString *)md[@"name"] length] > 0) ||
                ([md[@"id"] isKindOfClass:[NSString class]] && [(NSString *)md[@"id"] length] > 0)) {
                return YES;
            }
        }
        return NO;
    };

    BOOL hasFoodDetailObj = isPopulatedFoodDetail(d[@"food_detail"]) ||
                            ([d[@"food_fee"] isKindOfClass:[NSDictionary class]] && [(NSDictionary *)d[@"food_fee"] count] > 0) ||
                            ([d[@"is_food_delivery"] respondsToSelector:@selector(boolValue)] && [d[@"is_food_delivery"] boolValue]) ||
                            (firstSubOrder && isPopulatedFoodDetail(firstSubOrder[@"food_detail"]));

    BOOL explicitFood = ([normType containsString:@"food"] ||
                         [normDisp containsString:@"food"] ||
                         [normDisp containsString:@"xanh ngon"] ||
                         [normDisp containsString:@"sm ngon"] ||
                         [normDisp containsString:@"do an"] ||
                         (!explicitNonFood && hasFoodDetailObj));

    if (explicitFood) {
        ord.isGreenFood       = YES;
        ord.isPassengerBike   = NO;
        ord.isExpressDelivery = NO;
        ord.isBikeOrExpress   = NO;
        if (ord.serviceDisplayName.length == 0) ord.serviceDisplayName = @"Green Food";
    } else if (explicitExpress) {
        ord.isGreenFood       = NO;
        ord.isPassengerBike   = NO;
        ord.isExpressDelivery = YES;
        ord.isBikeOrExpress   = YES;
        if (ord.serviceDisplayName.length == 0) {
            ord.serviceDisplayName = isGroup ? @"Express Ghép" : @"Green Express";
        }
    } else if (explicitPassenger) {
        ord.isGreenFood       = NO;
        ord.isPassengerBike   = YES;
        ord.isExpressDelivery = NO;
        ord.isBikeOrExpress   = YES;
        if (ord.serviceDisplayName.length == 0) {
            ord.serviceDisplayName = @"Green Bike";
        }
    } else {
        // Unknown service_type -> group orders default to Express delivery; non-group non-food defaults to Passenger Bike
        ord.isGreenFood       = hasFoodDetailObj;
        BOOL isOtherNonFood   = !hasFoodDetailObj && (svcTypeRaw.length > 0 || svcDispRaw.length > 0 || isGroup);
        ord.isExpressDelivery = isOtherNonFood && isGroup;
        ord.isPassengerBike   = isOtherNonFood && !isGroup;
        ord.isBikeOrExpress   = isOtherNonFood;
        if (ord.isBikeOrExpress && ord.serviceDisplayName.length == 0) {
            ord.serviceDisplayName = isGroup ? @"Express Ghép" : @"Green Bike";
        }
    }

    // 2. Extract Exact Pre-Discount Original Fare VND (fee.total_fee FIRST, fallback to total_pay+discount -> total_pay -> base_fee)
    // Xanh SM Driver popup ALWAYS displays fee.total_fee_display (original fare before promo voucher);
    // fee.total_pay is the post-discount amount collected from customer (can be < total_fee or even 0 on 100% voucher).
    // When customer does NOT apply a voucher, total_fee == total_pay (and if an endpoint omits total_fee, fallback cleanly to total_pay).
    NSDictionary *fb   = [feeDict[@"fee_breakdown"] isKindOfClass:[NSDictionary class]] ? feeDict[@"fee_breakdown"] : nil;
    NSInteger totalFee = [self extractFareIntegerFromValue:feeDict[@"total_fee"]];
    if (totalFee <= 0) totalFee = [self extractFareIntegerFromValue:feeDict[@"total_fee_display"]];
    if (totalFee <= 0) totalFee = [self extractFareIntegerFromValue:d[@"total_fee"]];
    if (totalFee <= 0) totalFee = [self extractFareIntegerFromValue:d[@"total_fee_display"]];

    NSInteger totalPay = [self extractFareIntegerFromValue:feeDict[@"total_pay"]];
    if (totalPay <= 0) totalPay = [self extractFareIntegerFromValue:feeDict[@"total_pay_display"]];
    if (totalPay <= 0) totalPay = [self extractFareIntegerFromValue:feeDict[@"display"]];
    if (totalPay <= 0) totalPay = [self extractFareIntegerFromValue:feeDict[@"driver_receive"]];
    if (totalPay <= 0) totalPay = [self extractFareIntegerFromValue:feeDict[@"amount"]];
    if (totalPay <= 0) totalPay = [self extractFareIntegerFromValue:d[@"total_pay"]];
    if (totalPay <= 0) totalPay = [self extractFareIntegerFromValue:d[@"total_pay_display"]];

    NSInteger baseFee = [self extractFareIntegerFromValue:fb[@"base_fee"]];
    if (baseFee <= 0) baseFee = [self extractFareIntegerFromValue:fb[@"base_fee_display"]];

    // Parse voucher discount in VND (avoid fb[@"discount"] float percentage like 10.902813; use VND fields >= 1000)
    NSInteger discountVND = [self extractFareIntegerFromValue:feeDict[@"total_discount"]];
    if (discountVND <= 0) discountVND = [self extractFareIntegerFromValue:feeDict[@"total_discount_display"]];
    if (discountVND <= 0) discountVND = [self extractFareIntegerFromValue:fb[@"discount_display"]];

    if ((totalFee <= 0 || totalPay <= 0) && ordersArr.count > 0) {
        NSInteger sumFee = 0;
        NSInteger sumPay = 0;
        NSInteger sumDisc = 0;
        for (id subItem in ordersArr) {
            if (![subItem isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *subFee = [subItem[@"fee"] isKindOfClass:[NSDictionary class]] ? subItem[@"fee"] : nil;
            if (!subFee) continue;
            NSDictionary *subFB = [subFee[@"fee_breakdown"] isKindOfClass:[NSDictionary class]] ? subFee[@"fee_breakdown"] : nil;

            NSInteger sf = [self extractFareIntegerFromValue:subFee[@"total_fee"]];
            if (sf <= 0) sf = [self extractFareIntegerFromValue:subFee[@"total_fee_display"]];
            NSInteger sp = [self extractFareIntegerFromValue:subFee[@"total_pay"]];
            if (sp <= 0) sp = [self extractFareIntegerFromValue:subFee[@"total_pay_display"]];
            NSInteger sd = [self extractFareIntegerFromValue:subFee[@"total_discount"]];
            if (sd <= 0) sd = [self extractFareIntegerFromValue:subFee[@"total_discount_display"]];
            if (sd <= 0) sd = [self extractFareIntegerFromValue:subFB[@"discount_display"]];

            if (sf <= 0 && sp >= 1000 && sd >= 1000 && (sp + sd) <= 5000000) {
                sf = sp + sd;
            }
            if (sf <= 0) sf = sp;
            if (sp <= 0) sp = sf;

            if (sf >= 1000) sumFee += sf;
            if (sp >= 1000) sumPay += sp;
            if (sd >= 1000) sumDisc += sd;
        }
        if (totalFee <= 0 && sumFee >= 5000) {
            totalFee = sumFee;
        }
        if (totalPay <= 0 && sumPay >= 5000) {
            totalPay = sumPay;
        }
        if (discountVND <= 0 && sumDisc >= 1000) {
            discountVND = sumDisc;
        }
    }

    // If an endpoint omitted total_fee but provided total_pay + total_discount, reconstruct original pre-discount fare
    if (totalFee <= 0 && totalPay >= 1000 && discountVND >= 1000 && (totalPay + discountVND) <= 5000000) {
        totalFee = totalPay + discountVND;
    }

    NSInteger resolvedOriginal = (totalFee >= 5000) ? totalFee : ((totalPay >= 5000) ? totalPay : baseFee);
    NSInteger resolvedPay      = (totalPay >= 5000) ? totalPay : resolvedOriginal;
    ord.originalFareVND = resolvedOriginal;
    ord.totalFeeVND     = resolvedOriginal;
    ord.totalPayVND     = resolvedPay;
    ord.baseFeeVND      = (baseFee >= 5000) ? baseFee : resolvedOriginal;

    BOOL hasExplicitTotalPayField = (feeDict[@"total_pay"] != nil && feeDict[@"total_pay"] != [NSNull null]) ||
                                    (feeDict[@"total_pay_display"] != nil && feeDict[@"total_pay_display"] != [NSNull null]);
    if (discountVND >= 1000) {
        ord.discountVND = discountVND;
    } else if (totalFee >= 5000 && hasExplicitTotalPayField && totalFee > totalPay) {
        ord.discountVND = totalFee - totalPay;
    } else {
        ord.discountVND = 0;
    }

    // 3. Extract Delivery Distance (km) & Driver->Pickup Distance (km)
    // Verified from GSM 3.21.1 MDModels & MDOrderBusiness:
    // - Delivery distance: delivery_distance / delivery_distance_display / distance / group_data.group_distance (km; meters if > 120)
    // - Approach distance: trip_data.estimate_distance_arrival / distance_to_pickup / pickup_distance (km; meters if > 25)
    double (^normalizeDistKmWithMeterCutoff)(id, double) = ^double(id rawVal, double meterCutoff) {
        if (!rawVal || [rawVal isKindOfClass:[NSNull class]]) return 0.0;
        double v = 0.0;
        if ([rawVal isKindOfClass:[NSNumber class]]) {
            v = [rawVal doubleValue];
        } else if ([rawVal isKindOfClass:[NSString class]]) {
            NSString *s = [[(NSString *)rawVal lowercaseString] stringByReplacingOccurrencesOfString:@"," withString:@"."];
            BOOL explicitMeters = ([s containsString:@" m"] || [s hasSuffix:@"m"]) && ![s containsString:@"km"];
            v = [s doubleValue];
            if (explicitMeters && v >= 10.0 && v <= 200000.0) {
                v /= 1000.0;
                return (v >= 0.01 && v < 200.0) ? v : 0.0;
            }
        } else {
            return 0.0;
        }
        if (!isfinite(v) || v <= 0.0) return 0.0;
        if (v > meterCutoff && v <= 200000.0) {
            v /= 1000.0; // Defensive normalization when an endpoint returns meters instead of km
        }
        return (v >= 0.01 && v < 200.0) ? v : 0.0;
    };
    double (^normalizeDeliveryDistKm)(id) = ^double(id rawVal) { return normalizeDistKmWithMeterCutoff(rawVal, 120.0); };
    double (^normalizePickupDistKm)(id)   = ^double(id rawVal) { return normalizeDistKmWithMeterCutoff(rawVal, 25.0); };

    NSDictionary *topTripData = [d[@"trip_data"] isKindOfClass:[NSDictionary class]] ? d[@"trip_data"] : nil;
    NSDictionary *grpTripData = (groupDataDict && [groupDataDict[@"trip_data"] isKindOfClass:[NSDictionary class]])
        ? groupDataDict[@"trip_data"]
        : nil;

    NSArray *delivCandidates = @[
        d[@"delivery_distance"] ?: [NSNull null],
        d[@"delivery_distance_display"] ?: [NSNull null],
        d[@"distance"] ?: [NSNull null],
        (topTripData ? (topTripData[@"delivery_distance"] ?: [NSNull null]) : [NSNull null]),
        (topTripData ? (topTripData[@"distance"] ?: [NSNull null]) : [NSNull null]),
        (groupDataDict ? (groupDataDict[@"group_distance"] ?: [NSNull null]) : [NSNull null]),
        (groupDataDict ? (groupDataDict[@"delivery_distance"] ?: [NSNull null]) : [NSNull null]),
        (groupDataDict ? (groupDataDict[@"distance"] ?: [NSNull null]) : [NSNull null]),
        (groupDataDict ? (groupDataDict[@"total_distance"] ?: [NSNull null]) : [NSNull null])
    ];
    double delivKm = 0.0;
    for (id candVal in delivCandidates) {
        double km = normalizeDeliveryDistKm(candVal);
        if (km > 0.0) {
            delivKm = km;
            break;
        }
    }
    if (delivKm > 0.0) {
        ord.serverDistanceKm = delivKm;
    } else if (ordersArr.count > 0) {
        double sumKm = 0.0;
        for (id subItem in ordersArr) {
            if ([subItem isKindOfClass:[NSDictionary class]]) {
                id subDist = subItem[@"delivery_distance"] ?: subItem[@"distance"];
                double skm = normalizeDeliveryDistKm(subDist);
                if (skm > 0.0 && skm < 100.0) sumKm += skm;
            }
        }
        if (sumKm >= 0.01 && sumKm < 200.0) {
            ord.serverDistanceKm = sumKm;
        }
    }

    // Extract Driver -> Pickup approach distance (pickupDistanceKm)
    double pickupKm = 0.0;
    NSArray *pickupCandidates = @[
        topTripData[@"estimate_distance_arrival"] ?: [NSNull null],
        grpTripData[@"estimate_distance_arrival"] ?: [NSNull null],
        d[@"distance_to_pickup"] ?: [NSNull null],
        (topTripData ? (topTripData[@"distance_to_pickup"] ?: [NSNull null]) : [NSNull null]),
        (grpTripData ? (grpTripData[@"distance_to_pickup"] ?: [NSNull null]) : [NSNull null]),
        d[@"pickup_distance"] ?: [NSNull null],
        (groupDataDict ? (groupDataDict[@"pickup_distance"] ?: [NSNull null]) : [NSNull null]),
        d[@"estimate_distance_arrival"] ?: [NSNull null],
        (firstSubOrder ? (firstSubOrder[@"distance_to_pickup"] ?: [NSNull null]) : [NSNull null]),
        (firstSubOrder ? (firstSubOrder[@"pickup_distance"] ?: [NSNull null]) : [NSNull null])
    ];
    for (id candVal in pickupCandidates) {
        double km = normalizePickupDistKm(candVal);
        if (km > 0.0) {
            pickupKm = km;
            break;
        }
    }
    if (pickupKm <= 0.0 && firstSubOrder && [firstSubOrder[@"trip_data"] isKindOfClass:[NSDictionary class]]) {
        pickupKm = normalizePickupDistKm(firstSubOrder[@"trip_data"][@"estimate_distance_arrival"]);
    }
    if (pickupKm <= 0.0) {
        NSArray *dispDrivers = [topTripData[@"dispatch_drivers"] isKindOfClass:[NSArray class]]
            ? topTripData[@"dispatch_drivers"]
            : ([grpTripData[@"dispatch_drivers"] isKindOfClass:[NSArray class]] ? grpTripData[@"dispatch_drivers"] : nil);
        for (id drvObj in dispDrivers) {
            if ([drvObj isKindOfClass:[NSDictionary class]]) {
                double km = normalizePickupDistKm(drvObj[@"estimate_distance_arrival"]);
                if (km > 0.0) {
                    pickupKm = km;
                    break;
                }
            }
        }
    }
    if (pickupKm > 0.0) {
        ord.pickupDistanceKm = pickupKm;
    }

    // 4. Extract Pickup & Dropoff Stops from path[] / shuttle_path[]
    if (pathArr.count > 0) {
        BOOL foundPickup  = NO;
        BOOL foundDropoff = NO;
        for (id item in pathArr) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *p = (NSDictionary *)item;
            NSString *pType = [p[@"type"] isKindOfClass:[NSString class]] ? [p[@"type"] uppercaseString] : @"";
            NSString *name  = [p[@"name"] isKindOfClass:[NSString class]] ? p[@"name"] : @"";
            NSString *sAddr = [p[@"short_address"] isKindOfClass:[NSString class]] ? p[@"short_address"] : @"";
            NSString *fAddr = [p[@"address"] isKindOfClass:[NSString class]] ? p[@"address"] : @"";
            NSString *note  = [p[@"address_note"] isKindOfClass:[NSString class]] ? p[@"address_note"] : @"";

            id rawLat = p[@"latitude"] ?: p[@"lat"];
            id rawLng = p[@"longitude"] ?: p[@"lng"];
            double lat = [rawLat respondsToSelector:@selector(doubleValue)] ? [rawLat doubleValue] : 0.0;
            double lng = [rawLng respondsToSelector:@selector(doubleValue)] ? [rawLng doubleValue] : 0.0;
            BOOL validCoord = (lat >= 8.0 && lat <= 24.0 && lng >= 102.0 && lng <= 110.5);

            if (!foundPickup && ([pType containsString:@"PICK"] || (!foundPickup && ![pType containsString:@"DROP"] && ![pType containsString:@"END"]))) {
                foundPickup            = YES;
                ord.pickupName         = name;
                ord.pickupShortAddress = sAddr;
                ord.pickupFullAddress  = fAddr;
                ord.pickupNote         = note;
                if (validCoord) {
                    ord.hasPickupCoords = YES;
                    ord.pickupLat       = lat;
                    ord.pickupLng       = lng;
                }
            } else if ([pType containsString:@"DROP"] || [pType containsString:@"END"] || (foundPickup && (sAddr.length > 0 || fAddr.length > 0 || validCoord))) {
                // For GroupOrder shuttle_path with multiple stops, keep updating Dropoff to the final destination stop
                if (!foundDropoff || isGroup) {
                    foundDropoff            = YES;
                    ord.dropoffName         = name;
                    ord.dropoffShortAddress = sAddr;
                    ord.dropoffFullAddress  = fAddr;
                    ord.dropoffNote         = note;
                    if (validCoord) {
                        ord.hasDropoffCoords = YES;
                        ord.dropoffLat       = lat;
                        ord.dropoffLng       = lng;
                    }
                }
            }
        }
    }

    // 4B. Aggregate ALL Delivery Notes (address_note, note, instructions[]) and Stop Addresses across Single & GroupOrder sub-orders!
    // CRITICAL: In MDModels.GroupOrder (Express 2H / SameDay), group_data.shuttle_path[] omits address_note;
    // the actual "TX đến Nhà Thuốc Long Châu..." note is stored inside orders[k].path[i].address_note!
    NSMutableArray<NSString *> *noteParts = [NSMutableArray arrayWithCapacity:6];
    NSMutableArray<NSString *> *addrParts = [NSMutableArray arrayWithCapacity:8];
    NSMutableArray<NSString *> *nameParts = [NSMutableArray arrayWithCapacity:6];

    void (^appendUniqueStr)(NSMutableArray<NSString *> *, id) = ^(NSMutableArray<NSString *> *arr, id rawVal) {
        if (![rawVal isKindOfClass:[NSString class]]) return;
        NSString *trimmed = [(NSString *)rawVal stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length > 0 && ![arr containsObject:trimmed]) {
            [arr addObject:trimmed];
        }
    };

    void (^collectContactNamesFromDict)(NSDictionary *) = ^(NSDictionary *dict) {
        if (![dict isKindOfClass:[NSDictionary class]]) return;
        for (NSString *nk in @[@"name", @"full_name", @"fullName", @"contact_name", @"contactName",
                               @"sender_name", @"senderName", @"receiver_name", @"receiverName",
                               @"recipient_name", @"recipientName", @"user_name", @"customer_name"]) {
            appendUniqueStr(nameParts, dict[nk]);
        }
        for (NSString *subK in @[@"contact", @"sender", @"receiver", @"recipient", @"customer", @"user"]) {
            id subObj = dict[subK];
            if ([subObj isKindOfClass:[NSDictionary class]]) {
                NSDictionary *sd = (NSDictionary *)subObj;
                appendUniqueStr(nameParts, sd[@"name"]);
                appendUniqueStr(nameParts, sd[@"full_name"]);
                appendUniqueStr(nameParts, sd[@"fullName"]);
            } else if ([subObj isKindOfClass:[NSString class]]) {
                appendUniqueStr(nameParts, subObj);
            }
        }
    };

    void (^collectStopsBlock)(id) = ^(id maybeStops) {
        if (![maybeStops isKindOfClass:[NSArray class]]) return;
        for (id stopObj in (NSArray *)maybeStops) {
            if (![stopObj isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *sp = (NSDictionary *)stopObj;
            NSString *spType = [sp[@"type"] isKindOfClass:[NSString class]] ? [sp[@"type"] uppercaseString] : @"";
            NSString *spNote = [sp[@"address_note"] isKindOfClass:[NSString class]] ? sp[@"address_note"] : ([sp[@"note"] isKindOfClass:[NSString class]] ? sp[@"note"] : @"");
            appendUniqueStr(noteParts, spNote);
            appendUniqueStr(noteParts, sp[@"note"]);
            appendUniqueStr(noteParts, sp[@"delivery_note"]);
            appendUniqueStr(noteParts, sp[@"sender_note"]);
            appendUniqueStr(noteParts, sp[@"recipient_note"]);
            appendUniqueStr(noteParts, sp[@"partner_note"]);
            appendUniqueStr(noteParts, sp[@"remark"]);
            if (spNote.length > 0) {
                if (ord.pickupNote.length == 0 && ([spType containsString:@"PICK"] || ord.dropoffNote.length == 0)) {
                    ord.pickupNote = spNote;
                } else if (ord.dropoffNote.length == 0 && ([spType containsString:@"DROP"] || [spType containsString:@"END"] || [spType containsString:@"RETURN"])) {
                    ord.dropoffNote = spNote;
                }
            }
            NSString *spName = [sp[@"name"] isKindOfClass:[NSString class]] ? sp[@"name"] : @"";
            if (spName.length == 0 && [sp[@"contact"] isKindOfClass:[NSDictionary class]]) {
                id cn = ((NSDictionary *)sp[@"contact"])[@"name"];
                if ([cn isKindOfClass:[NSString class]]) spName = cn;
            }
            if (spName.length > 0) {
                if (ord.pickupName.length == 0 && [spType containsString:@"PICK"]) {
                    ord.pickupName = spName;
                } else if (ord.dropoffName.length == 0 && ([spType containsString:@"DROP"] || [spType containsString:@"END"])) {
                    ord.dropoffName = spName;
                }
            }
            collectContactNamesFromDict(sp);
            appendUniqueStr(addrParts, sp[@"name"]);
            appendUniqueStr(addrParts, sp[@"short_address"]);
            appendUniqueStr(addrParts, sp[@"address"]);
        }
    };

    void (^collectInstructionsBlock)(id) = ^(id maybeInst) {
        if (![maybeInst isKindOfClass:[NSArray class]]) return;
        for (id instObj in (NSArray *)maybeInst) {
            if ([instObj isKindOfClass:[NSString class]]) {
                appendUniqueStr(noteParts, instObj);
            } else if ([instObj isKindOfClass:[NSDictionary class]]) {
                NSDictionary *instDict = (NSDictionary *)instObj;
                appendUniqueStr(noteParts, instDict[@"note"]);
                id contentVal = instDict[@"content"];
                if ([contentVal isKindOfClass:[NSString class]]) {
                    appendUniqueStr(noteParts, contentVal);
                } else if ([contentVal isKindOfClass:[NSArray class]]) {
                    for (id cLine in (NSArray *)contentVal) {
                        appendUniqueStr(noteParts, cLine);
                    }
                }
            }
        }
    };

    collectStopsBlock(d[@"path"]);
    collectStopsBlock(d[@"shuttle_path"]);
    collectStopsBlock(d[@"shuttlePath"]);
    if (groupDataDict) {
        collectStopsBlock(groupDataDict[@"path"]);
        collectStopsBlock(groupDataDict[@"shuttle_path"]);
        collectStopsBlock(groupDataDict[@"shuttlePath"]);
        appendUniqueStr(noteParts, groupDataDict[@"note"]);
        appendUniqueStr(noteParts, groupDataDict[@"address_note"]);
        collectInstructionsBlock(groupDataDict[@"instructions"]);
    }
    appendUniqueStr(noteParts, d[@"note"]);
    appendUniqueStr(noteParts, d[@"address_note"]);
    collectInstructionsBlock(d[@"instructions"]);

    if ([d[@"express_detail"] isKindOfClass:[NSDictionary class]]) {
        NSDictionary *expDet = d[@"express_detail"];
        appendUniqueStr(noteParts, expDet[@"note"]);
        appendUniqueStr(noteParts, expDet[@"address_note"]);
        collectInstructionsBlock(expDet[@"instructions"]);
    }

    NSMutableArray<NSString *> *subIds = [NSMutableArray arrayWithCapacity:4];
    if (ordersArr.count > 0) {
        for (id subObj in ordersArr) {
            if (![subObj isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *subOrd = (NSDictionary *)subObj;
            NSString *sid = [subOrd[@"id"] isKindOfClass:[NSString class]] ? subOrd[@"id"] : ([subOrd[@"order_id"] isKindOfClass:[NSString class]] ? subOrd[@"order_id"] : nil);
            if (isValidGSMOrderULIDString(sid) && ![sid isEqualToString:orderId] && ![subIds containsObject:sid]) {
                [subIds addObject:sid];
            }
            collectStopsBlock(subOrd[@"path"]);
            collectStopsBlock(subOrd[@"shuttle_path"]);
            appendUniqueStr(noteParts, subOrd[@"note"]);
            appendUniqueStr(noteParts, subOrd[@"address_note"]);
            appendUniqueStr(noteParts, subOrd[@"delivery_note"]);
            appendUniqueStr(noteParts, subOrd[@"partner_note"]);
            appendUniqueStr(noteParts, subOrd[@"remark"]);
            collectInstructionsBlock(subOrd[@"instructions"]);
            if ([subOrd[@"express_detail"] isKindOfClass:[NSDictionary class]]) {
                NSDictionary *subExp = subOrd[@"express_detail"];
                appendUniqueStr(noteParts, subExp[@"note"]);
                appendUniqueStr(noteParts, subExp[@"address_note"]);
                appendUniqueStr(noteParts, subExp[@"delivery_note"]);
                collectInstructionsBlock(subExp[@"instructions"]);
            }
        }
    }
    if (subIds.count > 0) {
        ord.subOrderIds = [subIds copy];
    }

    collectContactNamesFromDict(d);
    if (groupDataDict) collectContactNamesFromDict(groupDataDict);
    if (ordersArr.count > 0) {
        for (id subObj in ordersArr) {
            if ([subObj isKindOfClass:[NSDictionary class]]) {
                collectContactNamesFromDict((NSDictionary *)subObj);
            }
        }
    }

    ord.allNotesCombined     = (noteParts.count > 0) ? [noteParts componentsJoinedByString:@" | "] : @"";
    ord.allAddressesCombined = (addrParts.count > 0) ? [addrParts componentsJoinedByString:@" | "] : @"";
    ord.allStopNamesCombined = (nameParts.count > 0) ? [nameParts componentsJoinedByString:@" | "] : @"";

    // 4C. Extract Express / Partner Order Metadata (partner_id, partner_trip_id / package_code, orderStatus, pickupStatus)
    // Allows verifying in live logs whether server sends Shopee partner_trip_id before ARRIVED or only after "Lấy mã đơn".
    NSMutableArray<NSString *> *partnerIds = [NSMutableArray arrayWithCapacity:2];
    NSMutableArray<NSString *> *partnerTripIds = [NSMutableArray arrayWithCapacity:4];
    __block BOOL foundPartnerTripKey = NO;
    __block NSString *foundPickupStatus = @"";

    void (^inspectPartnerDict)(NSDictionary *) = ^(NSDictionary *dict) {
        if (![dict isKindOfClass:[NSDictionary class]]) return;
        for (NSString *pk in @[@"partner_id", @"partnerId"]) {
            appendUniqueStr(partnerIds, dict[pk]);
        }
        for (NSString *tk in @[@"partner_trip_id", @"partnerTripId", @"package_code", @"packageCode"]) {
            if (dict[tk] != nil) {
                foundPartnerTripKey = YES;
                appendUniqueStr(partnerTripIds, dict[tk]);
            }
        }
    };
    void (^inspectPartnerStops)(id) = ^(id maybeStops) {
        if (![maybeStops isKindOfClass:[NSArray class]]) return;
        for (id stopObj in (NSArray *)maybeStops) {
            if (![stopObj isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *sp = (NSDictionary *)stopObj;
            inspectPartnerDict(sp);
            if (foundPickupStatus.length == 0) {
                NSString *spType = [sp[@"type"] isKindOfClass:[NSString class]] ? [sp[@"type"] uppercaseString] : @"";
                NSString *spStat = [sp[@"status"] isKindOfClass:[NSString class]] ? sp[@"status"] : @"";
                if (spStat.length > 0 && ([spType containsString:@"PICK"] || spType.length == 0)) {
                    foundPickupStatus = spStat;
                }
            }
        }
    };

    inspectPartnerDict(d);
    if (groupDataDict) inspectPartnerDict(groupDataDict);
    inspectPartnerStops(pathArr);
    if (ordersArr.count > 0) {
        for (id subObj in ordersArr) {
            if (![subObj isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *subOrd = (NSDictionary *)subObj;
            inspectPartnerDict(subOrd);
            inspectPartnerStops(subOrd[@"path"]);
            inspectPartnerStops(subOrd[@"shuttle_path"]);
        }
    }

    NSString *ordStat = @"";
    if ([d[@"status"] isKindOfClass:[NSString class]] && [(NSString *)d[@"status"] length] > 0) {
        ordStat = d[@"status"];
    } else if ([d[@"group_status"] isKindOfClass:[NSString class]] && [(NSString *)d[@"group_status"] length] > 0) {
        ordStat = d[@"group_status"];
    } else if (groupDataDict && [groupDataDict[@"status"] isKindOfClass:[NSString class]] && [(NSString *)groupDataDict[@"status"] length] > 0) {
        ordStat = groupDataDict[@"status"];
    } else if (firstSubOrder && [firstSubOrder[@"status"] isKindOfClass:[NSString class]] && [(NSString *)firstSubOrder[@"status"] length] > 0) {
        ordStat = firstSubOrder[@"status"];
    }

    if (partnerIds.count > 1) {
        [partnerIds sortUsingSelector:@selector(compare:)];
    }
    if (partnerTripIds.count > 1) {
        [partnerTripIds sortUsingSelector:@selector(compare:)];
    }
    ord.partnerId           = (partnerIds.count > 0) ? [partnerIds componentsJoinedByString:@","] : @"";
    ord.partnerTripId       = (partnerTripIds.count > 0) ? [partnerTripIds componentsJoinedByString:@", "] : @"";
    ord.hasPartnerTripIdKey = foundPartnerTripKey;
    ord.orderStatus         = ordStat;
    ord.pickupStatus        = foundPickupStatus;

    BOOL autoAcc = NO;
    for (NSDictionary *src in @[d, groupDataDict ?: @{}, firstSubOrder ?: @{}]) {
        if (![src isKindOfClass:[NSDictionary class]]) continue;
        for (NSString *ak in @[@"auto_accept", @"autoAccept", @"is_auto_accept"]) {
            id av = src[ak];
            if ([av respondsToSelector:@selector(boolValue)] && [av boolValue]) {
                autoAcc = YES;
                break;
            }
        }
        if (autoAcc) break;
    }
    ord.isAutoAccept = autoAcc;

    // 4D. Classify Express 2H (Normal vs Shopee seller/buyer) cleanly after stop names & partnerId are extracted
    if (ord.isExpressDelivery && !ord.isGreenFood) {
        BOOL has1h4h = gsmNormHasExplicit1hOr4h(normType) || gsmNormHasExplicit1hOr4h(normDisp);
        BOOL match2HByService = !has1h4h && (gsmNormMatchesExpress2H(normType) || gsmNormMatchesExpress2H(normDisp));
        BOOL matchShopeeActor = ([GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:ord.pickupName] ||
                                 [GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:ord.dropoffName] ||
                                 [GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:ord.allStopNamesCombined]);
        BOOL matchShopeePartner = [GSMOrderPayloadSniffer partnerIdIndicatesShopee:ord.partnerId];
        BOOL match2HPartialFallback = (!has1h4h &&
                                       ![normType containsString:@"ondemand"] &&
                                       (matchShopeeActor || matchShopeePartner));
        ord.isExpress2H       = (match2HByService || match2HPartialFallback);
        ord.isShopeeExpress2H = (ord.isExpress2H && (matchShopeeActor || matchShopeePartner));
    } else {
        ord.isExpress2H       = NO;
        ord.isShopeeExpress2H = NO;
    }

    // 5. Extract Order Timestamp (dispatch_time / order_time / create_time / ULID 48-bit ms timestamp)
    double ts = 0.0;
    for (NSString *tKey in @[@"dispatch_time", @"order_time", @"create_time"]) {
        id tv = d[tKey];
        if ([tv respondsToSelector:@selector(doubleValue)]) {
            double v = [tv doubleValue];
            if (v > 1000000000000.0) v /= 1000.0; // convert ms to sec if needed
            if (v >= 1672531200.0 && v <= 2082758400.0 && v > ts) {
                ts = v;
            }
        }
    }
    double ulidTs = [self decodeULIDTimestampEpoch:orderId];
    if (ulidTs > ts) {
        ts = ulidTs;
    }
    ord.orderTimestampEpoch = (ts > 0.0) ? ts : ord.sniffedAtEpoch;

    // 0ms exact GPS Haversine fallback for serverDistanceKm when JSON provides pickup+dropoff coords but omits distance
    if (ord.serverDistanceKm < 0.01 && ord.hasPickupCoords && ord.hasDropoffCoords) {
        double dLat = (ord.dropoffLat - ord.pickupLat) * M_PI / 180.0;
        double dLng = (ord.dropoffLng - ord.pickupLng) * M_PI / 180.0;
        double la1  = ord.pickupLat * M_PI / 180.0;
        double la2  = ord.dropoffLat * M_PI / 180.0;
        double sinA = sin(dLat * 0.5);
        double sinB = sin(dLng * 0.5);
        double h = sinA * sinA + cos(la1) * cos(la2) * sinB * sinB;
        double straightKm = 2.0 * 6371.0 * asin(fmin(1.0, sqrt(fmax(0.0, h))));
        double roadKm = straightKm * 1.32;
        if (isfinite(roadKm) && roadKm >= 0.05 && roadKm < 150.0) {
            ord.serverDistanceKm = roadKm;
        }
    }

    GSMPhoneProbeEvent *pEv = [GSMOrderPayloadSniffer extractPhoneProbeFromJSONDictionary:rootDict sourceTag:sourceTag];
    if (!pEv) pEv = [[GSMPhoneProbeEvent alloc] init];
    pEv.orderId            = ord.orderId.length > 0 ? ord.orderId : (pEv.orderId ?: @"");
    pEv.serviceDisplayName = ord.serviceDisplayName.length > 0
        ? ord.serviceDisplayName
        : (ord.serviceTypeRaw.length > 0 ? ord.serviceTypeRaw : (pEv.serviceDisplayName ?: @"Xanh SM"));
    pEv.orderStatus        = ord.orderStatus.length > 0 ? ord.orderStatus : (pEv.orderStatus ?: @"?");
    pEv.pickupStatus       = ord.pickupStatus.length > 0 ? ord.pickupStatus : (pEv.pickupStatus ?: @"?");
    if (pEv.customerName.length == 0) {
        pEv.customerName = (ord.dropoffName.length > 0 && !ord.isGreenFood && !ord.isExpressDelivery)
            ? ord.dropoffName
            : (ord.pickupName.length > 0 ? ord.pickupName : (ord.dropoffName ?: @""));
    }
    pEv.sniffSourceTag = sourceTag ?: @"WAL";
    ord.phoneProbeEvent = pEv;

    return ord;
}

#pragma mark - Balanced JSON Slice Extractor from Raw Buffer

- (GSMSniffedOrder *)extractOrderAroundOffset:(size_t)hitOffset
                                     inBuffer:(const uint8_t *)buf
                                       length:(size_t)bufLen
                                    sourceTag:(NSString *)sourceTag {
    if (!buf || bufLen < 40 || hitOffset >= bufLen) return nil;

    // Walk backward from hitOffset up to 24 KB while bytes look like valid UTF-8 JSON text
    // (24 KB ensures multi-order GroupOrder payloads are always captured from their outermost '{'!)
    size_t minScan = (hitOffset > 24576) ? (hitOffset - 24576) : 0;
    size_t textStart = hitOffset;
    while (textStart > minScan && isLikelyJSONTextByte(buf[textStart - 1])) {
        textStart--;
    }

    // Collect candidate '{' positions between textStart and hitOffset
    // Check outermost '{' first so {"data":{"id":...}} or {"id":...} is captured whole
    for (size_t pos = textStart; pos <= hitOffset; pos++) {
        if (buf[pos] != '{') continue;

        // Quick lookahead: after '{' and optional whitespace, must be '"'
        size_t look = pos + 1;
        while (look < bufLen && (buf[look] == ' ' || buf[look] == '\n' || buf[look] == '\r' || buf[look] == '\t')) {
            look++;
        }
        if (look >= bufLen || buf[look] != '"') continue;

        // Walk forward with string-aware brace counting
        int depth = 0;
        BOOL inString = NO;
        BOOL escaped  = NO;
        size_t maxEnd = MIN(bufLen, pos + kMaxOrderJSONBytes);
        size_t endPos = 0;

        for (size_t cur = pos; cur < maxEnd; cur++) {
            uint8_t c = buf[cur];
            if (!isLikelyJSONTextByte(c)) break;

            if (inString) {
                if (escaped) {
                    escaped = NO;
                } else if (c == '\\') {
                    escaped = YES;
                } else if (c == '"') {
                    inString = NO;
                }
            } else {
                if (c == '"') {
                    inString = YES;
                } else if (c == '{') {
                    depth++;
                } else if (c == '}') {
                    depth--;
                    if (depth == 0) {
                        endPos = cur;
                        break;
                    }
                }
            }
        }

        if (endPos > pos && endPos < hitOffset) {
            // Preceding sibling JSON object finished before hitOffset -> skip past it in O(1)!
            pos = endPos;
            continue;
        }

        if (endPos >= hitOffset && (endPos - pos) >= 48) {
            size_t sliceLen = endPos - pos + 1;
            const uint8_t *slicePtr = buf + pos;

            // Fast check: slice must contain "id" and ("path" or "service" or "fee" or "orders" or "shuttle_path" or "fee_data")
            if (memmem(slicePtr, sliceLen, "\"id\"", 4) != NULL &&
                (memmem(slicePtr, sliceLen, "\"path\"", 6) != NULL ||
                 memmem(slicePtr, sliceLen, "\"service\"", 9) != NULL ||
                 memmem(slicePtr, sliceLen, "\"fee\"", 5) != NULL ||
                 memmem(slicePtr, sliceLen, "\"orders\"", 8) != NULL ||
                 memmem(slicePtr, sliceLen, "\"shuttle_path\"", 14) != NULL ||
                 memmem(slicePtr, sliceLen, "\"fee_data\"", 10) != NULL)) {
                NSData *jsonData = [NSData dataWithBytesNoCopy:(void *)slicePtr length:sliceLen freeWhenDone:NO];
                NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
                if ([dict isKindOfClass:[NSDictionary class]]) {
                    GSMSniffedOrder *ord = [GSMOrderPayloadSniffer parseOrderFromJSONDictionary:dict sourceTag:sourceTag];
                    if (ord && ord.orderId.length == 26) {
                        return ord;
                    }
                }
            }
        }
    }

    return nil;
}

#pragma mark - Container, Preferences & Cache.db Discovery

- (void)performWithRootPrivileges:(void (^)(void))block {
    if (!block) return;
    uid_t prevEuid = geteuid();
    BOOL elevated = NO;
    if (prevEuid != 0 && getuid() == 0) {
        if (seteuid(0) == 0) {
            elevated = YES;
        }
    }
    @try {
        block();
    } @finally {
        if (elevated) {
            seteuid(prevEuid);
        }
    }
}

- (void)ensureGSMContainerPathsResolvedWithConfig:(FilterConfig *)config {
    double now = [[NSDate date] timeIntervalSince1970];
    if (_cachedContainerPath.length > 0 && (now - _lastContainerLookupEpoch) < 60.0) {
        if (access([_cachedContainerPath fileSystemRepresentation], F_OK) == 0) {
            return;
        }
    }
    _lastContainerLookupEpoch = now;

    void (^resolveBlock)(void) = ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dataRoot = @"/var/mobile/Containers/Data/Application";
        NSArray<NSString *> *uuids = [fm contentsOfDirectoryAtPath:dataRoot error:nil];
        if (uuids.count == 0) return;

        NSArray<NSString *> *candidateBids = @[
            @"vn.gsm.md",
            @"vn.gsm.driver",
            (config.driverAppBundleID.length > 0 ? config.driverAppBundleID : @"vn.gsm.md")
        ];

        // Pass 1 (0.1ms): Direct O(1) stat check for Library/Preferences/vn.gsm.md.plist or Library/Caches/vn.gsm.md
        for (NSString *u in uuids) {
            NSString *contDir = [dataRoot stringByAppendingPathComponent:u];
            for (NSString *bid in candidateBids) {
                NSString *prefCand = [contDir stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Preferences/%@.plist", bid]];
                NSString *cacheCand = [contDir stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Caches/%@", bid]];
                if (access([prefCand fileSystemRepresentation], F_OK) == 0 ||
                    access([cacheCand fileSystemRepresentation], F_OK) == 0) {
                    self->_cachedContainerPath  = contDir;
                    self->_cachedPrefsPlistPath = prefCand;
                    self->_cachedCacheDirPath   = cacheCand;
                    return;
                }
            }
        }

        // Pass 2: Fallback check via .com.apple.mobile_container_manager.metadata.plist
        for (NSString *u in uuids) {
            NSString *contDir = [dataRoot stringByAppendingPathComponent:u];
            NSString *metaPath = [contDir stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
            NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
            NSString *ident = [meta[@"MCMMetadataIdentifier"] isKindOfClass:[NSString class]] ? meta[@"MCMMetadataIdentifier"] : @"";
            if (ident.length == 0) continue;
            for (NSString *bid in candidateBids) {
                if ([ident caseInsensitiveCompare:bid] == NSOrderedSame) {
                    self->_cachedContainerPath  = contDir;
                    self->_cachedPrefsPlistPath = [contDir stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Preferences/%@.plist", ident]];
                    self->_cachedCacheDirPath   = [contDir stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Caches/%@", ident]];
                    return;
                }
            }
        }
    };

    // Try directly as mobile (euid 501) first so process-wide euid stays untouched; only elevate if needed
    resolveBlock();
    if (_cachedContainerPath.length == 0) {
        [self performWithRootPrivileges:resolveBlock];
    }
}

- (void)collectULIDsRecursivelyFromObject:(id)obj intoArray:(NSMutableArray<NSString *> *)outArr {
    if (!obj || !outArr) return;
    if ([obj isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)obj;
        if (isValidGSMOrderULIDString(s)) {
            if (![outArr containsObject:s]) {
                [outArr addObject:s];
            }
        } else if (s.length > 26 && s.length < 4096) {
            const char *c = [s UTF8String];
            if (c) {
                size_t len = strlen(c);
                for (size_t i = 0; i + 26 <= len; i++) {
                    if (c[i] == '0' && c[i + 1] == '1' && isValidGSMOrderULIDCBytes(c + i, 26)) {
                        NSString *u = [[NSString alloc] initWithBytes:(c + i) length:26 encoding:NSASCIIStringEncoding];
                        if (u && ![outArr containsObject:u]) {
                            [outArr addObject:u];
                        }
                        i += 25;
                    }
                }
            }
        }
    } else if ([obj isKindOfClass:[NSArray class]]) {
        // Traverse from last to first so newest appended orderId comes first!
        NSArray *arr = (NSArray *)obj;
        for (NSInteger i = (NSInteger)arr.count - 1; i >= 0; i--) {
            [self collectULIDsRecursivelyFromObject:arr[(NSUInteger)i] intoArray:outArr];
        }
    } else if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)obj;
        // Prioritize known MDStorage keys first (GSM 3.20.0 renamed tripRequestOrderHandled -> tripRequestOrderHistory)
        NSArray<NSString *> *priorityKeys = @[
            @"tripRequestOngoingHandler",
            @"tripRequestOrderHistory",
            @"tripRequestOrderHandled",
            @"rideConnectingOrderID",
            @"handleRideConnectingOrderID",
            @"kindRideOrderId",
            @"kind_ride_order_id",
            @"ordersHandled",
            @"cacheOrdersHandled",
            @"alreadyAcceptOrders"
        ];
        for (NSString *pk in priorityKeys) {
            if (dict[pk]) {
                [self collectULIDsRecursivelyFromObject:dict[pk] intoArray:outArr];
            }
        }
        for (NSString *k in dict) {
            if (![priorityKeys containsObject:k]) {
                [self collectULIDsRecursivelyFromObject:dict[k] intoArray:outArr];
            }
        }
    } else if ([obj isKindOfClass:[NSData class]]) {
        NSData *d = (NSData *)obj;
        if (d.length >= 26 && d.length <= 16384) {
            id subPlist = [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListImmutable format:NULL error:nil];
            if (subPlist) {
                [self collectULIDsRecursivelyFromObject:subPlist intoArray:outArr];
            } else {
                NSString *utf8 = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
                if (utf8) {
                    [self collectULIDsRecursivelyFromObject:utf8 intoArray:outArr];
                }
            }
        }
    }
}

+ (NSDictionary *)extractCustomerScopedPreferencesFromDictionary:(NSDictionary *)rawPrefs {
    if (![rawPrefs isKindOfClass:[NSDictionary class]] || rawPrefs.count == 0) return @{};
    NSMutableDictionary *scoped = [NSMutableDictionary dictionaryWithCapacity:8];
    NSArray<NSString *> *allowTokens = @[
        @"customer", @"passenger", @"receiver", @"sender", @"buyer", @"seller",
        @"order_id", @"orderid", @"group_id", @"groupid",
        @"active_order", @"current_order", @"intrip", @"booking", @"trip"
    ];
    NSArray<NSString *> *denyExact = @[
        @"phonenumber", @"phone_number", @"phone", @"mobile", @"tel",
        @"driver_phone", @"driverphone", @"user_phone", @"userphone", @"my_phone"
    ];
    NSArray<NSString *> *denySubstr = @[
        @"driver", @"account", @"profile", @"login", @"auth", @"session", @"token", @"fcm", @"apns", @"device"
    ];

    for (id rawKey in rawPrefs) {
        if (![rawKey isKindOfClass:[NSString class]]) continue;
        NSString *keyStr = (NSString *)rawKey;
        NSString *lk = [keyStr lowercaseString];

        BOOL denied = NO;
        for (NSString *ex in denyExact) {
            if ([lk isEqualToString:ex]) { denied = YES; break; }
        }
        if (denied) continue;
        for (NSString *ds in denySubstr) {
            if ([lk containsString:ds]) { denied = YES; break; }
        }
        if (denied) continue;

        BOOL allowed = NO;
        for (NSString *tok in allowTokens) {
            if ([lk containsString:tok]) { allowed = YES; break; }
        }
        if (!allowed) continue;

        id val = rawPrefs[rawKey];
        if (!val || [val isKindOfClass:[NSNull class]]) continue;
        if ([val isKindOfClass:[NSData class]]) {
            NSData *d = (NSData *)val;
            if (d.length > 0 && d.length <= 262144) {
                id parsed = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
                if (parsed) {
                    scoped[keyStr] = parsed;
                    continue;
                }
            }
        } else if ([val isKindOfClass:[NSString class]]) {
            NSString *s = [(NSString *)val stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (s.length >= 2 && s.length <= 262144 &&
                ([s hasPrefix:@"{"] || [s hasPrefix:@"["])) {
                NSData *d = [s dataUsingEncoding:NSUTF8StringEncoding];
                id parsed = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
                if (parsed) {
                    scoped[keyStr] = parsed;
                    continue;
                }
            }
        }
        scoped[keyStr] = val;
    }
    return scoped;
}

- (NSArray<NSString *> *)readActiveOrderULIDsFromPreferencesWithConfig:(FilterConfig *)config {
    NSMutableArray<NSString *> *ulids = [NSMutableArray arrayWithCapacity:8];
    NSMutableDictionary *mergedPrefsForPhone = (_phoneProbeHandler != nil) ? [NSMutableDictionary dictionaryWithCapacity:16] : nil;

    // 1. Live in-memory cfprefsd query (0.02ms, works even before plist flushes to disk)
    @try {
        CFArrayRef keyList = CFPreferencesCopyKeyList(CFSTR("vn.gsm.md"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (keyList) {
            CFDictionaryRef allPrefs = CFPreferencesCopyMultiple(keyList, CFSTR("vn.gsm.md"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
            CFRelease(keyList);
            if (allPrefs) {
                NSDictionary *nsPrefs = (__bridge_transfer NSDictionary *)allPrefs;
                [self collectULIDsRecursivelyFromObject:nsPrefs intoArray:ulids];
                if (mergedPrefsForPhone && [nsPrefs isKindOfClass:[NSDictionary class]]) {
                    [mergedPrefsForPhone addEntriesFromDictionary:nsPrefs];
                }
            }
        }
    } @catch (NSException *ex) {}

    // 2. Direct disk read of Library/Preferences/vn.gsm.md.plist
    [self ensureGSMContainerPathsResolvedWithConfig:config];
    if (_cachedPrefsPlistPath.length > 0) {
        NSData *plistData = [NSData dataWithContentsOfFile:_cachedPrefsPlistPath options:NSDataReadingUncached error:nil];
        if (plistData.length > 0) {
            id plistObj = [NSPropertyListSerialization propertyListWithData:plistData options:NSPropertyListImmutable format:NULL error:nil];
            if (plistObj) {
                [self collectULIDsRecursivelyFromObject:plistObj intoArray:ulids];
                if (mergedPrefsForPhone && [plistObj isKindOfClass:[NSDictionary class]]) {
                    [mergedPrefsForPhone addEntriesFromDictionary:(NSDictionary *)plistObj];
                }
            }
        }
    }

    // 3. v5.6.14: Learn driver's own login phone from LocalPreferences (phoneNumber / driver_phone) into _knownDriverPhones
    // and probe MDStorage customer_phone_number / customer_* keys without ever leaking driver's own phone.
    if (mergedPrefsForPhone.count > 0) {
        for (NSString *drvKey in @[@"phoneNumber", @"phone_number", @"driver_phone", @"driverPhone", @"user_phone"]) {
            id dv = mergedPrefsForPhone[drvKey];
            if ([dv isKindOfClass:[NSString class]]) {
                BOOL msk = NO;
                NSString *dn = [GSMOrderPayloadSniffer normalizeVNPhoneNumber:(NSString *)dv outIsMasked:&msk];
                if (dn.length >= 9) {
                    [_knownDriverPhones addObject:dn];
                }
            }
        }
        NSDictionary *custOnlyPrefs = [GSMOrderPayloadSniffer extractCustomerScopedPreferencesFromDictionary:mergedPrefsForPhone];
        if (custOnlyPrefs.count > 0) {
            GSMPhoneProbeEvent *prefEv = [GSMOrderPayloadSniffer extractPhoneProbeFromJSONDictionary:custOnlyPrefs sourceTag:@"Prefs"];
            if (prefEv) {
                [self queuePhoneProbeLockedIfNeeded:prefEv];
            }
        }
    }

    // Filter out already-handled orderIds and sort newest ULID first (lexicographical ULID order == chronological order!)
    NSMutableArray<NSString *> *fresh = [NSMutableArray arrayWithCapacity:ulids.count];
    double now = [[NSDate date] timeIntervalSince1970];
    for (NSString *u in ulids) {
        if ([_handledOrderIds containsObject:u]) continue;
        double ulidEpoch = [GSMOrderPayloadSniffer decodeULIDTimestampEpoch:u];
        // Ignore ancient ULIDs older than 5 minutes stored in historical ordersHandled
        if (ulidEpoch > 0.0 && (now - ulidEpoch) > 300.0) continue;
        [fresh addObject:u];
    }

    [fresh sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [b compare:a]; // Descending: newest ULID timestamp first
    }];
    return fresh;
}

#pragma mark - Layer 1: Disk Cache Scanner (Cache.db-wal, Cache.db, fsCachedData)

- (void)setPartnerProbeHandler:(void (^)(GSMSniffedOrder *order))handler {
    [_lock lock];
    _partnerProbeHandler = [handler copy];
    [_lock unlock];
}

- (void)queuePartnerProbeLockedIfNeeded:(GSMSniffedOrder *)ord {
    if (!ord || ord.orderId.length != 26 || !_partnerProbeHandler) return;
    if (!ord.isExpressDelivery && !ord.isGroupOrder && ord.partnerId.length == 0 && ord.partnerTripId.length == 0) {
        return;
    }
    NSString *probeKey = [NSString stringWithFormat:@"%@|%@|%@|%@|%@|%d",
                          ord.orderId,
                          ord.orderStatus ?: @"",
                          ord.pickupStatus ?: @"",
                          ord.partnerId ?: @"",
                          ord.partnerTripId ?: @"",
                          ord.hasPartnerTripIdKey ? 1 : 0];
    if ([_seenPartnerProbeKeys containsObject:probeKey]) {
        return;
    }
    if (_seenPartnerProbeLRU.count >= 96) {
        NSString *oldest = _seenPartnerProbeLRU.firstObject;
        if (oldest) {
            [_seenPartnerProbeKeys removeObject:oldest];
            [_seenPartnerProbeLRU removeObjectAtIndex:0];
        }
    }
    [_seenPartnerProbeKeys addObject:probeKey];
    [_seenPartnerProbeLRU addObject:probeKey];
    if (_pendingPartnerProbes.count < 16) {
        [_pendingPartnerProbes addObject:ord];
    }
}

- (void)flushPendingPartnerProbes {
    NSArray<GSMSniffedOrder *> *batch = nil;
    void (^handler)(GSMSniffedOrder *) = nil;
    [_lock lock];
    if (_pendingPartnerProbes.count > 0 && _partnerProbeHandler) {
        batch = [_pendingPartnerProbes copy];
        [_pendingPartnerProbes removeAllObjects];
        handler = _partnerProbeHandler;
    } else if (_pendingPartnerProbes.count > 0) {
        [_pendingPartnerProbes removeAllObjects];
    }
    [_lock unlock];

    if (handler && batch.count > 0) {
        for (GSMSniffedOrder *ord in batch) {
            handler(ord);
        }
    }
}

#pragma mark - Customer Phone Telemetry & VN Normalization

+ (NSString *)normalizeVNPhoneNumber:(NSString *)rawValue outIsMasked:(BOOL *)outIsMasked {
    if (outIsMasked) *outIsMasked = NO;
    if (![rawValue isKindOfClass:[NSString class]]) return @"";
    NSString *trimmed = [rawValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length < 7 || trimmed.length > 36) return @"";

    NSString *lower = [trimmed lowercaseString];
    if ([lower containsString:@"http"] || [lower containsString:@"@"] || [trimmed containsString:@","]) {
        return @"";
    }
    // Distinguish float coordinates (e.g. "21.028500") from dot-separated phones ("0912.345.678")
    if ([trimmed containsString:@"."] &&
        [trimmed rangeOfCharacterFromSet:[NSCharacterSet letterCharacterSet]].location == NSNotFound) {
        NSArray<NSString *> *dotParts = [trimmed componentsSeparatedByString:@"."];
        if (dotParts.count == 2) return @"";
    }

    NSUInteger digitCount = 0;
    BOOL hasMaskChar = NO;
    for (NSUInteger i = 0; i < trimmed.length; i++) {
        unichar ch = [trimmed characterAtIndex:i];
        if (ch >= '0' && ch <= '9') {
            digitCount++;
        } else if (ch == '*' || ch == 'x' || ch == 'X' || ch == '#') {
            hasMaskChar = YES;
        } else if (ch == '+' || ch == ' ' || ch == '-' || ch == '.' || ch == '(' || ch == ')') {
            // Allowed phone punctuation
        } else {
            return @"";
        }
    }

    if (hasMaskChar && digitCount >= 3) {
        if (outIsMasked) *outIsMasked = YES;
        return @"";
    }
    if (hasMaskChar || digitCount < 8 || digitCount > 15) return @"";

    BOOL hasPlus = [trimmed hasPrefix:@"+"] || [trimmed hasPrefix:@"(+"];
    NSMutableString *digits = [NSMutableString stringWithCapacity:16];
    for (NSUInteger i = 0; i < trimmed.length; i++) {
        unichar ch = [trimmed characterAtIndex:i];
        if (ch >= '0' && ch <= '9') {
            [digits appendFormat:@"%C", ch];
        }
    }

    BOOL convertedFromVN = NO;
    if ([digits hasPrefix:@"84"] && (digits.length == 11 || digits.length == 12)) {
        unichar third = [digits characterAtIndex:2];
        if (third == '0' && digits.length == 12) {
            digits = [[digits substringFromIndex:2] mutableCopy];
            convertedFromVN = YES;
        } else if (third >= '2' && third <= '9') {
            digits = [[@"0" stringByAppendingString:[digits substringFromIndex:2]] mutableCopy];
            convertedFromVN = YES;
        }
    }

    if ((!hasPlus || convertedFromVN) && digits.length >= 10 && digits.length <= 11 && [digits hasPrefix:@"0"]) {
        unichar second = [digits characterAtIndex:1];
        if (second >= '2' && second <= '9') {
            return [digits copy];
        }
    }
    if (digits.length >= 8 && digits.length <= 11 && ([digits hasPrefix:@"1900"] || [digits hasPrefix:@"1800"])) {
        return [digits copy];
    }
    if (hasPlus && !convertedFromVN && digits.length >= 9 && digits.length <= 14 && ![digits hasPrefix:@"0"]) {
        return [@"+" stringByAppendingString:digits];
    }
    return @"";
}

+ (GSMPhoneProbeEvent *)extractPhoneProbeFromJSONDictionary:(NSDictionary *)rootDict
                                                  sourceTag:(NSString *)sourceTag {
    if (![rootDict isKindOfClass:[NSDictionary class]]) return nil;

    GSMPhoneWalkState *st = [[GSMPhoneWalkState alloc] init];
    st.findings = [NSMutableArray arrayWithCapacity:6];
    st.keyNames = [NSMutableArray arrayWithCapacity:8];
    st.seenKeys = [NSMutableSet setWithCapacity:8];
    st.driverPhones = [NSMutableArray arrayWithCapacity:2];
    st.bestPhone = @"";
    st.customerPhone = @"";
    st.pickupPhone = @"";
    st.dropoffPhone = @"";
    st.bestPriority = -1000;
    st.bestOrderId = @"";
    st.bestStatus = @"";
    st.bestPickupStatus = @"";
    st.bestService = @"";
    st.bestCustomerName = @"";
    st.visitedNodes = 0;
    st.boolClass = NSClassFromString(@"__NSCFBoolean");

    gsmWalkPhoneJSONNode(rootDict, @"", 0, st);

    GSMPhoneProbeEvent *ev = [[GSMPhoneProbeEvent alloc] init];
    ev.orderId = st.bestOrderId ?: @"";
    ev.orderStatus = st.bestStatus.length > 0 ? st.bestStatus : @"?";
    ev.pickupStatus = st.bestPickupStatus.length > 0 ? st.bestPickupStatus : @"?";
    ev.serviceDisplayName = st.bestService.length > 0 ? st.bestService : @"StandaloneJSON";
    ev.customerName = st.bestCustomerName ?: @"";
    ev.primaryNormalizedPhone = st.bestPhone ?: @"";
    ev.customerPhone = st.customerPhone ?: @"";
    ev.pickupPhone = st.pickupPhone ?: @"";
    ev.dropoffPhone = st.dropoffPhone ?: @"";
    ev.driverPhones = [st.driverPhones copy];
    ev.phoneFindings = [st.findings copy];
    ev.phoneKeyNames = [st.keyNames copy];
    ev.sniffSourceTag = sourceTag ?: @"WAL";
    return ev;
}

+ (BOOL)isDriverProfilePhoneProbe:(GSMPhoneProbeEvent *)ev {
    if (!ev) return NO;
    if (ev.orderId.length == 26) return NO;
    BOOL hasOrderOrCustomerContext = NO;
    for (NSString *f in ev.phoneFindings) {
        NSString *lf = [f lowercaseString];
        if ([lf containsString:@"customer"] || [lf containsString:@"passenger"] ||
            [lf containsString:@"path["] || [lf containsString:@"sender"] ||
            [lf containsString:@"receiver"] || [lf containsString:@"recipient"] ||
            [lf containsString:@"order"]) {
            hasOrderOrCustomerContext = YES;
            break;
        }
    }
    if (hasOrderOrCustomerContext) return NO;

    NSString *uSt = [ev.orderStatus ?: @"" uppercaseString];
    if ([uSt isEqualToString:@"ONLINE"] || [uSt isEqualToString:@"OFFLINE"] ||
        [uSt isEqualToString:@"BUSY"] || [uSt isEqualToString:@"IDLE"]) {
        return YES;
    }
    if ([ev.serviceDisplayName isEqualToString:@"StandaloneJSON"] && ev.phoneFindings.count > 0) {
        return YES;
    }
    return NO;
}

- (void)setPhoneProbeHandler:(void (^)(GSMPhoneProbeEvent *event))handler {
    [_lock lock];
    _phoneProbeHandler = [handler copy];
    [_lock unlock];
}

- (void)queuePhoneProbeLockedIfNeeded:(GSMPhoneProbeEvent *)ev {
    if (!ev) return;

    // 1. Always learn every [DRV] driver phone into _knownDriverPhones (even before handler checks!)
    for (NSString *dp in ev.driverPhones) {
        if (dp.length >= 9) {
            [_knownDriverPhones addObject:dp];
        }
    }

    // 2. Drop driver-own profile JSONs (e.g. st=ONLINE, data.phone_number + phone_number_code, no orderId)
    if ([GSMOrderPayloadSniffer isDriverProfilePhoneProbe:ev]) {
        if (ev.primaryNormalizedPhone.length >= 9) {
            [_knownDriverPhones addObject:ev.primaryNormalizedPhone];
        }
        return;
    }

    // 3. Strip any phone matching _knownDriverPhones from customer/pickup/dropoff/primary slots
    if (_knownDriverPhones.count > 0) {
        if (ev.customerPhone.length > 0 && [_knownDriverPhones containsObject:ev.customerPhone]) ev.customerPhone = @"";
        if (ev.pickupPhone.length > 0   && [_knownDriverPhones containsObject:ev.pickupPhone])   ev.pickupPhone   = @"";
        if (ev.dropoffPhone.length > 0  && [_knownDriverPhones containsObject:ev.dropoffPhone])  ev.dropoffPhone  = @"";
        if (ev.primaryNormalizedPhone.length > 0 && [_knownDriverPhones containsObject:ev.primaryNormalizedPhone]) {
            if (ev.customerPhone.length >= 9)      ev.primaryNormalizedPhone = ev.customerPhone;
            else if (ev.dropoffPhone.length >= 9)  ev.primaryNormalizedPhone = ev.dropoffPhone;
            else if (ev.pickupPhone.length >= 9)   ev.primaryNormalizedPhone = ev.pickupPhone;
            else                                   ev.primaryNormalizedPhone = @"";
        }
    }

    if (!_phoneProbeHandler) return;
    if (ev.orderId.length == 0 && ev.primaryNormalizedPhone.length == 0) {
        return;
    }
    NSString *probeKey = [NSString stringWithFormat:@"%@|%@|%@|%@|%@|%@",
                          ev.orderId ?: @"",
                          ev.orderStatus ?: @"",
                          ev.pickupStatus ?: @"",
                          ev.primaryNormalizedPhone ?: @"",
                          ev.pickupPhone ?: @"",
                          ev.dropoffPhone ?: @""];
    if ([_seenPhoneProbeKeys containsObject:probeKey]) {
        return;
    }
    if (_seenPhoneProbeLRU.count >= 128) {
        NSString *oldest = _seenPhoneProbeLRU.firstObject;
        if (oldest) {
            [_seenPhoneProbeKeys removeObject:oldest];
            [_seenPhoneProbeLRU removeObjectAtIndex:0];
        }
    }
    [_seenPhoneProbeKeys addObject:probeKey];
    [_seenPhoneProbeLRU addObject:probeKey];
    if (_pendingPhoneProbes.count < 24) {
        [_pendingPhoneProbes addObject:ev];
    }
}

- (void)flushPendingPhoneProbes {
    NSArray<GSMPhoneProbeEvent *> *batch = nil;
    void (^handler)(GSMPhoneProbeEvent *) = nil;
    [_lock lock];
    if (_pendingPhoneProbes.count > 0 && _phoneProbeHandler) {
        batch = [_pendingPhoneProbes copy];
        [_pendingPhoneProbes removeAllObjects];
        handler = _phoneProbeHandler;
    } else if (_pendingPhoneProbes.count > 0) {
        [_pendingPhoneProbes removeAllObjects];
    }
    [_lock unlock];

    if (handler && batch.count > 0) {
        for (GSMPhoneProbeEvent *ev in batch) {
            handler(ev);
        }
    }
}

- (void)scanStandalonePhoneAroundOffsetLocked:(size_t)hitOffset
                                     inBuffer:(const uint8_t *)buf
                                       length:(size_t)bufLen
                                    sourceTag:(NSString *)sourceTag {
    if (!buf || bufLen < 24 || hitOffset >= bufLen) return;
    size_t minScan = (hitOffset > 24576) ? (hitOffset - 24576) : 0;
    size_t textStart = hitOffset;
    while (textStart > minScan && isLikelyJSONTextByte(buf[textStart - 1])) {
        textStart--;
    }

    for (size_t pos = textStart; pos <= hitOffset; pos++) {
        if (buf[pos] != '{') continue;
        size_t look = pos + 1;
        while (look < bufLen && (buf[look] == ' ' || buf[look] == '\n' || buf[look] == '\r' || buf[look] == '\t')) {
            look++;
        }
        if (look >= bufLen || buf[look] != '"') continue;

        int depth = 0;
        BOOL inString = NO;
        BOOL escaped = NO;
        size_t maxEnd = MIN(bufLen, pos + kMaxOrderJSONBytes);
        size_t endPos = 0;
        for (size_t cur = pos; cur < maxEnd; cur++) {
            uint8_t c = buf[cur];
            if (!isLikelyJSONTextByte(c)) break;
            if (inString) {
                if (escaped) escaped = NO;
                else if (c == '\\') escaped = YES;
                else if (c == '"') inString = NO;
            } else {
                if (c == '"') inString = YES;
                else if (c == '{') depth++;
                else if (c == '}') {
                    depth--;
                    if (depth == 0) {
                        endPos = cur;
                        break;
                    }
                }
            }
        }
        if (endPos > pos && endPos < hitOffset) {
            pos = endPos;
            continue;
        }
        if (endPos >= hitOffset && (endPos - pos) >= 16) {
            NSData *slice = [NSData dataWithBytesNoCopy:(void *)(buf + pos) length:(endPos - pos + 1) freeWhenDone:NO];
            id jsonObj = [NSJSONSerialization JSONObjectWithData:slice options:0 error:nil];
            if ([jsonObj isKindOfClass:[NSDictionary class]]) {
                NSDictionary *dict = (NSDictionary *)jsonObj;
                GSMPhoneProbeEvent *ev = [GSMOrderPayloadSniffer extractPhoneProbeFromJSONDictionary:dict sourceTag:sourceTag];
                if (ev && (ev.phoneKeyNames.count > 0 || ev.primaryNormalizedPhone.length > 0)) {
                    [self queuePhoneProbeLockedIfNeeded:ev];
                    return;
                }
            }
        }
    }
}

+ (BOOL)extractDoubleValueFromStatsObj:(id)raw outValue:(double *)outVal {
    if (!raw || [raw isKindOfClass:[NSNull class]]) return NO;
    if ([raw isKindOfClass:[NSDictionary class]]) {
        NSDictionary *sub = (NSDictionary *)raw;
        for (NSString *k in @[@"value", @"rate", @"percent", @"percentage", @"current"]) {
            if ([self extractDoubleValueFromStatsObj:sub[k] outValue:outVal]) return YES;
        }
        return NO;
    }
    if ([raw isKindOfClass:[NSNumber class]]) {
        double v = [raw doubleValue];
        if (isfinite(v) && v >= 0.0 && v <= 100.0) {
            if (outVal) *outVal = v;
            return YES;
        }
        return NO;
    }
    if ([raw isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        s = [s stringByReplacingOccurrencesOfString:@"%" withString:@""];
        s = [s stringByReplacingOccurrencesOfString:@"," withString:@"."];
        if (s.length == 0 || s.length > 16) return NO;
        NSScanner *sc = [NSScanner scannerWithString:s];
        double v = 0.0;
        if ([sc scanDouble:&v] && isfinite(v) && v >= 0.0 && v <= 100.0) {
            if (outVal) *outVal = v;
            return YES;
        }
    }
    return NO;
}

+ (BOOL)parseDriverStatsFromJSONDictionary:(NSDictionary *)rootDict
                      outAcceptanceRatePct:(double *)outPct
                                   outRank:(NSString * __strong *)outRank {
    if (![rootDict isKindOfClass:[NSDictionary class]]) return NO;

    NSMutableArray<NSDictionary *> *scopes = [NSMutableArray arrayWithCapacity:6];
    NSDictionary *base = [rootDict[@"data"] isKindOfClass:[NSDictionary class]] ? rootDict[@"data"] : rootDict;
    [scopes addObject:base];
    for (NSString *subKey in @[@"current_period", @"currentPeriod", @"driver_index", @"driverIndex", @"statistics", @"index_info", @"rank_info"]) {
        if ([base[subKey] isKindOfClass:[NSDictionary class]]) {
            [scopes addObject:base[subKey]];
        }
    }
    if (base != rootDict) {
        [scopes addObject:rootDict];
    }

    double rawRate = -1.0;
    BOOL hasStatsContext = NO;
    NSString *rankStr = @"";

    for (NSDictionary *sc in scopes) {
        if (sc[@"completion_rate"] || sc[@"cancel_rate"] || sc[@"cancellation_rate"] ||
            sc[@"rank"] || sc[@"status_level"] || sc[@"projected_rank"] ||
            sc[@"percentile"] || sc[@"percentile_text"] || sc[@"current_period"] ||
            sc[@"total_trip"] || sc[@"total_trips"] || sc[@"total_order"] || sc[@"total_orders"]) {
            hasStatsContext = YES;
        }
        if (rankStr.length == 0) {
            for (NSString *rk in @[@"rank", @"status_level", @"statusLevel", @"projected_rank", @"projectedRank", @"rank_type"]) {
                id rv = sc[rk];
                if ([rv isKindOfClass:[NSString class]] && [(NSString *)rv length] > 0 && [(NSString *)rv length] <= 32) {
                    rankStr = [(NSString *)rv lowercaseString];
                    break;
                }
            }
        }
        if (rawRate < 0.0) {
            for (NSString *ak in @[@"acceptance_rate", @"acceptanceRate", @"diagnostic_acceptance_rate", @"diagnosticAcceptanceRate"]) {
                double v = 0.0;
                if ([self extractDoubleValueFromStatsObj:sc[ak] outValue:&v]) {
                    // Reject bare 0.0 unless sibling driver-stats/DriverIndex fields confirm this is a real stats payload
                    if (v > 0.0 || hasStatsContext || [sc[ak] isKindOfClass:[NSDictionary class]]) {
                        rawRate = v;
                        break;
                    }
                }
            }
        }
    }

    if (rawRate < 0.0) return NO;
    // Normalize 0..1 ratio (e.g. 0.625 -> 62.5%) vs 0..100 percentage (e.g. 62.5 -> 62.5%)
    double pct = (rawRate > 0.0 && rawRate <= 1.0) ? (rawRate * 100.0) : rawRate;
    if (!isfinite(pct) || pct < 0.0 || pct > 100.0) return NO;

    if (outPct)  *outPct  = pct;
    if (outRank) *outRank = rankStr ?: @"";
    return YES;
}

- (void)setDriverStatsProbeHandler:(void (^)(double acceptanceRatePct, NSString *rankRaw, NSString *sourceTag))handler {
    [_lock lock];
    _driverStatsProbeHandler = [handler copy];
    if (!handler) {
        _lastDriverStatsSig = nil;
        _lastFreshDriverStatsEpoch = 0.0;
        [_pendingDriverStatsProbes removeAllObjects];
    }
    [_lock unlock];
}

- (BOOL)extractDriverStatsAroundOffsetLocked:(size_t)hitOffset
                                    inBuffer:(const uint8_t *)buf
                                      length:(size_t)bufLen
                                      outPct:(double *)outPct
                                     outRank:(NSString * __strong *)outRank {
    if (!buf || bufLen < 32 || hitOffset >= bufLen) return NO;

    size_t minScan = (hitOffset > 16384) ? (hitOffset - 16384) : 0;
    size_t textStart = hitOffset;
    while (textStart > minScan && isLikelyJSONTextByte(buf[textStart - 1])) {
        textStart--;
    }

    for (size_t pos = textStart; pos <= hitOffset; pos++) {
        if (buf[pos] != '{') continue;
        size_t look = pos + 1;
        while (look < bufLen && (buf[look] == ' ' || buf[look] == '\n' || buf[look] == '\r' || buf[look] == '\t')) look++;
        if (look >= bufLen || buf[look] != '"') continue;

        int depth = 0;
        BOOL inString = NO, escaped = NO;
        size_t maxEnd = MIN(bufLen, pos + 32768);
        size_t endPos = 0;
        for (size_t cur = pos; cur < maxEnd; cur++) {
            uint8_t c = buf[cur];
            if (!isLikelyJSONTextByte(c)) break;
            if (inString) {
                if (escaped) escaped = NO;
                else if (c == '\\') escaped = YES;
                else if (c == '"') inString = NO;
            } else {
                if (c == '"') inString = YES;
                else if (c == '{') depth++;
                else if (c == '}') {
                    depth--;
                    if (depth == 0) {
                        endPos = cur;
                        break;
                    }
                }
            }
        }
        if (endPos <= hitOffset || (endPos - pos) < 20) continue;

        NSData *slice = [NSData dataWithBytesNoCopy:(void *)(buf + pos) length:(endPos - pos + 1) freeWhenDone:NO];
        id jsonObj = [NSJSONSerialization JSONObjectWithData:slice options:0 error:nil];
        if (![jsonObj isKindOfClass:[NSDictionary class]]) continue;

        double pct = -1.0;
        NSString *rank = @"";
        if ([GSMOrderPayloadSniffer parseDriverStatsFromJSONDictionary:(NSDictionary *)jsonObj
                                                  outAcceptanceRatePct:&pct
                                                               outRank:&rank]) {
            if (outPct)  *outPct  = pct;
            if (outRank) *outRank = rank ?: @"";
            return YES;
        }
    }
    return NO;
}

- (void)flushPendingDriverStatsProbes {
    NSArray<NSDictionary *> *batch = nil;
    void (^handler)(double, NSString *, NSString *) = nil;
    [_lock lock];
    if (_pendingDriverStatsProbes.count > 0 && _driverStatsProbeHandler) {
        batch = [_pendingDriverStatsProbes copy];
        [_pendingDriverStatsProbes removeAllObjects];
        handler = _driverStatsProbeHandler;
    } else if (_pendingDriverStatsProbes.count > 0) {
        [_pendingDriverStatsProbes removeAllObjects];
    }
    [_lock unlock];

    if (handler && batch.count > 0) {
        for (NSDictionary *ev in batch) {
            handler([ev[@"pct"] doubleValue], ev[@"rank"] ?: @"", ev[@"src"] ?: @"WAL");
        }
    }
}

- (void)scanRawBuffer:(const uint8_t *)buf
               length:(size_t)len
         targetULIDs:(NSArray<NSString *> *)targetULIDs
            sourceTag:(NSString *)sourceTag
       intoCandidates:(NSMutableArray<GSMSniffedOrder *> *)candidates {
    if (!buf || len < 60 || !candidates) return;

    // 1A. Search for specific active ULIDs first (O(N) memmem, <0.1ms)
    for (NSString *ulid in targetULIDs) {
        if (_parsedOrderCache[ulid]) {
            if (![candidates containsObject:_parsedOrderCache[ulid]]) {
                [candidates addObject:_parsedOrderCache[ulid]];
            }
            continue;
        }
        const char *needle = [ulid UTF8String];
        if (!needle) continue;
        size_t needleLen = 26;
        const uint8_t *cur = buf;
        size_t rem = len;
        while (rem >= needleLen) {
            const uint8_t *hit = (const uint8_t *)memmem(cur, rem, needle, needleLen);
            if (!hit) break;
            size_t hitOff = (size_t)(hit - buf);
            GSMSniffedOrder *ord = [self extractOrderAroundOffset:hitOff inBuffer:buf length:len sourceTag:sourceTag];
            if (ord) {
                [self queuePartnerProbeLockedIfNeeded:ord];
                [self queuePhoneProbeLockedIfNeeded:ord.phoneProbeEvent];
                if (![_handledOrderIds containsObject:ord.orderId]) {
                    [self cacheParsedOrder:ord];
                    [candidates addObject:ord];
                    break;
                }
            }
            size_t adv = (size_t)(hit - cur) + needleLen;
            cur += adv;
            rem -= adv;
        }
    }

    // 1B. Also scan for any recent JSON containing "fee_breakdown", "service_type", "shuttle_path", "fee_data", "partner_trip_id", or "total_fee"
    static const char *kAnchors[6] = {
        "\"fee_breakdown\"",
        "\"service_type\"",
        "\"shuttle_path\"",
        "\"fee_data\"",
        "\"partner_trip_id\"",
        "\"total_fee\""
    };
    static const size_t kAnchorLens[6] = { 15, 14, 14, 10, 17, 11 };

    for (int a = 0; a < 6; a++) {
        const char *needle = kAnchors[a];
        size_t needleLen   = kAnchorLens[a];
        const uint8_t *cur = buf;
        size_t rem         = len;
        int hitsChecked    = 0;

        while (rem >= needleLen && hitsChecked < 24) {
            const uint8_t *hit = (const uint8_t *)memmem(cur, rem, needle, needleLen);
            if (!hit) break;
            hitsChecked++;
            size_t hitOff = (size_t)(hit - buf);
            GSMSniffedOrder *ord = [self extractOrderAroundOffset:hitOff inBuffer:buf length:len sourceTag:sourceTag];
            if (ord) {
                [self queuePartnerProbeLockedIfNeeded:ord];
                [self queuePhoneProbeLockedIfNeeded:ord.phoneProbeEvent];
                if (![_handledOrderIds containsObject:ord.orderId]) {
                    [self cacheParsedOrder:ord];
                    BOOL exists = NO;
                    for (GSMSniffedOrder * existing in candidates) {
                        if ([existing.orderId isEqualToString:ord.orderId]) {
                            exists = YES;
                            break;
                        }
                    }
                    if (!exists) {
                        [candidates addObject:ord];
                    }
                }
            }
            size_t adv = (size_t)(hit - cur) + needleLen;
            cur += adv;
            rem -= adv;
        }
    }

    // 1C. Passive GSM Statistics / DriverIndexInfo acceptance_rate scan (newest-only per buffer to prevent ping-pong!)
    if (_driverStatsProbeHandler) {
        BOOL isHistoricalStore = ([sourceTag isEqualToString:@"CacheDB"] || [sourceTag isEqualToString:@"LibCache"]);
        double nowStats = [[NSDate date] timeIntervalSince1970];
        if (!(isHistoricalStore && _lastFreshDriverStatsEpoch > 0.0 && (nowStats - _lastFreshDriverStatsEpoch) < 600.0)) {
            static const char *kARNeedle = "acceptance_rate\"";
            const size_t kARLen = 16;
            size_t hitOffsets[16];
            int arHits = 0;
            const uint8_t *cur = buf;
            size_t rem = len;
            while (rem >= kARLen && arHits < 16) {
                const uint8_t *hit = (const uint8_t *)memmem(cur, rem, kARNeedle, kARLen);
                if (!hit) break;
                hitOffsets[arHits++] = (size_t)(hit - buf);
                size_t adv = (size_t)(hit - cur) + kARLen;
                cur += adv;
                rem -= adv;
            }
            // Walk BACKWARD from the newest (highest-offset) match in the buffer so old records never flip _lastDriverStatsSig!
            for (int idx = arHits - 1; idx >= 0; idx--) {
                double pct = -1.0;
                NSString *rank = @"";
                if ([self extractDriverStatsAroundOffsetLocked:hitOffsets[idx]
                                                      inBuffer:buf
                                                        length:len
                                                        outPct:&pct
                                                       outRank:&rank]) {
                    if (!isHistoricalStore) {
                        _lastFreshDriverStatsEpoch = nowStats;
                    }
                    NSString *sig = [NSString stringWithFormat:@"%.1f|%@", pct, rank ?: @""];
                    if (![_lastDriverStatsSig isEqualToString:sig]) {
                        _lastDriverStatsSig = sig;
                        if (_pendingDriverStatsProbes.count < 4) {
                            [_pendingDriverStatsProbes addObject:@{
                                @"pct": @(pct),
                                @"rank": rank ?: @"",
                                @"src": sourceTag ?: @"WAL"
                            }];
                        }
                    }
                    break;
                }
            }
        }
    }

    // 1D. Passive Customer Phone / Contact Telemetry scan (catches standalone call/trip JSONs without fee/service keys)
    if (_phoneProbeHandler) {
        static const char *kPhoneNeedles[3] = { "phone", "Phone", "mobile" };
        static const size_t kPhoneNeedleLens[3] = { 5, 5, 6 };
        for (int pn = 0; pn < 3; pn++) {
            const uint8_t *cur = buf;
            size_t rem = len;
            int pHits = 0;
            while (rem >= kPhoneNeedleLens[pn] && pHits < 16) {
                const uint8_t *hit = (const uint8_t *)memmem(cur, rem, kPhoneNeedles[pn], kPhoneNeedleLens[pn]);
                if (!hit) break;
                pHits++;
                [self scanStandalonePhoneAroundOffsetLocked:(size_t)(hit - buf) inBuffer:buf length:len sourceTag:sourceTag];
                size_t adv = (size_t)(hit - cur) + kPhoneNeedleLens[pn];
                cur += adv;
                rem -= adv;
            }
        }

        // 1E. Raw binary/plist/SQLite customer-scoped phone key scan (for non-JSON containers)
        static const char *kBinCustNeedles[4] = {
            "customer_phone", "passenger_phone", "receiver_phone", "sender_phone"
        };
        static const size_t kBinCustLens[4] = { 14, 15, 14, 12 };
        for (int bn = 0; bn < 4; bn++) {
            const uint8_t *cur = buf;
            size_t rem = len;
            int bHits = 0;
            while (rem >= kBinCustLens[bn] && bHits < 8) {
                const uint8_t *hit = (const uint8_t *)memmem(cur, rem, kBinCustNeedles[bn], kBinCustLens[bn]);
                if (!hit) break;
                bHits++;
                size_t keyEnd = (size_t)(hit - buf) + kBinCustLens[bn];
                size_t winEnd = MIN(len, keyEnd + 96);
                for (size_t p = keyEnd; p + 9 <= winEnd; p++) {
                    uint8_t ch = buf[p];
                    if (!(ch == '+' || ch == '0' || ch == '8')) continue;
                    if (p > keyEnd && buf[p - 1] >= '0' && buf[p - 1] <= '9') continue;
                    size_t q = p;
                    while (q < winEnd && (q - p) < 20) {
                        uint8_t qc = buf[q];
                        if ((qc >= '0' && qc <= '9') || qc == '+' || qc == ' ' || qc == '-' || qc == '.') {
                            q++;
                        } else {
                            break;
                        }
                    }
                    if (q > p + 8) {
                        NSString *rawTok = [[NSString alloc] initWithBytes:(buf + p) length:(q - p) encoding:NSASCIIStringEncoding];
                        BOOL isMasked = NO;
                        NSString *norm = [GSMOrderPayloadSniffer normalizeVNPhoneNumber:rawTok outIsMasked:&isMasked];
                        if (norm.length >= 9) {
                            GSMPhoneProbeEvent *bev = [[GSMPhoneProbeEvent alloc] init];
                            bev.orderId = @"";
                            bev.orderStatus = @"?";
                            bev.pickupStatus = @"?";
                            bev.serviceDisplayName = @"RawContainer";
                            bev.primaryNormalizedPhone = norm;
                            NSString *kLabel = [NSString stringWithUTF8String:kBinCustNeedles[bn]] ?: @"customer_phone";
                            bev.phoneFindings = @[ [NSString stringWithFormat:@"%@=%@", kLabel, norm] ];
                            bev.phoneKeyNames = @[ kLabel ];
                            bev.sniffSourceTag = [NSString stringWithFormat:@"%@-Bin", sourceTag ?: @"Disk"];
                            [self queuePhoneProbeLockedIfNeeded:bev];
                            break;
                        }
                    }
                }
                size_t adv = (size_t)(hit - cur) + kBinCustLens[bn];
                cur += adv;
                rem -= adv;
            }
        }
    }
}

- (void)scanFileTailAtPath:(NSString *)filePath
                 maxAgeSec:(double)maxAgeSec
                  nowEpoch:(double)now
               targetULIDs:(NSArray<NSString *> *)targetULIDs
                 sourceTag:(NSString *)sourceTag
            intoCandidates:(NSMutableArray<GSMSniffedOrder *> *)candidates {
    const char *cPath = [filePath fileSystemRepresentation];
    if (!cPath) return;
    struct stat st;
    if (stat(cPath, &st) != 0 || !S_ISREG(st.st_mode)) return;
    if (st.st_size < 64) return;
    if (maxAgeSec > 0.0 && (now - (double)st.st_mtimespec.tv_sec) > maxAgeSec) return;

    // Fast Stat Fingerprint Check (0.002ms):
    // If file mtime + size + active ULID list haven't changed since last check, skip open/pread/memmem completely!
    NSString *firstUlid = targetULIDs.firstObject ?: @"";
    NSString *statSig = [NSString stringWithFormat:@"%ld:%ld:%lld:%@",
                         (long)st.st_mtimespec.tv_sec,
                         (long)st.st_mtimespec.tv_nsec,
                         (long long)st.st_size,
                         firstUlid];
    NSString *prevSig = _fileStatCache[filePath];
    if (prevSig && [prevSig isEqualToString:statSig]) {
        return;
    }
    if (_fileStatCache.count >= 512) {
        [_fileStatCache removeAllObjects];
    }
    _fileStatCache[filePath] = statSig;

    NSNumber *prevSizeNum = _fileLastSizeMap[filePath];
    off_t prevSize = prevSizeNum ? (off_t)[prevSizeNum longLongValue] : 0;
    if (_fileLastSizeMap.count >= 512) {
        [_fileLastSizeMap removeAllObjects];
    }
    _fileLastSizeMap[filePath] = @(st.st_size);

    int fd = open(cPath, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return;

    size_t maxRead = kMaxDiskTailReadBytes; // 256 KB
    uint8_t *buf = _reusableFileBuf ?: (uint8_t *)malloc(maxRead);
    if (buf) {
        NSUInteger beforeCount = candidates.count;
        BOOL matchedTarget = NO;

        // 1. Delta-Offset Fast Read (<0.05ms):
        // When the file grew by <= 224KB since last scan, read ONLY the newly appended bytes (+32KB overlap) first!
        if (prevSize > 0 && st.st_size > prevSize && (st.st_size - prevSize) < (off_t)(maxRead - 32768)) {
            off_t deltaStart = (prevSize > 32768) ? (prevSize - 32768) : 0;
            size_t deltaLen = (size_t)(st.st_size - deltaStart);
            if (deltaLen > maxRead) deltaLen = maxRead;
            ssize_t dn = pread(fd, buf, deltaLen, deltaStart);
            if (dn > 64) {
                [self scanRawBuffer:buf length:(size_t)dn targetULIDs:targetULIDs sourceTag:sourceTag intoCandidates:candidates];
                if (firstUlid.length == 26 && _parsedOrderCache[firstUlid] != nil) {
                    matchedTarget = YES;
                } else if (firstUlid.length == 0 && candidates.count > beforeCount) {
                    matchedTarget = YES;
                }
            }
        }

        // 2. Tail 256KB Read:
        if (!matchedTarget) {
            size_t readLen = ((size_t)st.st_size > maxRead) ? maxRead : (size_t)st.st_size;
            off_t startOff = ((size_t)st.st_size > maxRead) ? (st.st_size - (off_t)maxRead) : 0;
            ssize_t n = pread(fd, buf, readLen, startOff);
            if (n > 64) {
                [self scanRawBuffer:buf length:(size_t)n targetULIDs:targetULIDs sourceTag:sourceTag intoCandidates:candidates];
                if (firstUlid.length == 26 && _parsedOrderCache[firstUlid] != nil) {
                    matchedTarget = YES;
                } else if (firstUlid.length == 0 && candidates.count > beforeCount) {
                    matchedTarget = YES;
                }
            }
        }

        // 3. SQLite WAL Checkpoint Wrap-Around Head Read:
        // When SQLite checkpoints Cache.db-wal, the file size stays >256KB on disk while new frames wrap around to offset 32 (Head)!
        if ((!matchedTarget || (_phoneProbeHandler != nil && st.st_size == prevSize)) && (size_t)st.st_size > maxRead) {
            size_t headLen = MIN(maxRead, (size_t)st.st_size);
            ssize_t hn = pread(fd, buf, headLen, 0);
            if (hn > 64) {
                [self scanRawBuffer:buf length:(size_t)hn targetULIDs:targetULIDs sourceTag:sourceTag intoCandidates:candidates];
            }
        }

        if (buf != _reusableFileBuf) {
            free(buf);
        }
    }
    close(fd);
}

- (void)scanRecentFilesInDirectory:(NSString *)dirPath
                         maxAgeSec:(double)maxAgeSec
                          maxDepth:(int)maxDepth
                          nowEpoch:(double)now
                       targetULIDs:(NSArray<NSString *> *)targetULIDs
                         sourceTag:(NSString *)sourceTag
                    intoCandidates:(NSMutableArray<GSMSniffedOrder *> *)candidates {
    const char *dirC = [dirPath fileSystemRepresentation];
    if (!dirC) return;
    DIR *dir = opendir(dirC);
    if (!dir) return;

    struct dirent *ent = NULL;
    while ((ent = readdir(dir)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        NSString *name = [NSString stringWithUTF8String:ent->d_name];
        if (!name) continue;
        NSString *fullPath = [dirPath stringByAppendingPathComponent:name];
        struct stat st;
        if (stat([fullPath fileSystemRepresentation], &st) != 0) continue;

        if (S_ISDIR(st.st_mode)) {
            if (maxDepth > 0) {
                [self scanRecentFilesInDirectory:fullPath
                                       maxAgeSec:maxAgeSec
                                        maxDepth:(maxDepth - 1)
                                        nowEpoch:now
                                     targetULIDs:targetULIDs
                                       sourceTag:sourceTag
                                  intoCandidates:candidates];
            }
        } else if (S_ISREG(st.st_mode)) {
            if (st.st_size >= 64 && (now - (double)st.st_mtimespec.tv_sec) <= maxAgeSec) {
                [self scanFileTailAtPath:fullPath
                               maxAgeSec:maxAgeSec
                                nowEpoch:now
                             targetULIDs:targetULIDs
                               sourceTag:sourceTag
                          intoCandidates:candidates];
            }
        }
    }
    closedir(dir);
}

- (void)scanDiskCachesWithConfig:(FilterConfig *)config
                     targetULIDs:(NSArray<NSString *> *)targetULIDs
                  intoCandidates:(NSMutableArray<GSMSniffedOrder *> *)candidates {
    // Seed candidates with any already-parsed orders in memory so _fileStatCache skips never hide cached orders
    for (NSString *uid in _parsedOrderLRU) {
        GSMSniffedOrder *cachedOrd = _parsedOrderCache[uid];
        if (cachedOrd && ![_handledOrderIds containsObject:cachedOrd.orderId] && ![candidates containsObject:cachedOrd]) {
            [candidates addObject:cachedOrd];
        }
    }

    [self ensureGSMContainerPathsResolvedWithConfig:config];
    if (_cachedContainerPath.length == 0 && _cachedCacheDirPath.length == 0) return;

    void (^scanDiskBlock)(void) = ^{
        double now = [[NSDate date] timeIntervalSince1970];

        // 1. Scan Cache.db-wal & Cache.db & fsCachedData in Library/Caches/vn.gsm.md
        if (self->_cachedCacheDirPath.length > 0) {
            double dbMaxAge = (targetULIDs.count > 0) ? 300.0 : 120.0;
            [self scanFileTailAtPath:[self->_cachedCacheDirPath stringByAppendingPathComponent:@"Cache.db-wal"]
                           maxAgeSec:dbMaxAge
                            nowEpoch:now
                         targetULIDs:targetULIDs
                           sourceTag:@"CacheWAL"
                      intoCandidates:candidates];
            [self scanFileTailAtPath:[self->_cachedCacheDirPath stringByAppendingPathComponent:@"Cache.db"]
                           maxAgeSec:dbMaxAge
                            nowEpoch:now
                         targetULIDs:targetULIDs
                           sourceTag:@"CacheDB"
                      intoCandidates:candidates];
            [self scanRecentFilesInDirectory:[self->_cachedCacheDirPath stringByAppendingPathComponent:@"fsCachedData"]
                                   maxAgeSec:180.0
                                    maxDepth:0
                                    nowEpoch:now
                                 targetULIDs:targetULIDs
                                   sourceTag:@"FSCache"
                              intoCandidates:candidates];
        }

        // 2. Scan broader container dirs: every 0.8s if target missing, OR every 3.5s when phoneProbeHandler is active
        // so secondary caches (Library/Caches, Documents, AppSupp, tmp) are still audited for active-trip contact payloads.
        BOOL alreadyHasTarget = (targetULIDs.count > 0 && self->_parsedOrderCache[targetULIDs.firstObject] != nil);
        BOOL needDeepScan = (!alreadyHasTarget && (now - self->_lastDeepDirScanEpoch) >= 0.80) ||
                            (self->_phoneProbeHandler != nil && (now - self->_lastDeepDirScanEpoch) >= 3.50);
        if (needDeepScan && self->_cachedContainerPath.length > 0) {
            self->_lastDeepDirScanEpoch = now;
            NSArray<NSArray<NSString *> *> *containerDirs = @[
                @[ [self->_cachedContainerPath stringByAppendingPathComponent:@"Library/Caches"],              @"LibCache" ],
                @[ [self->_cachedContainerPath stringByAppendingPathComponent:@"Documents"],                   @"Docs"     ],
                @[ [self->_cachedContainerPath stringByAppendingPathComponent:@"Library/Application Support"], @"AppSupp"  ],
                @[ [self->_cachedContainerPath stringByAppendingPathComponent:@"tmp"],                         @"Tmp"      ]
            ];
            for (NSArray<NSString *> *dEntry in containerDirs) {
                [self scanRecentFilesInDirectory:dEntry[0]
                                       maxAgeSec:120.0
                                        maxDepth:1
                                        nowEpoch:now
                                     targetULIDs:targetULIDs
                                       sourceTag:dEntry[1]
                                  intoCandidates:candidates];
            }
        }
        if (candidates.count == 0) {
            [self->_fileStatCache removeAllObjects];
        }
    };

    NSString *probePath = _cachedContainerPath.length > 0 ? _cachedContainerPath : _cachedCacheDirPath;
    if (probePath.length > 0 && access([probePath fileSystemRepresentation], R_OK) == 0) {
        scanDiskBlock();
    } else {
        [self performWithRootPrivileges:scanDiskBlock];
    }
}

#pragma mark - Layer 2: Passive Mach VM Heap Reader (Opportunistic via dlsym when kernel permits)

- (pid_t)findRunningDriverPIDWithConfig:(FilterConfig *)config {
    double now = [[NSDate date] timeIntervalSince1970];
    if (_cachedDriverPid > 1 && (now - _lastPidLookupEpoch) < 2.0) {
        if (kill(_cachedDriverPid, 0) == 0) {
            return _cachedDriverPid;
        }
    }
    _lastPidLookupEpoch = now;

    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t len = 0;
    if (sysctl(mib, 4, NULL, &len, NULL, 0) != 0 || len == 0) return 0;

    struct kinfo_proc *procs = (struct kinfo_proc *)malloc(len);
    if (!procs) return 0;

    pid_t foundPid = 0;
    NSString *cfgExec = config.driverAppExecName.length > 0 ? config.driverAppExecName : @"Driver";
    const char *cfgExecC = [cfgExec UTF8String];

    if (sysctl(mib, 4, procs, &len, NULL, 0) == 0) {
        size_t count = len / sizeof(struct kinfo_proc);
        for (size_t i = 0; i < count; i++) {
            pid_t p = procs[i].kp_proc.p_pid;
            if (p <= 1) continue;
            const char *comm = procs[i].kp_proc.p_comm;
            if (strcmp(comm, "Driver") == 0 ||
                (cfgExecC && strncmp(comm, cfgExecC, 15) == 0)) {
                foundPid = p;
                break;
            }
        }
    }
    free(procs);
    _cachedDriverPid = foundPid;
    return foundPid;
}

- (void)scanDriverProcessHeapWithConfig:(FilterConfig *)config
                            targetULIDs:(NSArray<NSString *> *)targetULIDs
                         intoCandidates:(NSMutableArray<GSMSniffedOrder *> *)candidates {
#ifdef GIAGOC_ULTRA_LITE
    (void)config; (void)targetULIDs; (void)candidates;
    return;
#else
    if (!_reusableScanBuf) return;

    static task_for_pid_f sTaskForPid = NULL;
    static mach_vm_region_recurse_f sVmRegionRecurse = NULL;
    static mach_vm_read_overwrite_f sVmReadOverwrite = NULL;
    static dispatch_once_t sMachSymOnce;
    dispatch_once(&sMachSymOnce, ^{
        sTaskForPid      = (task_for_pid_f)dlsym(RTLD_DEFAULT, "task_for_pid");
        sVmRegionRecurse = (mach_vm_region_recurse_f)dlsym(RTLD_DEFAULT, "mach_vm_region_recurse");
        sVmReadOverwrite = (mach_vm_read_overwrite_f)dlsym(RTLD_DEFAULT, "mach_vm_read_overwrite");
    });
    if (!sTaskForPid || !sVmRegionRecurse || !sVmReadOverwrite) return;

    double now = [[NSDate date] timeIntervalSince1970];
    // Throttle full heap scan to at most once every 140ms to keep CPU/thermal impact at ~0%
    if ((now - _lastHeapScanEpoch) < 0.14) return;
    _lastHeapScanEpoch = now;

    pid_t driverPid = [self findRunningDriverPIDWithConfig:config];
    if (driverPid <= 1 || driverPid == _deniedTaskForPid) return;

    // Acquire Mach task port right; if kernel denies task_for_pid for this PID (standard non-jailbroken TrollStore),
    // cache _deniedTaskForPid = driverPid so we NEVER waste syscalls or euid switches on this PID again!
    __block mach_port_t task = MACH_PORT_NULL;
    kern_return_t kr = sTaskForPid(mach_task_self(), driverPid, &task);
    if (kr != KERN_SUCCESS || !MACH_PORT_VALID(task)) {
        [self performWithRootPrivileges:^{
            sTaskForPid(mach_task_self(), driverPid, &task);
        }];
    }
    if (!MACH_PORT_VALID(task)) {
        _deniedTaskForPid = driverPid;
        return;
    }

    @try {
        mach_vm_address_t addr = 0;
        mach_vm_size_t size    = 0;
        natural_t depth        = 0;
        size_t totalBytesScanned = 0;
        const size_t kMaxHeapScanPerTick = 28 * 1024 * 1024; // Cap to 28 MB of active MALLOC heap per scan (~2-5ms)

        while (totalBytesScanned < kMaxHeapScanPerTick) {
            vm_region_submap_info_data_64_t info;
            mach_msg_type_number_t count = VM_REGION_SUBMAP_INFO_COUNT_64;
            kr = sVmRegionRecurse(task, &addr, &size, &depth, (vm_region_recurse_info_t)&info, &count);
            if (kr != KERN_SUCCESS) break;

            if (info.is_submap) {
                depth++;
                continue;
            }

            mach_vm_address_t regionStart = addr;
            mach_vm_size_t regionSize     = size;
            addr += size;

            // Stop before shared dyld system cache (0x180000000+)
            if (regionStart >= 0x180000000ULL) break;

            // Skip unpopulated virtual reservations (0 resident pages in RAM)
            if (info.pages_resident == 0) {
                continue;
            }

            // Only inspect readable + writable, non-executable user heap/data regions (<= 16 MB each)
            BOOL isRWData = ((info.protection & VM_PROT_READ) != 0) &&
                            ((info.protection & VM_PROT_WRITE) != 0) &&
                            ((info.protection & VM_PROT_EXECUTE) == 0);
            if (!isRWData || regionSize < 4096 || regionSize > (16 * 1024 * 1024)) {
                continue;
            }

            // Only scan MALLOC / Foundation / anonymous heap tags where Swift/ObjC JSON buffers reside
            unsigned int tag = info.user_tag;
            BOOL isHeapTag = (tag == 0 ||
                              tag == VM_MEMORY_MALLOC ||
                              tag == VM_MEMORY_MALLOC_SMALL ||
                              tag == VM_MEMORY_MALLOC_LARGE ||
                              tag == VM_MEMORY_MALLOC_HUGE ||
                              tag == VM_MEMORY_MALLOC_TINY ||
                              tag == VM_MEMORY_MALLOC_LARGE_REUSABLE ||
                              tag == VM_MEMORY_MALLOC_LARGE_REUSED ||
                              tag == VM_MEMORY_MALLOC_NANO ||
                              tag == VM_MEMORY_MALLOC_MEDIUM ||
                              tag == VM_MEMORY_FOUNDATION ||
                              tag == 40);
            if (!isHeapTag) {
                continue;
            }

            // Read region in 64KB chunks with 8KB overlap so JSON spanning chunk boundaries is never split
            mach_vm_address_t curOffset = 0;
            while (curOffset < regionSize && totalBytesScanned < kMaxHeapScanPerTick) {
                mach_vm_size_t toRead = MIN((mach_vm_size_t)(kHeapScanChunkBytes + kHeapScanOverlap),
                                            regionSize - curOffset);
                if (toRead < 64) break;

                mach_vm_size_t outSize = 0;
                kern_return_t rkr = sVmReadOverwrite(task,
                                                     regionStart + curOffset,
                                                     toRead,
                                                     (mach_vm_address_t)self->_reusableScanBuf,
                                                     &outSize);
                if (rkr == KERN_SUCCESS && outSize >= 64) {
                    totalBytesScanned += (size_t)outSize;
                    [self scanRawBuffer:self->_reusableScanBuf
                                 length:(size_t)outSize
                            targetULIDs:targetULIDs
                              sourceTag:@"RAMHeap"
                         intoCandidates:candidates];
                    if (targetULIDs.count > 0 && candidates.count > 0) {
                        // Found exact target ULID in heap -> stop early!
                        for (GSMSniffedOrder *c in candidates) {
                            if ([c.orderId isEqualToString:targetULIDs.firstObject]) {
                                return;
                            }
                        }
                    }
                }
                if (curOffset + kHeapScanChunkBytes >= regionSize) break;
                curOffset += kHeapScanChunkBytes;
            }
        }
    } @finally {
        mach_port_deallocate(mach_task_self(), task);
    }
#endif
}

#pragma mark - Caching & 3-Lock Verification

- (void)cacheParsedOrder:(GSMSniffedOrder *)ord {
    if (!ord || ord.orderId.length != 26) return;
    GSMSniffedOrder *prev = _parsedOrderCache[ord.orderId];
    if (prev && prev != ord && [prev.orderId isEqualToString:ord.orderId]) {
        // Merge & preserve richer fields from earlier FSCache/CacheWAL frame for the same orderId
        // (e.g., FSCache has partner_id UUID + "Shopee seller"/"Shopee buyer" while a 1s-later CacheWAL omits partner_id!)
        if (ord.partnerId.length == 0 && prev.partnerId.length > 0) ord.partnerId = prev.partnerId;
        if (ord.partnerTripId.length == 0 && prev.partnerTripId.length > 0) ord.partnerTripId = prev.partnerTripId;
        if (!ord.hasPartnerTripIdKey && prev.hasPartnerTripIdKey) ord.hasPartnerTripIdKey = YES;
        if (ord.serviceTypeRaw.length == 0 && prev.serviceTypeRaw.length > 0) ord.serviceTypeRaw = prev.serviceTypeRaw;
        if (ord.serviceDisplayName.length == 0 && prev.serviceDisplayName.length > 0) ord.serviceDisplayName = prev.serviceDisplayName;
        if (ord.pickupName.length == 0 && prev.pickupName.length > 0) ord.pickupName = prev.pickupName;
        if (ord.dropoffName.length == 0 && prev.dropoffName.length > 0) ord.dropoffName = prev.dropoffName;
        if (ord.pickupShortAddress.length == 0 && prev.pickupShortAddress.length > 0) ord.pickupShortAddress = prev.pickupShortAddress;
        if (ord.pickupFullAddress.length == 0 && prev.pickupFullAddress.length > 0) ord.pickupFullAddress = prev.pickupFullAddress;
        if (ord.dropoffShortAddress.length == 0 && prev.dropoffShortAddress.length > 0) ord.dropoffShortAddress = prev.dropoffShortAddress;
        if (ord.dropoffFullAddress.length == 0 && prev.dropoffFullAddress.length > 0) ord.dropoffFullAddress = prev.dropoffFullAddress;
        if (ord.pickupNote.length == 0 && prev.pickupNote.length > 0) ord.pickupNote = prev.pickupNote;
        if (ord.dropoffNote.length == 0 && prev.dropoffNote.length > 0) ord.dropoffNote = prev.dropoffNote;
        if (ord.allNotesCombined.length == 0 && prev.allNotesCombined.length > 0) {
            ord.allNotesCombined = prev.allNotesCombined;
        } else if (prev.allNotesCombined.length > 0 && ![ord.allNotesCombined containsString:prev.allNotesCombined]) {
            ord.allNotesCombined = [NSString stringWithFormat:@"%@ | %@", ord.allNotesCombined, prev.allNotesCombined];
        }
        if (ord.allStopNamesCombined.length == 0 && prev.allStopNamesCombined.length > 0) {
            ord.allStopNamesCombined = prev.allStopNamesCombined;
        } else if (prev.allStopNamesCombined.length > 0 && ![ord.allStopNamesCombined containsString:prev.allStopNamesCombined]) {
            ord.allStopNamesCombined = [NSString stringWithFormat:@"%@ | %@", ord.allStopNamesCombined, prev.allStopNamesCombined];
        }
        if (ord.allAddressesCombined.length == 0 && prev.allAddressesCombined.length > 0) ord.allAddressesCombined = prev.allAddressesCombined;
        if (ord.originalFareVND <= 0 && prev.originalFareVND > 0) ord.originalFareVND = prev.originalFareVND;
        if (ord.totalFeeVND <= 0 && prev.totalFeeVND > 0) ord.totalFeeVND = prev.totalFeeVND;
        if (ord.totalPayVND <= 0 && prev.totalPayVND > 0) ord.totalPayVND = prev.totalPayVND;
        if (ord.pickupDistanceKm <= 0.01 && prev.pickupDistanceKm > 0.01) ord.pickupDistanceKm = prev.pickupDistanceKm;
        if (ord.serverDistanceKm <= 0.01 && prev.serverDistanceKm > 0.01) ord.serverDistanceKm = prev.serverDistanceKm;
        if (!ord.isAutoAccept && prev.isAutoAccept) ord.isAutoAccept = YES;
        if (ord.isExpressDelivery && !ord.isGreenFood) {
            if (prev.isExpress2H) ord.isExpress2H = YES;
            if (prev.isShopeeExpress2H) ord.isShopeeExpress2H = YES;
            if (ord.isExpress2H && !ord.isShopeeExpress2H) {
                if ([GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:ord.pickupName] ||
                    [GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:ord.dropoffName] ||
                    [GSMOrderPayloadSniffer textIndicatesShopeeSellerOrBuyer:ord.allStopNamesCombined] ||
                    [GSMOrderPayloadSniffer partnerIdIndicatesShopee:ord.partnerId]) {
                    ord.isShopeeExpress2H = YES;
                }
            }
        }
    }
    if (!prev) {
        if (_parsedOrderLRU.count >= 24) {
            NSString *oldest = _parsedOrderLRU.firstObject;
            if (oldest) {
                GSMSniffedOrder *oldOrd = _parsedOrderCache[oldest];
                for (NSString *sid in oldOrd.subOrderIds) {
                    if (_parsedOrderCache[sid] == oldOrd) {
                        [_parsedOrderCache removeObjectForKey:sid];
                    }
                }
                [_parsedOrderCache removeObjectForKey:oldest];
                [_parsedOrderLRU removeObjectAtIndex:0];
            }
        }
        [_parsedOrderLRU addObject:ord.orderId];
    }
    _parsedOrderCache[ord.orderId] = ord;
    for (NSString *sid in ord.subOrderIds) {
        if (sid.length == 26) {
            _parsedOrderCache[sid] = ord;
        }
    }
    _latestSniffedOrder = ord;
}

- (GSMSniffedOrder *)cachedOrderForId:(NSString *)orderId {
    if (!orderId || orderId.length == 0) return nil;
    [_lock lock];
    GSMSniffedOrder *found = _parsedOrderCache[orderId];
    [_lock unlock];
    return found;
}

- (void)addSingleIdToHandledSet:(NSString *)uid {
    if (!uid || uid.length == 0) return;
    if (![_handledOrderIds containsObject:uid]) {
        if (_handledOrderQueue.count >= 48) {
            NSString *oldest = _handledOrderQueue.firstObject;
            if (oldest) {
                [_handledOrderIds removeObject:oldest];
                [_handledOrderQueue removeObjectAtIndex:0];
            }
        }
        [_handledOrderIds addObject:uid];
        [_handledOrderQueue addObject:uid];
    }
}

- (void)markOrderHandled:(NSString *)orderId {
    if (!orderId || orderId.length == 0) return;
    [_lock lock];
    GSMSniffedOrder *cached = _parsedOrderCache[orderId];
    [self addSingleIdToHandledSet:orderId];
    if (cached) {
        if (cached.orderId.length == 26) {
            [self addSingleIdToHandledSet:cached.orderId];
        }
        for (NSString *sid in cached.subOrderIds) {
            [self addSingleIdToHandledSet:sid];
        }
    }
    if (_latestSniffedOrder &&
        ([_latestSniffedOrder.orderId isEqualToString:orderId] ||
         [_latestSniffedOrder.subOrderIds containsObject:orderId])) {
        _latestSniffedOrder = nil;
    }
    [_lock unlock];
}

- (BOOL)isOrderIdHandled:(NSString *)orderId {
    if (!orderId || orderId.length == 0) return NO;
    [_lock lock];
    BOOL handled = [_handledOrderIds containsObject:orderId];
    [_lock unlock];
    return handled;
}

- (GSMSniffedOrder *)peekFreshUnverifiedOrderWithConfig:(FilterConfig *)config
                                              maxAgeSec:(double)maxAgeSec {
    [_lock lock];
    @try {
        double now = [[NSDate date] timeIntervalSince1970];
        double effectiveMaxAge = (maxAgeSec > 0.0) ? maxAgeSec : 7.5;
        NSArray<NSString *> *activeULIDs = [self readActiveOrderULIDsFromPreferencesWithConfig:config];

        // 1. Check in-memory cached order first
        if (_latestSniffedOrder &&
            _latestSniffedOrder.orderId.length == 26 &&
            ![_handledOrderIds containsObject:_latestSniffedOrder.orderId]) {
            BOOL isInActivePrefs = [activeULIDs containsObject:_latestSniffedOrder.orderId];
            if (!isInActivePrefs && _latestSniffedOrder.subOrderIds.count > 0) {
                for (NSString *sid in _latestSniffedOrder.subOrderIds) {
                    if ([activeULIDs containsObject:sid]) {
                        isInActivePrefs = YES;
                        break;
                    }
                }
            }
            double orderAge = (_latestSniffedOrder.orderTimestampEpoch > 0.0) ? fabs(now - _latestSniffedOrder.orderTimestampEpoch) : fabs(now - _latestSniffedOrder.sniffedAtEpoch);
            double sniffAge = fabs(now - _latestSniffedOrder.sniffedAtEpoch);
            double effectiveAge = MIN(orderAge, sniffAge);
            BOOL matchesFirstActive = (activeULIDs.count == 0 ||
                                       [activeULIDs.firstObject isEqualToString:_latestSniffedOrder.orderId] ||
                                       (_latestSniffedOrder.subOrderIds.count > 0 && [_latestSniffedOrder.subOrderIds containsObject:activeULIDs.firstObject]));
            if ((isInActivePrefs || effectiveAge <= effectiveMaxAge) && matchesFirstActive) {
                return _latestSniffedOrder;
            }
        }

        // 2. Scan disk caches (Delta-Offset + Head/Tail WAL Reader)
        NSMutableArray<GSMSniffedOrder *> *candidates = [NSMutableArray arrayWithCapacity:6];
        [self scanDiskCachesWithConfig:config targetULIDs:activeULIDs intoCandidates:candidates];

        [candidates sortUsingComparator:^NSComparisonResult(GSMSniffedOrder *a, GSMSniffedOrder *b) {
            return [b.orderId compare:a.orderId];
        }];

        for (GSMSniffedOrder *cand in candidates) {
            if (!cand || cand.orderId.length != 26) continue;
            if ([_handledOrderIds containsObject:cand.orderId]) continue;
            BOOL isInActivePrefs = [activeULIDs containsObject:cand.orderId];
            double orderAge = (cand.orderTimestampEpoch > 0.0) ? fabs(now - cand.orderTimestampEpoch) : fabs(now - cand.sniffedAtEpoch);
            double sniffAge = fabs(now - cand.sniffedAtEpoch);
            double effectiveAge = MIN(orderAge, sniffAge);
            if (isInActivePrefs || effectiveAge <= effectiveMaxAge) {
                _latestSniffedOrder = cand;
                return cand;
            }
        }
        return nil;
    } @catch (NSException *ex) {
        return nil;
    } @finally {
        [_lock unlock];
        [self flushPendingPartnerProbes];
        [self flushPendingPhoneProbes];
    }
}

#pragma mark - 2-Phase Kernel kqueue VNODE Monitor (0% Idle CPU, <0.2ms Wakeup)

- (void)startRealtimeKernelMonitorWithConfigProvider:(FilterConfig *(^)(void))configProvider
                                        eventHandler:(void (^)(NSString *ambushULID, GSMSniffedOrder *sniffedOrder))eventHandler {
    if (!configProvider || !eventHandler) return;
    [_lock lock];
    if (_kqueueMonitorRunning) {
        [_lock unlock];
        return;
    }
    _kqueueMonitorRunning = YES;
    [_lock unlock];

    FilterConfig *(^cfgCopy)(void) = [configProvider copy];
    void (^evtCopy)(NSString *, GSMSniffedOrder *) = [eventHandler copy];

    dispatch_queue_t kqQueue = dispatch_queue_create("com.shadow.pind.kqueue_sniffer", DISPATCH_QUEUE_SERIAL);
    dispatch_async(kqQueue, ^{
        int kq = kqueue();
        if (kq < 0) {
            [self->_lock lock];
            self->_kqueueMonitorRunning = NO;
            [self->_lock unlock];
            return;
        }
        [self->_lock lock];
        self->_kqueueFd = kq;
        [self->_lock unlock];

        int watchedFds[5] = { -1, -1, -1, -1, -1 };
        NSString *watchedPaths[5] = { nil, nil, nil, nil, nil };
        BOOL didInitialBootScan = NO;
        NSUInteger idleTimeoutCount = 0;

        while (YES) {
            @autoreleasepool {
                [self->_lock lock];
                BOOL keepRunning = self->_kqueueMonitorRunning;
                [self->_lock unlock];
                if (!keepRunning) break;

                FilterConfig *cfg = cfgCopy();
                if (!cfg || !cfg.masterEnabled) {
                    for (int i = 0; i < 5; i++) {
                        if (watchedFds[i] >= 0) {
                            close(watchedFds[i]);
                            watchedFds[i] = -1;
                        }
                        watchedPaths[i] = nil;
                    }
                    usleep(500 * 1000);
                    continue;
                }

                [self->_lock lock];
                [self ensureGSMContainerPathsResolvedWithConfig:cfg];
                NSString *contPath  = self->_cachedContainerPath;
                NSString *prefsFile = self->_cachedPrefsPlistPath;
                NSString *cacheDir  = self->_cachedCacheDirPath;
                [self->_lock unlock];

                if (contPath.length == 0 && cacheDir.length == 0) {
                    usleep(800 * 1000);
                    continue;
                }

                NSString *prefsDir = prefsFile.length > 0 ? [prefsFile stringByDeletingLastPathComponent] : [contPath stringByAppendingPathComponent:@"Library/Preferences"];
                NSString *walFile  = cacheDir.length > 0 ? [cacheDir stringByAppendingPathComponent:@"Cache.db-wal"] : @"";
                NSString *fsDir    = cacheDir.length > 0 ? [cacheDir stringByAppendingPathComponent:@"fsCachedData"] : @"";

                NSArray<NSString *> *desiredPaths = @[
                    prefsDir ?: @"",
                    prefsFile ?: @"",
                    cacheDir ?: @"",
                    walFile ?: @"",
                    fsDir ?: @""
                ];

                // Ensure EVFILT_VNODE watches are registered for all existing target files/dirs
                for (int i = 0; i < 5; i++) {
                    NSString *p = desiredPaths[i];
                    if (p.length == 0) continue;
                    if (watchedFds[i] >= 0 && watchedPaths[i] && [watchedPaths[i] isEqualToString:p]) {
                        continue;
                    }
                    if (watchedFds[i] >= 0) {
                        close(watchedFds[i]);
                        watchedFds[i] = -1;
                        watchedPaths[i] = nil;
                    }

                    __block int fd = open([p fileSystemRepresentation], O_EVTONLY | O_CLOEXEC);
                    if (fd < 0) {
                        [self performWithRootPrivileges:^{
                            fd = open([p fileSystemRepresentation], O_EVTONLY | O_CLOEXEC);
                        }];
                    }
                    if (fd >= 0) {
                        struct kevent kev;
                        EV_SET(&kev,
                               fd,
                               EVFILT_VNODE,
                               EV_ADD | EV_ENABLE | EV_CLEAR,
                               NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB | NOTE_RENAME | NOTE_DELETE | NOTE_REVOKE,
                               0,
                               (void *)(intptr_t)i);
                        if (kevent(kq, &kev, 1, NULL, 0, NULL) == 0) {
                            watchedFds[i] = fd;
                            watchedPaths[i] = p;
                        } else {
                            close(fd);
                        }
                    }
                }

                struct kevent events[8];
                struct timespec timeout;
                timeout.tv_sec = 1;
                timeout.tv_nsec = 200000000L; // 1.2s periodic refresh in case new files (e.g. Cache.db-wal) appear

                int nev = 0;
                if (!didInitialBootScan) {
                    // v5.6.12: Run 1 immediate startup scan right after watch setup so active trip caches/Prefs are checked on boot.
                    didInitialBootScan = YES;
                } else {
                    nev = kevent(kq, NULL, 0, events, 8, &timeout);
                    if (nev < 0) {
                        if (errno == EINTR) continue;
                        break;
                    }
                    if (nev == 0) {
                        // v5.6.12: APFS SQLite WAL mmap writes & atomic cfprefsd renames may not trigger EVFILT_VNODE.
                        // Run an O(1) stat-guarded fallback pass every 2nd timeout (~2.4s) to guarantee zero missed updates.
                        idleTimeoutCount++;
                        if (idleTimeoutCount < 2) {
                            continue;
                        }
                        idleTimeoutCount = 0;
                    } else {
                        idleTimeoutCount = 0;
                    }
                }

                // Re-open any rotated/deleted vnode immediately
                for (int e = 0; e < nev; e++) {
                    int idx = (int)(intptr_t)events[e].udata;
                    if (idx >= 0 && idx < 5 &&
                        (events[e].fflags & (NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE)) != 0) {
                        if (watchedFds[idx] >= 0) {
                            close(watchedFds[idx]);
                            watchedFds[idx] = -1;
                            watchedPaths[idx] = nil;
                        }
                    }
                }

                // Phase 1 & Phase 2 Check upon VNODE write/extend/rename
                NSString *ambushToFire = nil;
                GSMSniffedOrder *orderToFire = nil;

                [self->_lock lock];
                @try {
                    double now = [[NSDate date] timeIntervalSince1970];
                    NSArray<NSString *> *activeULIDs = [self readActiveOrderULIDsFromPreferencesWithConfig:cfg];
                    NSString *newestULID = activeULIDs.firstObject;

                    // Phase 1: New ULID detected in Preferences!
                    if (newestULID.length == 26 &&
                        ![self->_handledOrderIds containsObject:newestULID] &&
                        ![newestULID isEqualToString:self->_lastNotifiedAmbushULID]) {
                        double ulidEpoch = [GSMOrderPayloadSniffer decodeULIDTimestampEpoch:newestULID];
                        if (ulidEpoch <= 0.0 || fabs(now - ulidEpoch) <= 20.0) {
                            self->_lastNotifiedAmbushULID = newestULID;
                            ambushToFire = newestULID;
                        }
                    }

                    // Phase 2: Check Disk Caches for full Order / GroupOrder JSON
                    NSMutableArray<GSMSniffedOrder *> *candidates = [NSMutableArray arrayWithCapacity:6];
                    [self scanDiskCachesWithConfig:cfg targetULIDs:activeULIDs intoCandidates:candidates];
                    [candidates sortUsingComparator:^NSComparisonResult(GSMSniffedOrder *a, GSMSniffedOrder *b) {
                        return [b.orderId compare:a.orderId];
                    }];

                    for (GSMSniffedOrder *cand in candidates) {
                        if (!cand || cand.orderId.length != 26) continue;
                        if ([self->_handledOrderIds containsObject:cand.orderId]) continue;
                        BOOL isInActivePrefs = [activeULIDs containsObject:cand.orderId];
                        double orderAge = (cand.orderTimestampEpoch > 0.0) ? fabs(now - cand.orderTimestampEpoch) : fabs(now - cand.sniffedAtEpoch);
                        double sniffAge = fabs(now - cand.sniffedAtEpoch);
                        double effectiveAge = MIN(orderAge, sniffAge);
                        if (isInActivePrefs || effectiveAge <= 10.0) {
                            self->_latestSniffedOrder = cand;
                            if (![cand.orderId isEqualToString:self->_lastNotifiedOrderJSONId]) {
                                self->_lastNotifiedOrderJSONId = cand.orderId;
                                orderToFire = cand;
                                if (!ambushToFire) {
                                    ambushToFire = cand.orderId;
                                }
                            }
                            break;
                        }
                    }
                } @catch (NSException *ex) {
                } @finally {
                    [self->_lock unlock];
                }

                [self flushPendingPartnerProbes];
                [self flushPendingDriverStatsProbes];
                [self flushPendingPhoneProbes];

                if (ambushToFire || orderToFire) {
                    evtCopy(ambushToFire, orderToFire);
                }
            }
        }

        for (int i = 0; i < 5; i++) {
            if (watchedFds[i] >= 0) {
                close(watchedFds[i]);
                watchedFds[i] = -1;
            }
            watchedPaths[i] = nil;
        }
        [self->_lock lock];
        if (self->_kqueueFd >= 0) {
            close(self->_kqueueFd);
            self->_kqueueFd = -1;
        }
        self->_kqueueMonitorRunning = NO;
        [self->_lock unlock];
    });
}

- (void)stopRealtimeKernelMonitor {
    [_lock lock];
    _kqueueMonitorRunning = NO;
    if (_kqueueFd >= 0) {
        close(_kqueueFd);
        _kqueueFd = -1;
    }
    [_lock unlock];
}

- (BOOL)ocrText:(NSString *)ocrRaw sharesMeaningfulTokensWithPayloadStrings:(NSArray<NSString *> *)payloadStrings {
    NSString *normOCR = NormalizeVNText(ocrRaw ?: @"");
    if (normOCR.length < 5) return YES; // OCR text too short/unloaded -> do not reject

    NSMutableString *combinedPayload = [NSMutableString stringWithCapacity:128];
    for (NSString *ps in payloadStrings) {
        if ([ps isKindOfClass:[NSString class]] && ps.length > 0) {
            [combinedPayload appendFormat:@" %@", NormalizeVNText(ps)];
        }
    }
    if (combinedPayload.length < 4) return YES;

    // Extract alphanumeric tokens of length >= 3 from OCR text
    NSArray<NSString *> *parts = [normOCR componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]];
    NSInteger checkedTokens = 0;
    NSInteger matchedTokens = 0;

    for (NSString *tok in parts) {
        if (tok.length < 3) continue;
        // Skip generic UI words
        if ([tok isEqualToString:@"diem"] ||
            [tok isEqualToString:@"nhan"] ||
            [tok isEqualToString:@"giao"] ||
            [tok isEqualToString:@"hang"] ||
            [tok isEqualToString:@"khach"] ||
            [tok isEqualToString:@"don"] ||
            [tok isEqualToString:@"den"] ||
            [tok isEqualToString:@"viet"] ||
            [tok isEqualToString:@"nam"]) {
            continue;
        }
        checkedTokens++;
        if ([combinedPayload containsString:tok]) {
            matchedTokens++;
        }
    }

    if (checkedTokens == 0) return YES;
    return (matchedTokens >= 1);
}

- (BOOL)candidateOrder:(GSMSniffedOrder *)cand
     passesThreeLocksWithActiveULIDs:(NSArray<NSString *> *)activeULIDs
                         ocrPriceVND:(NSInteger)ocrPriceVND
                     isOCRHeaderFood:(BOOL)isOCRHeaderFood
                  isOCRHeaderNonFood:(BOOL)isOCRHeaderNonFood
                          pickupText:(NSString *)pickupText
                         dropoffText:(NSString *)dropoffText
                            nowEpoch:(double)now {
    if (!cand || cand.orderId.length != 26) return NO;

    // LOCK 1: Consumed / Handled Order Blacklist (including GroupOrder child ULIDs)
    if ([_handledOrderIds containsObject:cand.orderId]) {
        return NO;
    }
    for (NSString *sid in cand.subOrderIds) {
        if ([_handledOrderIds containsObject:sid]) {
            return NO;
        }
    }

    // LOCK 2: Freshness Window (Up to 45s so tapping a push banner from Home Screen 5-15s later works 100%!)
    BOOL isInActivePrefs = [activeULIDs containsObject:cand.orderId];
    if (!isInActivePrefs && cand.subOrderIds.count > 0) {
        for (NSString *sid in cand.subOrderIds) {
            if ([activeULIDs containsObject:sid]) {
                isInActivePrefs = YES;
                break;
            }
        }
    }
    double orderAge = (cand.orderTimestampEpoch > 0.0) ? fabs(now - cand.orderTimestampEpoch) : fabs(now - cand.sniffedAtEpoch);
    double sniffAge = fabs(now - cand.sniffedAtEpoch);
    double effectiveAge = MIN(orderAge, sniffAge);
    if (!isInActivePrefs && effectiveAge > 45.0) {
        return NO;
    }

    // LOCK 3: Visual OCR Coherence Cross-Check (Never override visible screen with a conflicting stale order!)
    // 3A. Service class conflict check
    if (isOCRHeaderFood && !cand.isGreenFood) {
        return NO;
    }
    if (isOCRHeaderNonFood && cand.isGreenFood) {
        return NO;
    }

    // 3B. Address token coherence check
    BOOL hasOCRPickup  = (pickupText.length >= 6);
    BOOL hasOCRDropoff = (dropoffText.length >= 6);
    BOOL pickupCoherent = [self ocrText:pickupText
      sharesMeaningfulTokensWithPayloadStrings:@[
          cand.pickupShortAddress ?: @"",
          cand.pickupName ?: @"",
          cand.pickupFullAddress ?: @"",
          cand.pickupNote ?: @"",
          cand.allAddressesCombined ?: @"",
          cand.allNotesCombined ?: @""
      ]];
    BOOL dropoffCoherent = [self ocrText:dropoffText
       sharesMeaningfulTokensWithPayloadStrings:@[
           cand.dropoffShortAddress ?: @"",
           cand.dropoffName ?: @"",
           cand.dropoffFullAddress ?: @"",
           cand.dropoffNote ?: @"",
           cand.allAddressesCombined ?: @"",
           cand.allNotesCombined ?: @""
       ]];

    if (hasOCRPickup && !pickupCoherent) {
        return NO;
    }
    if (!hasOCRPickup && hasOCRDropoff && !dropoffCoherent) {
        return NO;
    }

    // 3C. Price coherence check (accepts original total_fee, discounted total_pay, or base_fee)
    NSInteger candPrimaryFare = (cand.originalFareVND >= 5000) ? cand.originalFareVND : cand.totalPayVND;
    if (ocrPriceVND >= 8000 && candPrimaryFare >= 8000) {
        BOOL exactPriceMatch = (ocrPriceVND == cand.originalFareVND ||
                                ocrPriceVND == cand.totalFeeVND ||
                                ocrPriceVND == cand.totalPayVND ||
                                ocrPriceVND == cand.baseFeeVND);
        if (!exactPriceMatch) {
            // Only allow payload price to override OCR price if pickup/dropoff text is ALREADY confirmed matching on screen
            // (e.g. when OCR blurred "17.000đ" into "77.000đ" on the exact same restaurant address!)
            BOOL addressConfirmedOnScreen = (hasOCRPickup && pickupCoherent) || (hasOCRDropoff && dropoffCoherent);
            if (!addressConfirmedOnScreen) {
                return NO;
            }
        }
    }

    // 3D. If NO OCR text at all is visible yet (neither header, price, nor address),
    // require the payload to be either the active tripRequestOngoingHandler ULID or < 12 seconds old.
    if (!isOCRHeaderFood && !isOCRHeaderNonFood && ocrPriceVND <= 0 && !hasOCRPickup && !hasOCRDropoff) {
        if (!isInActivePrefs && effectiveAge > 12.0) {
            return NO;
        }
    }

    return YES;
}

- (GSMSniffedOrder *)sniffActiveOrderWithConfig:(FilterConfig *)config
                                   ocrPriceVND:(NSInteger)ocrPriceVND
                               isOCRHeaderFood:(BOOL)isOCRHeaderFood
                            isOCRHeaderNonFood:(BOOL)isOCRHeaderNonFood
                                    pickupText:(NSString *)pickupText
                                   dropoffText:(NSString *)dropoffText {
    [_lock lock];
    @try {
        double now = [[NSDate date] timeIntervalSince1970];
        NSArray<NSString *> *activeULIDs = [self readActiveOrderULIDsFromPreferencesWithConfig:config];

        // Fast Check 0: Does our in-memory cached order already match?
        if (_latestSniffedOrder &&
            (activeULIDs.count == 0 ||
             [activeULIDs.firstObject isEqualToString:_latestSniffedOrder.orderId] ||
             (_latestSniffedOrder.subOrderIds.count > 0 && [_latestSniffedOrder.subOrderIds containsObject:activeULIDs.firstObject]))) {
            if ([self candidateOrder:_latestSniffedOrder
                 passesThreeLocksWithActiveULIDs:activeULIDs
                                     ocrPriceVND:ocrPriceVND
                                 isOCRHeaderFood:isOCRHeaderFood
                              isOCRHeaderNonFood:isOCRHeaderNonFood
                                      pickupText:pickupText
                                     dropoffText:dropoffText
                                        nowEpoch:now]) {
                return _latestSniffedOrder;
            }
        }

        NSMutableArray<GSMSniffedOrder *> *candidates = [NSMutableArray arrayWithCapacity:6];

        // Layer 1: Scan Disk Caches (Cache.db-wal, Cache.db, fsCachedData) — <0.4ms
        [self scanDiskCachesWithConfig:config targetULIDs:activeULIDs intoCandidates:candidates];

        // Check if Layer 1 found a valid candidate passing all 3 locks
        [candidates sortUsingComparator:^NSComparisonResult(GSMSniffedOrder *a, GSMSniffedOrder *b) {
            return [b.orderId compare:a.orderId]; // Newest ULID first
        }];
        for (GSMSniffedOrder *cand in candidates) {
            if ([self candidateOrder:cand
                 passesThreeLocksWithActiveULIDs:activeULIDs
                                     ocrPriceVND:ocrPriceVND
                                 isOCRHeaderFood:isOCRHeaderFood
                              isOCRHeaderNonFood:isOCRHeaderNonFood
                                      pickupText:pickupText
                                     dropoffText:dropoffText
                                        nowEpoch:now]) {
                _latestSniffedOrder = cand;
                return cand;
            }
        }

        // Layer 2: Passive Mach VM Heap Reader on Driver process (if Layer 1 missed) — <8ms
        [self scanDriverProcessHeapWithConfig:config targetULIDs:activeULIDs intoCandidates:candidates];

        [candidates sortUsingComparator:^NSComparisonResult(GSMSniffedOrder *a, GSMSniffedOrder *b) {
            return [b.orderId compare:a.orderId];
        }];
        for (GSMSniffedOrder *cand in candidates) {
            if ([self candidateOrder:cand
                 passesThreeLocksWithActiveULIDs:activeULIDs
                                     ocrPriceVND:ocrPriceVND
                                 isOCRHeaderFood:isOCRHeaderFood
                              isOCRHeaderNonFood:isOCRHeaderNonFood
                                      pickupText:pickupText
                                     dropoffText:dropoffText
                                        nowEpoch:now]) {
                _latestSniffedOrder = cand;
                return cand;
            }
        }

        return nil;
    } @catch (NSException *ex) {
        return nil;
    } @finally {
        [_lock unlock];
        [self flushPendingPartnerProbes];
        [self flushPendingPhoneProbes];
    }
}

- (NSArray<GSMSniffedOrder *> *)warmupMarkExistingDiskOrdersWithConfig:(FilterConfig *)config
                                                   staleOlderThanSec:(double)staleSec {
    NSMutableArray<GSMSniffedOrder *> *freshLive = [NSMutableArray array];
    double cutoff = (staleSec > 0.0) ? staleSec : 12.0;

    [_lock lock];
    @try {
        double now = [[NSDate date] timeIntervalSince1970];
        NSArray<NSString *> *activeULIDs = [self readActiveOrderULIDsFromPreferencesWithConfig:config];
        NSMutableArray<GSMSniffedOrder *> *candidates = [NSMutableArray arrayWithCapacity:12];
        [self scanDiskCachesWithConfig:config targetULIDs:activeULIDs intoCandidates:candidates];

        // Mark stale active ULIDs in Preferences as handled so daemon boot never replays old trips
        for (NSString *u in activeULIDs) {
            double uEpoch = [GSMOrderPayloadSniffer decodeULIDTimestampEpoch:u];
            if (uEpoch > 0.0 && fabs(now - uEpoch) > cutoff) {
                [self addSingleIdToHandledSet:u];
            }
        }

        for (GSMSniffedOrder *cand in candidates) {
            if (!cand || cand.orderId.length != 26) continue;
            double ordAge = (cand.orderTimestampEpoch > 0.0) ? fabs(now - cand.orderTimestampEpoch) : 9999.0;
            if (ordAge > cutoff) {
                [self addSingleIdToHandledSet:cand.orderId];
                for (NSString *sid in cand.subOrderIds) {
                    [self addSingleIdToHandledSet:sid];
                }
            } else {
                [freshLive addObject:cand];
            }
        }
        _latestSniffedOrder = nil;
    } @catch (NSException *ex) {
    } @finally {
        [_lock unlock];
    }
    return [freshLive copy];
}

- (NSString *)resolvedContainerSummaryWithConfig:(FilterConfig *)config {
    [_lock lock];
    [self ensureGSMContainerPathsResolvedWithConfig:config];
    NSString *cont  = _cachedContainerPath ?: @"";
    NSString *cache = _cachedCacheDirPath ?: @"";
    NSString *prefs = _cachedPrefsPlistPath ?: @"";
    [_lock unlock];

    if (cont.length == 0 && cache.length == 0) {
        return @"⚠️ Chưa thấy container Xanh SM Driver (vn.gsm.md)";
    }

    __block BOOL hasWal = NO;
    __block BOOL hasFs  = NO;
    __block BOOL hasPrf = NO;
    void (^checkBlock)(void) = ^{
        if (cache.length > 0) {
            NSString *walPath = [cache stringByAppendingPathComponent:@"Cache.db-wal"];
            NSString *dbPath  = [cache stringByAppendingPathComponent:@"Cache.db"];
            NSString *fsPath  = [cache stringByAppendingPathComponent:@"fsCachedData"];
            hasWal = (access([walPath fileSystemRepresentation], R_OK) == 0 ||
                      access([dbPath fileSystemRepresentation], R_OK) == 0);
            hasFs  = (access([fsPath fileSystemRepresentation], R_OK) == 0);
        }
        if (prefs.length > 0) {
            hasPrf = (access([prefs fileSystemRepresentation], R_OK) == 0);
        }
    };
    checkBlock();
    if (!hasWal && !hasFs && !hasPrf) {
        [self performWithRootPrivileges:checkBlock];
    }

    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:3];
    if (hasWal) [parts addObject:@"CacheWAL ✓"];
    if (hasFs)  [parts addObject:@"FSCache ✓"];
    if (hasPrf) [parts addObject:@"Prefs ✓"];
    if (parts.count == 0) {
        return @"Xanh SM: Đã thấy app (mở Xanh SM Driver để tạo cache)";
    }
    return [NSString stringWithFormat:@"Xanh SM: Đã kết nối (%@)", [parts componentsJoinedByString:@" • "]];
}

- (NSString *)buildLivePhoneDiagnosticReportWithConfig:(FilterConfig *)config
                                    outDetectedPhone:(NSString * __strong *)outDetectedPhone {
    if (outDetectedPhone) *outDetectedPhone = @"";
    double now = [[NSDate date] timeIntervalSince1970];

    [_lock lock];
    [self ensureGSMContainerPathsResolvedWithConfig:config];
    NSString *cont  = [_cachedContainerPath copy] ?: @"";
    NSString *cache = [_cachedCacheDirPath copy] ?: @"";
    NSString *prefs = [_cachedPrefsPlistPath copy] ?: @"";
    [_lock unlock];

    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:12];
    if (cont.length == 0 && cache.length == 0) {
        [lines addObject:@"Container: CHƯA THẤY vn.gsm.md"];
        return [lines componentsJoinedByString:@"\n"];
    }

    __block long long walSize = -1;
    __block double walAge = -1.0;
    __block NSInteger fsCount = 0;
    __block double fsNewestAge = -1.0;
    __block NSInteger totalPrefsKeys = 0;
    __block NSMutableDictionary *mergedPrefs = [NSMutableDictionary dictionaryWithCapacity:16];
    __block NSMutableArray<NSDictionary *> *recentFiles = [NSMutableArray arrayWithCapacity:24];

    void (^inspectBlock)(void) = ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        if (cache.length > 0) {
            struct stat st;
            NSString *walPath = [cache stringByAppendingPathComponent:@"Cache.db-wal"];
            if (stat([walPath fileSystemRepresentation], &st) == 0) {
                walSize = (long long)st.st_size;
                walAge  = fmax(0.0, now - (double)st.st_mtimespec.tv_sec);
            }
            NSString *fsDir = [cache stringByAppendingPathComponent:@"fsCachedData"];
            NSArray<NSString *> *fsItems = [fm contentsOfDirectoryAtPath:fsDir error:nil];
            fsCount = (NSInteger)fsItems.count;
            for (NSString *fn in fsItems) {
                struct stat fst;
                NSString *fp = [fsDir stringByAppendingPathComponent:fn];
                if (stat([fp fileSystemRepresentation], &fst) == 0 && S_ISREG(fst.st_mode)) {
                    double age = fmax(0.0, now - (double)fst.st_mtimespec.tv_sec);
                    if (fsNewestAge < 0.0 || age < fsNewestAge) fsNewestAge = age;
                }
            }
        }

        // Read cfprefsd + plist to audit customer-scoped key names (never prints auth tokens)
        @try {
            CFArrayRef keyList = CFPreferencesCopyKeyList(CFSTR("vn.gsm.md"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
            if (keyList) {
                CFDictionaryRef allP = CFPreferencesCopyMultiple(keyList, CFSTR("vn.gsm.md"), kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
                CFRelease(keyList);
                if (allP) {
                    NSDictionary *d = (__bridge_transfer NSDictionary *)allP;
                    if ([d isKindOfClass:[NSDictionary class]]) [mergedPrefs addEntriesFromDictionary:d];
                }
            }
        } @catch (NSException *ex) {}
        if (prefs.length > 0) {
            NSData *pd = [NSData dataWithContentsOfFile:prefs options:NSDataReadingUncached error:nil];
            if (pd.length > 0) {
                id obj = [NSPropertyListSerialization propertyListWithData:pd options:NSPropertyListImmutable format:NULL error:nil];
                if ([obj isKindOfClass:[NSDictionary class]]) [mergedPrefs addEntriesFromDictionary:(NSDictionary *)obj];
            }
        }
        totalPrefsKeys = (NSInteger)mergedPrefs.count;

        // Collect top recently modified files inside container (depth <= 2, capped at 300 files for <25ms)
        if (cont.length > 0) {
            NSArray<NSString *> *roots = @[@"Library/Caches", @"Documents", @"Library/Application Support", @"Library/Preferences", @"tmp"];
            NSInteger visited = 0;
            for (NSString *relRoot in roots) {
                NSString *absRoot = [cont stringByAppendingPathComponent:relRoot];
                NSDirectoryEnumerator *en = [fm enumeratorAtPath:absRoot];
                NSString *sub = nil;
                while ((sub = [en nextObject]) != nil && visited < 300) {
                    NSUInteger slashCount = [[sub componentsSeparatedByString:@"/"] count];
                    if (slashCount > 3) {
                        [en skipDescendants];
                        continue;
                    }
                    visited++;
                    NSString *full = [absRoot stringByAppendingPathComponent:sub];
                    struct stat fst;
                    if (stat([full fileSystemRepresentation], &fst) == 0 && S_ISREG(fst.st_mode) && fst.st_size > 0) {
                        double age = fmax(0.0, now - (double)fst.st_mtimespec.tv_sec);
                        [recentFiles addObject:@{
                            @"rel": [NSString stringWithFormat:@"%@/%@", relRoot, sub],
                            @"size": @((long long)fst.st_size),
                            @"age": @(age)
                        }];
                    }
                }
            }
        }
    };

    if (cont.length > 0 && access([cont fileSystemRepresentation], R_OK) == 0) {
        inspectBlock();
    } else {
        [self performWithRootPrivileges:inspectBlock];
    }

    NSString *walLine = (walSize >= 0)
        ? [NSString stringWithFormat:@"CacheWAL: %lld KB (%.0fs trước)", (walSize + 512) / 1024, walAge]
        : @"CacheWAL: không thấy";
    NSString *fsLine = (fsCount > 0)
        ? [NSString stringWithFormat:@"FSCache: %ld file (mới nhất %.0fs trước)", (long)fsCount, fsNewestAge]
        : @"FSCache: 0 file";
    [lines addObject:[NSString stringWithFormat:@"%@ | %@", walLine, fsLine]];

    NSDictionary *scoped = [GSMOrderPayloadSniffer extractCustomerScopedPreferencesFromDictionary:mergedPrefs];
    NSArray<NSString *> *scopedKeys = [[scoped allKeys] sortedArrayUsingSelector:@selector(compare:)];
    NSString *keysJoined = (scopedKeys.count > 0)
        ? [[scopedKeys subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)6, scopedKeys.count))] componentsJoinedByString:@", "]
        : @"(trống)";
    [lines addObject:[NSString stringWithFormat:@"Prefs: %ld tổng key | customer/order=[%@]", (long)totalPrefsKeys, keysJoined]];

    if (scoped.count > 0) {
        GSMPhoneProbeEvent *ev = [GSMOrderPayloadSniffer extractPhoneProbeFromJSONDictionary:scoped sourceTag:@"PrefsDiag"];
        if (ev && ev.primaryNormalizedPhone.length >= 8) {
            if (outDetectedPhone) *outDetectedPhone = ev.primaryNormalizedPhone;
            [lines addObject:[NSString stringWithFormat:@"Prefs SĐT phát hiện: %@", ev.primaryNormalizedPhone]];
        }
    }

    [recentFiles sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"age"] compare:b[@"age"]];
    }];
    NSUInteger topN = MIN((NSUInteger)5, recentFiles.count);
    if (topN > 0) {
        [lines addObject:@"Top file mới ghi trong vn.gsm.md:"];
        for (NSUInteger i = 0; i < topN; i++) {
            NSDictionary *f = recentFiles[i];
            long long sz = [f[@"size"] longLongValue];
            double ag = [f[@"age"] doubleValue];
            NSString *rel = f[@"rel"] ?: @"?";
            if (rel.length > 52) rel = [NSString stringWithFormat:@"...%@", [rel substringFromIndex:(rel.length - 49)]];
            [lines addObject:[NSString stringWithFormat:@"• %@ (%lldKB, %.0fs)", rel, (sz + 512) / 1024, ag]];
        }
    } else {
        [lines addObject:@"Top file mới ghi: (không đọc được file nào trong container)"];
    }

    // Trigger an immediate fresh disk cache + Prefs sweep so any pending phone probe emits too
    [_lock lock];
    @try {
        NSArray<NSString *> *activeULIDs = [self readActiveOrderULIDsFromPreferencesWithConfig:config];
        NSMutableArray<GSMSniffedOrder *> *cands = [NSMutableArray arrayWithCapacity:4];
        _lastDeepDirScanEpoch = 0.0;
        [self scanDiskCachesWithConfig:config targetULIDs:activeULIDs intoCandidates:cands];
    } @catch (NSException *ex) {}
    [_lock unlock];
    [self flushPendingPhoneProbes];

    return [lines componentsJoinedByString:@"\n"];
}

@end
