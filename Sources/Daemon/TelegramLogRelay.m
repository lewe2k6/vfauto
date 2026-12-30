#import "TelegramLogRelay.h"

static const double kTelegramMinSpacingSec      = 3.5;   // <= 17 msg/min (safe for BOTH 20/min Group & 1/s DM)
static const double kTelegramBatchWindowSec     = 6.0;   // Coalesce system log lines for 6 seconds into 1 message
static const NSUInteger kTelegramMaxChunkChars  = 3600;  // Safe margin below Telegram's 4096-char limit
static const NSUInteger kTelegramAutoDocBytes   = 12288; // > 12 KB queued backlog -> pack into 1 sendDocument .txt!
static const NSUInteger kTelegramMaxQueueItems  = 600;   // RAM ceiling when offline for long periods

@implementation TelegramLogRelay {
    dispatch_queue_t _queue;
    NSURLSession *_session;

    BOOL _enabled;
    NSString *_botToken;
    NSString *_chatId;
    NSInteger _logMode;

    NSMutableArray<NSString *> *_pendingOrderCards;
    NSMutableArray<NSString *> *_pendingSystemLines;
    NSUInteger _pendingSystemBytes;

    BOOL _inFlight;
    BOOL _flushTimerArmed;
    double _lastSendEpoch;
    double _backoffUntilEpoch;
}

+ (instancetype)sharedRelay {
    static TelegramLogRelay *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[TelegramLogRelay alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.vn.utility.batterycheck.tgrelay", DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *sc = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        sc.URLCache = nil;
        sc.HTTPCookieStorage = nil;
        sc.HTTPMaximumConnectionsPerHost = 1;
        sc.timeoutIntervalForRequest = 15.0;
        sc.timeoutIntervalForResource = 30.0;
        _session = [NSURLSession sessionWithConfiguration:sc];

        _pendingOrderCards  = [NSMutableArray arrayWithCapacity:16];
        _pendingSystemLines = [NSMutableArray arrayWithCapacity:64];
        _pendingSystemBytes = 0;
        _logMode            = 1;
    }
    return self;
}

+ (NSString *)escapeHTML:(NSString *)raw {
    if (!raw || raw.length == 0) return @"";
    NSMutableString *s = [raw mutableCopy];
    [s replaceOccurrencesOfString:@"&" withString:@"&amp;" options:0 range:NSMakeRange(0, s.length)];
    [s replaceOccurrencesOfString:@"<" withString:@"&lt;"  options:0 range:NSMakeRange(0, s.length)];
    [s replaceOccurrencesOfString:@">" withString:@"&gt;"  options:0 range:NSMakeRange(0, s.length)];
    return [s copy];
}

+ (NSString *)formatVNDShort:(NSInteger)vnd {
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

+ (NSString *)cleanOCRAddressText:(NSString *)raw {
    if (!raw || raw.length == 0) return @"";
    NSMutableString *s = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] mutableCopy];

    // 1. Strip leading OCR bullet/icon artifacts ("© ", "• ", "% ", "® ", "● ", "○ ", "@ ", "* ")
    NSCharacterSet *prefixNoise = [NSCharacterSet characterSetWithCharactersInString:@"©®•●○▪◆@*%- "];
    while (s.length > 0 && [prefixNoise characterIsMember:[s characterAtIndex:0]]) {
        [s deleteCharactersInRange:NSMakeRange(0, 1)];
    }
    if (s.length == 0) return @"";

    // 2. Repair systematic Apple Vision en-US Vietnamese OCR diacritic misreads
    NSArray<NSArray<NSString *> *> *repls = @[
        @[@"Thänh Phö", @"Thành Phố"],
        @[@"Thänh phö", @"Thành phố"],
        @[@"thänh phö", @"thành phố"],
        @[@"Hà Nöi", @"Hà Nội"],
        @[@"Ha Nöi", @"Hà Nội"],
        @[@"Viët Nam", @"Việt Nam"],
        @[@"Phuròng", @"Phường"],
        @[@"phuròng", @"phường"],
        @[@"Phuòng", @"Phường"],
        @[@"phuòng", @"phường"],
        @[@"Phưòng", @"Phường"],
        @[@"phưòng", @"phường"],
        @[@"Đuròng", @"Đường"],
        @[@"đuròng", @"đường"],
        @[@"Duòng", @"Đường"],
        @[@"duòng", @"đường"],
        @[@"Đuòng", @"Đường"],
        @[@"Quän ", @"Quận "],
        @[@"quän ", @"quận "],
        @[@"Huyën ", @"Huyện "],
        @[@"huyën ", @"huyện "],
        @[@"Ngö ", @"Ngõ "],
        @[@"ngö ", @"ngõ "],
        @[@"Ngäch ", @"Ngách "],
        @[@"ngäch ", @"ngách "],
        @[@"Nghia Dô", @"Nghĩa Đô"],
        @[@"Tù Liêm", @"Từ Liêm"],
        @[@"Co Nhue", @"Cổ Nhuế"],
        @[@"Co Nhuê", @"Cổ Nhuế"],
        @[@"Trân Cung", @"Trần Cung"],
        @[@"Gân ", @"Gần "],
        @[@"Dúc Tho", @"Đức Thọ"],
        @[@"Khách San", @"Khách Sạn"],
        @[@"Bënh Viën", @"Bệnh Viện"],
        @[@"Truròng", @"Trường"],
        @[@"Chö ", @"Chợ "]
    ];
    for (NSArray<NSString *> *pair in repls) {
        [s replaceOccurrencesOfString:pair[0]
                           withString:pair[1]
                              options:0
                                range:NSMakeRange(0, s.length)];
    }

    // Collapse duplicate spaces
    while ([s rangeOfString:@"  "].location != NSNotFound) {
        [s replaceOccurrencesOfString:@"  " withString:@" " options:0 range:NSMakeRange(0, s.length)];
    }
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

+ (NSString *)formatOrderCardHTMLFromRecord:(NSDictionary *)rec {
    if (![rec isKindOfClass:[NSDictionary class]]) return @"";
    NSString *action     = [rec[@"action"] isKindOfClass:[NSString class]] ? rec[@"action"] : @"INFO";
    NSString *timeStr    = [rec[@"timeStr"] isKindOfClass:[NSString class]] ? rec[@"timeStr"] : @"";
    NSString *serviceRaw = [rec[@"service"] isKindOfClass:[NSString class]] ? rec[@"service"] : @"Xanh SM";
    NSString *service    = [self cleanOCRAddressText:serviceRaw];
    if (service.length == 0) service = @"Xanh SM";
    NSString *source     = [rec[@"source"] isKindOfClass:[NSString class]] ? rec[@"source"] : @"";
    NSString *orderId    = [rec[@"orderId"] isKindOfClass:[NSString class]] ? rec[@"orderId"] : @"";
    NSInteger origFare   = [rec[@"origFare"] respondsToSelector:@selector(integerValue)] ? [rec[@"origFare"] integerValue] : 0;
    NSInteger payFare    = [rec[@"payFare"] respondsToSelector:@selector(integerValue)] ? [rec[@"payFare"] integerValue] : 0;
    NSInteger discount   = [rec[@"discount"] respondsToSelector:@selector(integerValue)] ? [rec[@"discount"] integerValue] : 0;
    double pKm           = [rec[@"pickupKm"] respondsToSelector:@selector(doubleValue)] ? [rec[@"pickupKm"] doubleValue] : 0.0;
    double dKm           = [rec[@"deliveryKm"] respondsToSelector:@selector(doubleValue)] ? [rec[@"deliveryKm"] doubleValue] : 0.0;
    NSString *pName      = [rec[@"pickupName"] isKindOfClass:[NSString class]] ? rec[@"pickupName"] : @"";
    NSString *pAddrRaw   = [rec[@"pickupAddr"] isKindOfClass:[NSString class]] ? rec[@"pickupAddr"] : @"";
    NSString *dName      = [rec[@"dropoffName"] isKindOfClass:[NSString class]] ? rec[@"dropoffName"] : @"";
    NSString *dAddrRaw   = [rec[@"dropoffAddr"] isKindOfClass:[NSString class]] ? rec[@"dropoffAddr"] : @"";
    NSString *pAddr      = [self cleanOCRAddressText:pAddrRaw];
    NSString *dAddr      = [self cleanOCRAddressText:dAddrRaw];
    NSString *notes      = [rec[@"notes"] isKindOfClass:[NSString class]] ? rec[@"notes"] : @"";
    NSString *partner    = [rec[@"partnerId"] isKindOfClass:[NSString class]] ? rec[@"partnerId"] : @"";
    NSString *reasonRaw  = [rec[@"reason"] isKindOfClass:[NSString class]] ? rec[@"reason"] : @"";
    NSString *reason     = [self cleanOCRAddressText:reasonRaw];

    NSString *badge = @"ℹ️ ĐƠN";
    if ([action isEqualToString:@"ACCEPT"])          badge = @"✅ ĐỚP CHUYẾN";
    else if ([action isEqualToString:@"AR_ACCEPT"])  badge = @"⚡ CỨU AR — NHẬN";
    else if ([action isEqualToString:@"REJECT"])     badge = @"❌ HỦY [X]";
    else if ([action isEqualToString:@"HOLD_50"])    badge = @"🛡 VÁCH 50% — DỪNG TỰ CHỌN";
    else if ([action isEqualToString:@"SKIP"])       badge = @"⏸ BỎ QUA";

    NSMutableString *html = [NSMutableString stringWithCapacity:512];
    [html appendFormat:@"<b>%@</b>  •  <b>%@</b>", badge, [self escapeHTML:service]];
    if (timeStr.length > 0) {
        [html appendFormat:@"  <code>[%@]</code>", [self escapeHTML:timeStr]];
    }
    if (source.length > 0) {
        [html appendFormat:@" <i>(%@)</i>", [self escapeHTML:source]];
    }
    [html appendString:@"\n"];

    if (origFare > 0) {
        [html appendFormat:@"💰 <b>Giá gốc: %@</b>", [self formatVNDShort:origFare]];
        if (discount >= 1000 && payFare > 0 && payFare < origFare) {
            [html appendFormat:@" (Khách trả %@ • Mã -%@)",
             [self formatVNDShort:payFare], [self formatVNDShort:discount]];
        }
        [html appendString:@"\n"];
    }
    if (pKm >= 0.01 || dKm >= 0.01) {
        NSString *pTxt = (pKm >= 0.01) ? [NSString stringWithFormat:@"%.1f km", pKm] : @"?";
        NSString *dTxt = (dKm >= 0.01) ? [NSString stringWithFormat:@"%.1f km", dKm] : @"?";
        [html appendFormat:@"📍 Đón: <b>%@</b>  |  Giao: <b>%@</b>\n", pTxt, dTxt];
    }
    if (pName.length > 0 || dName.length > 0) {
        [html appendFormat:@"👤 <b>%@</b> → <b>%@</b>\n",
         [self escapeHTML:(pName.length > 0 ? pName : @"-")],
         [self escapeHTML:(dName.length > 0 ? dName : @"-")]];
    }
    if (pAddr.length > 0) {
        [html appendFormat:@"🟢 Nhận: %@\n", [self escapeHTML:pAddr]];
    }
    if (dAddr.length > 0) {
        [html appendFormat:@"🔵 Giao: %@\n", [self escapeHTML:dAddr]];
    }
    NSString *custPhone = [rec[@"customerPhone"] isKindOfClass:[NSString class]] ? rec[@"customerPhone"] : @"";
    if (custPhone.length >= 8) {
        [html appendFormat:@"📞 SĐT khách: %@\n", [self escapeHTML:custPhone]];
    }
    if (notes.length > 0) {
        NSString *trimNotes = (notes.length > 220) ? [[self safeTruncateString:notes maxLength:220] stringByAppendingString:@"..."] : notes;
        [html appendFormat:@"📝 Ghi chú: <i>%@</i>\n", [self escapeHTML:trimNotes]];
    }
    if (partner.length > 0) {
        [html appendFormat:@"🏷 Partner: <code>%@</code>\n", [self escapeHTML:partner]];
    }
    if (reason.length > 0) {
        [html appendFormat:@"🔎 Lý do: %@", [self escapeHTML:reason]];
    }
    if (orderId.length >= 8) {
        NSString *tail = [orderId substringFromIndex:(orderId.length - 8)];
        [html appendFormat:@"\n<code>ID:...%@</code>", [self escapeHTML:tail]];
    }
    return [html copy];
}

+ (NSString *)formatPhoneContactCardHTMLWithPhone:(NSString *)phone
                                        actorName:(NSString *)actorName
                                     serviceTitle:(NSString *)serviceTitle
                                          orderId:(NSString *)orderId
                                        sourceTag:(NSString *)sourceTag
                                        statusStr:(NSString *)statusStr
                                          timeStr:(NSString *)timeStr {
    return [self formatPhoneContactCardHTMLWithPrimaryPhone:phone
                                              customerPhone:nil
                                                pickupPhone:nil
                                               dropoffPhone:nil
                                                  actorName:actorName
                                               serviceTitle:serviceTitle
                                                    orderId:orderId
                                                  sourceTag:sourceTag
                                                  statusStr:statusStr
                                                    timeStr:timeStr];
}

+ (NSString *)formatPhoneContactCardHTMLWithPrimaryPhone:(NSString *)primaryPhone
                                           customerPhone:(NSString *)customerPhone
                                             pickupPhone:(NSString *)pickupPhone
                                            dropoffPhone:(NSString *)dropoffPhone
                                               actorName:(NSString *)actorName
                                            serviceTitle:(NSString *)serviceTitle
                                                 orderId:(NSString *)orderId
                                               sourceTag:(NSString *)sourceTag
                                               statusStr:(NSString *)statusStr
                                                 timeStr:(NSString *)timeStr {
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *pPrim = [primaryPhone isKindOfClass:[NSString class]] ? [primaryPhone stringByTrimmingCharactersInSet:ws] : @"";
    NSString *pCust = [customerPhone isKindOfClass:[NSString class]] ? [customerPhone stringByTrimmingCharactersInSet:ws] : @"";
    NSString *pPick = [pickupPhone isKindOfClass:[NSString class]] ? [pickupPhone stringByTrimmingCharactersInSet:ws] : @"";
    NSString *pDrop = [dropoffPhone isKindOfClass:[NSString class]] ? [dropoffPhone stringByTrimmingCharactersInSet:ws] : @"";

    NSMutableOrderedSet<NSString *> *uniq = [NSMutableOrderedSet orderedSetWithCapacity:3];
    if (pPick.length >= 8) [uniq addObject:pPick];
    if (pDrop.length >= 8) [uniq addObject:pDrop];
    if (pCust.length >= 8) [uniq addObject:pCust];
    if (pPrim.length >= 8) [uniq addObject:pPrim];
    if (uniq.count == 0) return @"";

    NSString *svcRaw = (serviceTitle.length > 0) ? serviceTitle : @"Xanh SM";
    NSString *svc = [self cleanOCRAddressText:svcRaw];
    if (svc.length == 0) svc = @"Xanh SM";
    NSString *tStr = (timeStr.length > 0) ? timeStr : @"";
    NSString *src = (sourceTag.length > 0) ? sourceTag : @"Cache";

    NSMutableString *html = [NSMutableString stringWithCapacity:320];
    [html appendFormat:@"📞 <b>SĐT Khách • %@</b>", [self escapeHTML:svc]];
    if (tStr.length > 0) {
        [html appendFormat:@" <code>[%@]</code>", [self escapeHTML:tStr]];
    }
    [html appendFormat:@" (<i>%@</i>)\n", [self escapeHTML:src]];

    // Plain text phone numbers (outside <code>/<pre>) so Telegram iOS auto-links every number for 1-tap call!
    if (uniq.count == 1) {
        [html appendFormat:@"☎️ %@", [self escapeHTML:uniq.firstObject]];
    } else {
        NSMutableArray<NSString *> *phoneLines = [NSMutableArray arrayWithCapacity:3];
        if (pPick.length >= 8) {
            [phoneLines addObject:[NSString stringWithFormat:@"🟢 Lấy hàng (Gửi): %@", [self escapeHTML:pPick]]];
        }
        if (pDrop.length >= 8 && ![pDrop isEqualToString:pPick]) {
            [phoneLines addObject:[NSString stringWithFormat:@"🔵 Giao hàng (Nhận): %@", [self escapeHTML:pDrop]]];
        }
        if (pCust.length >= 8 && ![pCust isEqualToString:pPick] && ![pCust isEqualToString:pDrop]) {
            [phoneLines addObject:[NSString stringWithFormat:@"☎️ Khách đặt: %@", [self escapeHTML:pCust]]];
        }
        if (phoneLines.count == 0) {
            for (NSString *ph in uniq) {
                [phoneLines addObject:[NSString stringWithFormat:@"☎️ %@", [self escapeHTML:ph]]];
            }
        }
        [html appendString:[phoneLines componentsJoinedByString:@"\n"]];
    }

    if (actorName.length > 0) {
        [html appendFormat:@"\n👤 Khách: %@", [self escapeHTML:actorName]];
    }
    NSMutableArray<NSString *> *metaParts = [NSMutableArray arrayWithCapacity:2];
    if (statusStr.length > 0 && ![statusStr isEqualToString:@"?/?"]) {
        [metaParts addObject:[NSString stringWithFormat:@"<code>%@</code>", [self escapeHTML:statusStr]]];
    }
    if (orderId.length >= 8) {
        NSString *tail = [orderId substringFromIndex:(orderId.length - 8)];
        [metaParts addObject:[NSString stringWithFormat:@"<code>ID:...%@</code>", [self escapeHTML:tail]]];
    }
    if (metaParts.count > 0) {
        [html appendFormat:@"\n📌 %@", [metaParts componentsJoinedByString:@" • "]];
    }
    return [html copy];
}

+ (NSString *)safeTruncateString:(NSString *)raw maxLength:(NSUInteger)maxLen {
    if (!raw || raw.length <= maxLen || maxLen == 0) return raw ?: @"";
    NSRange comp = [raw rangeOfComposedCharacterSequenceAtIndex:maxLen];
    NSUInteger cut = (comp.location < maxLen && NSMaxRange(comp) > maxLen) ? comp.location : maxLen;
    return [raw substringToIndex:cut];
}

+ (NSArray<NSString *> *)buildBatchedPreHTMLChunksFromLines:(NSArray<NSString *> *)lines
                                               maxChunkChars:(NSUInteger)maxChars {
    if (!lines || lines.count == 0) return @[];
    NSUInteger limit = (maxChars >= 256 && maxChars <= 3900) ? maxChars : kTelegramMaxChunkChars;
    NSUInteger innerLimit = (limit > 24) ? (limit - 16) : 240; // Reserve space for <pre>...</pre>

    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    NSMutableString *cur = [NSMutableString string];

    for (NSString *rawLine in lines) {
        NSString *lineSrc = rawLine ?: @"";
        NSString *esc = [self escapeHTML:lineSrc];
        if (esc.length == 0) continue;
        if (esc.length > innerLimit) {
            NSString *trimmed = [self safeTruncateString:lineSrc maxLength:(innerLimit > 6 ? innerLimit - 6 : innerLimit)];
            esc = [self escapeHTML:trimmed];
            if (esc.length > (innerLimit - 3)) {
                NSUInteger cut = innerLimit - 3;
                NSRange comp = [esc rangeOfComposedCharacterSequenceAtIndex:cut];
                if (comp.location < cut && NSMaxRange(comp) > cut) cut = comp.location;
                // Avoid cutting inside an HTML entity (&amp; / &lt; / &gt;)
                NSRange amp = [esc rangeOfString:@"&" options:NSBackwardsSearch range:NSMakeRange(0, cut)];
                if (amp.location != NSNotFound && (cut - amp.location) <= 5) {
                    NSRange semi = [esc rangeOfString:@";" options:0 range:NSMakeRange(amp.location, cut - amp.location)];
                    if (semi.location == NSNotFound) cut = amp.location;
                }
                esc = [esc substringToIndex:cut];
            }
            esc = [esc stringByAppendingString:@"..."];
        }
        NSUInteger addLen = (cur.length > 0 ? 1 : 0) + esc.length;
        if (cur.length > 0 && (cur.length + addLen) > innerLimit) {
            [chunks addObject:[NSString stringWithFormat:@"<pre>%@</pre>", cur]];
            [cur setString:@""];
        }
        if (cur.length > 0) [cur appendString:@"\n"];
        [cur appendString:esc];
    }
    if (cur.length > 0) {
        [chunks addObject:[NSString stringWithFormat:@"<pre>%@</pre>", cur]];
    }
    return [chunks copy];
}

+ (double)computeNextDelayWithLastSendEpoch:(double)lastSendEpoch
                                   nowEpoch:(double)nowEpoch
                              retryAfterSec:(double)retryAfterSec {
    double spacingWait = 0.0;
    if (lastSendEpoch > 0.0) {
        double elapsed = nowEpoch - lastSendEpoch;
        if (elapsed < kTelegramMinSpacingSec) {
            spacingWait = kTelegramMinSpacingSec - elapsed;
        }
    }
    double retryWait = (retryAfterSec > 0.0) ? (retryAfterSec + 1.0) : 0.0;
    return fmax(spacingWait, retryWait);
}

+ (double)parseRetryAfterFromResponseData:(NSData *)data {
    if (!data || data.length == 0) return 0.0;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return 0.0;
    NSDictionary *params = [obj[@"parameters"] isKindOfClass:[NSDictionary class]] ? obj[@"parameters"] : nil;
    if (params && [params[@"retry_after"] respondsToSelector:@selector(doubleValue)]) {
        double ra = [params[@"retry_after"] doubleValue];
        if (isfinite(ra) && ra > 0.0 && ra <= 300.0) return ra;
    }
    return 0.0;
}

- (void)updateWithConfig:(FilterConfig *)config {
    BOOL en = config ? config.telegramLogEnabled : NO;
    NSString *tok = config.telegramBotToken ? [config.telegramBotToken stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    NSString *cid = config.telegramChatId ? [config.telegramChatId stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    NSInteger mode = config ? config.telegramLogMode : 1;

    dispatch_async(_queue, ^{
        self->_enabled  = en;
        self->_botToken = tok;
        self->_chatId   = cid;
        self->_logMode  = (mode == 0) ? 0 : 1;
        if (self->_enabled && self->_botToken.length >= 15 && self->_chatId.length >= 2) {
            [self schedulePumpLockedAfter:0.5];
        }
    });
}

- (void)enqueueSystemLogLine:(NSString *)formattedLine {
    if (!formattedLine || formattedLine.length == 0) return;
    NSString *lineCopy = [formattedLine copy];
    BOOL isPhoneLog = ([lineCopy containsString:@"[PHONE-DIAG]"] || [lineCopy containsString:@"[SĐT KHÁCH]"]);
    dispatch_async(_queue, ^{
        if (!self->_enabled || (!isPhoneLog && self->_logMode != 1) || self->_botToken.length < 15 || self->_chatId.length < 2) {
            return;
        }
        [self->_pendingSystemLines addObject:lineCopy];
        self->_pendingSystemBytes += [lineCopy lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
        while (self->_pendingSystemLines.count > kTelegramMaxQueueItems) {
            NSString *dropped = self->_pendingSystemLines.firstObject;
            NSUInteger dBytes = [dropped lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
            self->_pendingSystemBytes = (self->_pendingSystemBytes > dBytes) ? (self->_pendingSystemBytes - dBytes) : 0;
            [self->_pendingSystemLines removeObjectAtIndex:0];
        }
        double delay = (self->_pendingSystemBytes >= kTelegramAutoDocBytes) ? 0.5 : kTelegramBatchWindowSec;
        [self schedulePumpLockedAfter:delay];
    });
}

- (void)enqueueOrderCardRecord:(NSDictionary *)recordDict {
    if (![recordDict isKindOfClass:[NSDictionary class]]) return;
    NSString *cardHTML = [TelegramLogRelay formatOrderCardHTMLFromRecord:recordDict];
    if (cardHTML.length == 0) return;
    [self enqueuePhoneContactCardHTML:cardHTML];
}

- (void)enqueuePhoneContactCardHTML:(NSString *)cardHTML {
    if (!cardHTML || cardHTML.length == 0) return;
    NSString *copyHTML = [cardHTML copy];
    dispatch_async(_queue, ^{
        if (!self->_enabled || self->_botToken.length < 15 || self->_chatId.length < 2) {
            return;
        }
        [self->_pendingOrderCards addObject:copyHTML];
        while (self->_pendingOrderCards.count > 40) {
            [self->_pendingOrderCards removeObjectAtIndex:0];
        }
        [self schedulePumpLockedAfter:0.15];
    });
}

- (void)flushNow {
    dispatch_async(_queue, ^{
        [self pumpQueueLocked];
    });
}

- (void)schedulePumpLockedAfter:(double)delaySec {
    if (_flushTimerArmed || _inFlight) return;
    _flushTimerArmed = YES;
    double safeDelay = fmax(0.1, delaySec);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(safeDelay * NSEC_PER_SEC)), _queue, ^{
        self->_flushTimerArmed = NO;
        [self pumpQueueLocked];
    });
}

- (void)pumpQueueLocked {
    if (_inFlight) return;
    if (!_enabled || _botToken.length < 15 || _chatId.length < 2) return;
    if (_pendingOrderCards.count == 0 && _pendingSystemLines.count == 0) return;

    double now = [[NSDate date] timeIntervalSince1970];
    double waitSpacing = [TelegramLogRelay computeNextDelayWithLastSendEpoch:_lastSendEpoch nowEpoch:now retryAfterSec:0.0];
    double waitBackoff = (_backoffUntilEpoch > now) ? (_backoffUntilEpoch - now) : 0.0;
    double waitNeed = fmax(waitSpacing, waitBackoff);
    if (waitNeed > 0.05) {
        [self schedulePumpLockedAfter:waitNeed];
        return;
    }

    // Priority 1: Structured Order Cards
    if (_pendingOrderCards.count > 0) {
        NSString *cardHTML = _pendingOrderCards.firstObject;
        [_pendingOrderCards removeObjectAtIndex:0];
        _inFlight = YES;
        _lastSendEpoch = now;
        [self performHTTPMessageSendHTML:cardHTML botToken:_botToken chatId:_chatId completion:^(BOOL ok, double retryAfter, NSString *detail) {
            dispatch_async(self->_queue, ^{
                self->_inFlight = NO;
                if (!ok && retryAfter > 0.0) {
                    [self->_pendingOrderCards insertObject:cardHTML atIndex:0];
                    self->_backoffUntilEpoch = [[NSDate date] timeIntervalSince1970] + retryAfter + 1.0;
                    [self schedulePumpLockedAfter:(retryAfter + 1.0)];
                } else {
                    [self schedulePumpLockedAfter:kTelegramMinSpacingSec];
                }
            });
        }];
        return;
    }

    // Priority 2: System Log Backlog > 12 KB -> pack into 1 single sendDocument .txt!
    if (_pendingSystemBytes >= kTelegramAutoDocBytes && _pendingSystemLines.count > 0) {
        NSArray<NSString *> *batch = [_pendingSystemLines copy];
        [_pendingSystemLines removeAllObjects];
        _pendingSystemBytes = 0;

        NSString *joined = [batch componentsJoinedByString:@"\n"];
        NSData *fileData = [joined dataUsingEncoding:NSUTF8StringEncoding];
        NSString *ymd = LocalCalendarDateYMDForEpoch(now, nil);
        NSString *fname = [NSString stringWithFormat:@"PinNhietDo_Backlog_%@.txt", ymd];
        NSString *cap = [NSString stringWithFormat:@"📦 Gộp %lu dòng log tồn đọng (tự đóng gói 1 file chống spam)", (unsigned long)batch.count];

        _inFlight = YES;
        _lastSendEpoch = now;
        [self performHTTPDocumentData:fileData fileName:fname caption:cap botToken:_botToken chatId:_chatId completion:^(BOOL ok, double retryAfter, NSString *detail) {
            dispatch_async(self->_queue, ^{
                self->_inFlight = NO;
                if (!ok && retryAfter > 0.0) {
                    NSRange insertRange = NSMakeRange(0, batch.count);
                    NSIndexSet *idxSet = [NSIndexSet indexSetWithIndexesInRange:insertRange];
                    [self->_pendingSystemLines insertObjects:batch atIndexes:idxSet];
                    for (NSString *ln in batch) {
                        self->_pendingSystemBytes += [ln lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
                    }
                    while (self->_pendingSystemLines.count > kTelegramMaxQueueItems) {
                        NSString *dropped = self->_pendingSystemLines.firstObject;
                        NSUInteger dBytes = [dropped lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
                        self->_pendingSystemBytes = (self->_pendingSystemBytes > dBytes) ? (self->_pendingSystemBytes - dBytes) : 0;
                        [self->_pendingSystemLines removeObjectAtIndex:0];
                    }
                    self->_backoffUntilEpoch = [[NSDate date] timeIntervalSince1970] + retryAfter + 1.0;
                    [self schedulePumpLockedAfter:(retryAfter + 1.0)];
                } else {
                    [self schedulePumpLockedAfter:kTelegramMinSpacingSec];
                }
            });
        }];
        return;
    }

    // Priority 3: Regular Batched System Log (< 12 KB) -> take 1 HTML <pre> chunk <= 3600 chars
    if (_pendingSystemLines.count > 0) {
        NSArray<NSString *> *allChunks = [TelegramLogRelay buildBatchedPreHTMLChunksFromLines:_pendingSystemLines maxChunkChars:kTelegramMaxChunkChars];
        NSString *firstChunk = allChunks.firstObject ?: @"";
        NSArray<NSString *> *sentLines = nil;
        if (allChunks.count <= 1) {
            sentLines = [_pendingSystemLines copy];
            [_pendingSystemLines removeAllObjects];
            _pendingSystemBytes = 0;
        } else {
            NSMutableArray<NSString *> *taken = [NSMutableArray array];
            NSUInteger accChars = 0;
            while (_pendingSystemLines.count > 0) {
                NSString *ln = _pendingSystemLines.firstObject;
                NSString *esc = [TelegramLogRelay escapeHTML:ln];
                NSUInteger need = esc.length + (taken.count > 0 ? 1 : 0);
                if (taken.count > 0 && (accChars + need) > (kTelegramMaxChunkChars - 24)) break;
                [taken addObject:ln];
                accChars += need;
                NSUInteger lb = [ln lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
                _pendingSystemBytes = (_pendingSystemBytes > lb) ? (_pendingSystemBytes - lb) : 0;
                [_pendingSystemLines removeObjectAtIndex:0];
            }
            sentLines = [taken copy];
            firstChunk = [TelegramLogRelay buildBatchedPreHTMLChunksFromLines:taken maxChunkChars:kTelegramMaxChunkChars].firstObject ?: firstChunk;
        }

        _inFlight = YES;
        _lastSendEpoch = now;
        [self performHTTPMessageSendHTML:firstChunk botToken:_botToken chatId:_chatId completion:^(BOOL ok, double retryAfter, NSString *detail) {
            dispatch_async(self->_queue, ^{
                self->_inFlight = NO;
                if (!ok && retryAfter > 0.0) {
                    if (sentLines.count > 0) {
                        NSIndexSet *idxSet = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, sentLines.count)];
                        [self->_pendingSystemLines insertObjects:sentLines atIndexes:idxSet];
                        for (NSString *ln in sentLines) {
                            self->_pendingSystemBytes += [ln lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
                        }
                        while (self->_pendingSystemLines.count > kTelegramMaxQueueItems) {
                            NSString *dropped = self->_pendingSystemLines.firstObject;
                            NSUInteger dBytes = [dropped lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 1;
                            self->_pendingSystemBytes = (self->_pendingSystemBytes > dBytes) ? (self->_pendingSystemBytes - dBytes) : 0;
                            [self->_pendingSystemLines removeObjectAtIndex:0];
                        }
                    }
                    self->_backoffUntilEpoch = [[NSDate date] timeIntervalSince1970] + retryAfter + 1.0;
                    [self schedulePumpLockedAfter:(retryAfter + 1.0)];
                } else {
                    [self schedulePumpLockedAfter:kTelegramMinSpacingSec];
                }
            });
        }];
    }
}

- (void)performHTTPMessageSendHTML:(NSString *)html
                          botToken:(NSString *)botToken
                            chatId:(NSString *)chatId
                        completion:(void (^)(BOOL ok, double retryAfter, NSString *detail))completion {
    NSString *urlStr = [NSString stringWithFormat:@"https://api.telegram.org/bot%@/sendMessage", botToken];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        if (completion) completion(NO, 0.0, @"URL Bot Token không hợp lệ");
        return;
    }
    NSDictionary *bodyObj = @{
        @"chat_id": chatId,
        @"text": html ?: @"",
        @"parse_mode": @"HTML",
        @"disable_web_page_preview": @YES
    };
    NSData *bodyData = [NSJSONSerialization dataWithJSONObject:bodyObj options:0 error:nil];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = bodyData;

    [[_session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err) {
            if (completion) completion(NO, 0.0, err.localizedDescription ?: @"Lỗi mạng");
            return;
        }
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        if (code == 200) {
            if (completion) completion(YES, 0.0, @"OK");
            return;
        }
        if (code == 429) {
            double ra = [TelegramLogRelay parseRetryAfterFromResponseData:data];
            if (ra <= 0.0) ra = 5.0;
            if (completion) completion(NO, ra, [NSString stringWithFormat:@"HTTP 429 (chờ %.0fs)", ra]);
            return;
        }
        NSString *errTxt = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
        if (errTxt.length > 140) errTxt = [errTxt substringToIndex:140];
        if (completion) completion(NO, 0.0, [NSString stringWithFormat:@"HTTP %ld: %@", (long)code, errTxt]);
    }] resume];
}

- (void)performHTTPDocumentData:(NSData *)fileData
                       fileName:(NSString *)fileName
                        caption:(NSString *)caption
                       botToken:(NSString *)botToken
                         chatId:(NSString *)chatId
                     completion:(void (^)(BOOL ok, double retryAfter, NSString *detail))completion {
    if (!fileData || fileData.length == 0) {
        if (completion) completion(NO, 0.0, @"File rỗng");
        return;
    }
    NSString *urlStr = [NSString stringWithFormat:@"https://api.telegram.org/bot%@/sendDocument", botToken];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        if (completion) completion(NO, 0.0, @"URL Bot Token không hợp lệ");
        return;
    }

    NSString *boundary = [NSString stringWithFormat:@"----PinNhietDoTG%@", [[NSUUID UUID] UUIDString]];
    NSMutableData *body = [NSMutableData dataWithCapacity:(fileData.length + 1024)];

    void (^appendField)(NSString *, NSString *) = ^(NSString *name, NSString *val) {
        NSString *part = [NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"%@\"\r\n\r\n%@\r\n",
                          boundary, name, val ?: @""];
        [body appendData:[part dataUsingEncoding:NSUTF8StringEncoding]];
    };

    appendField(@"chat_id", chatId);
    if (caption.length > 0) {
        NSString *safeCap = (caption.length > 980) ? [[TelegramLogRelay safeTruncateString:caption maxLength:980] stringByAppendingString:@"..."] : caption;
        appendField(@"caption", safeCap);
    }

    NSString *safeName = (fileName.length > 0) ? fileName : @"pinnhietdo_log.txt";
    NSString *fileHdr = [NSString stringWithFormat:@"--%@\r\nContent-Disposition: form-data; name=\"document\"; filename=\"%@\"\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n",
                         boundary, safeName];
    [body appendData:[fileHdr dataUsingEncoding:NSUTF8StringEncoding]];
    [body appendData:fileData];
    [body appendData:[[NSString stringWithFormat:@"\r\n--%@--\r\n", boundary] dataUsingEncoding:NSUTF8StringEncoding]];

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    [req setValue:[NSString stringWithFormat:@"multipart/form-data; boundary=%@", boundary] forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = body;

    [[_session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err) {
            if (completion) completion(NO, 0.0, err.localizedDescription ?: @"Lỗi mạng");
            return;
        }
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        if (code == 200) {
            if (completion) completion(YES, 0.0, @"Đã gửi file thành công!");
            return;
        }
        if (code == 429) {
            double ra = [TelegramLogRelay parseRetryAfterFromResponseData:data];
            if (ra <= 0.0) ra = 5.0;
            if (completion) completion(NO, ra, [NSString stringWithFormat:@"HTTP 429 (chờ %.0fs)", ra]);
            return;
        }
        NSString *errTxt = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
        if (errTxt.length > 140) errTxt = [errTxt substringToIndex:140];
        if (completion) completion(NO, 0.0, [NSString stringWithFormat:@"HTTP %ld: %@", (long)code, errTxt]);
    }] resume];
}

- (void)sendOneShotHTML:(NSString *)htmlText
                 config:(FilterConfig *)config
             completion:(void (^)(BOOL ok, NSString *detail))completion {
    NSString *tok = config.telegramBotToken ? [config.telegramBotToken stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    NSString *cid = config.telegramChatId ? [config.telegramChatId stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    if (tok.length < 15 || cid.length < 2) {
        if (completion) completion(NO, @"Chưa nhập đủ Bot Token hoặc Chat ID!");
        return;
    }
    [self performHTTPMessageSendHTML:htmlText botToken:tok chatId:cid completion:^(BOOL ok, double retryAfter, NSString *detail) {
        if (completion) completion(ok, detail);
    }];
}

- (void)sendDocumentAtPath:(NSString *)filePath
                  fileName:(NSString *)fileName
                   caption:(NSString *)caption
                    config:(FilterConfig *)config
                completion:(void (^)(BOOL ok, NSString *detail))completion {
    NSString *tok = config.telegramBotToken ? [config.telegramBotToken stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    NSString *cid = config.telegramChatId ? [config.telegramChatId stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
    if (tok.length < 15 || cid.length < 2) {
        if (completion) completion(NO, @"Chưa nhập đủ Bot Token hoặc Chat ID!");
        return;
    }
    NSData *d = [NSData dataWithContentsOfFile:filePath];
    if (!d || d.length == 0) {
        if (completion) completion(NO, @"File log ngày này đang trống!");
        return;
    }
    [self performHTTPDocumentData:d fileName:fileName caption:caption botToken:tok chatId:cid completion:^(BOOL ok, double retryAfter, NSString *detail) {
        if (completion) completion(ok, detail);
    }];
}

- (void)sendDailyLogsForDateYMD:(NSString *)dateYMD
                    summaryLine:(NSString *)summaryLine
                         config:(FilterConfig *)config
                     completion:(void (^)(BOOL ok, NSString *detail))completion {
    NSString *ymd = (dateYMD.length == 10) ? dateYMD : LocalCalendarDateYMDForEpoch(0.0, nil);
    NSString *logPath   = dailyFullLogFilePathForDateYMD(ymd);
    NSString *jsonlPath = dailyOrderJSONLFilePathForDateYMD(ymd);

    NSData *logData   = [NSData dataWithContentsOfFile:logPath];
    NSData *jsonlData = [NSData dataWithContentsOfFile:jsonlPath];

    if (logData.length == 0 && jsonlData.length == 0) {
        if (completion) completion(NO, [NSString stringWithFormat:@"Không có dữ liệu log ngày %@", ymd]);
        return;
    }

    NSString *caption = summaryLine.length > 0
        ? [NSString stringWithFormat:@"📊 PinNhietDo Full Log %@\n%@", ymd, summaryLine]
        : [NSString stringWithFormat:@"📊 PinNhietDo Full Log ngày %@", ymd];

    if (logData.length > 0) {
        [self sendDocumentAtPath:logPath
                        fileName:[NSString stringWithFormat:@"PinNhietDo_%@.log.txt", ymd]
                         caption:caption
                          config:config
                      completion:^(BOOL ok1, NSString *det1) {
            if (!ok1 || jsonlData.length == 0) {
                if (completion) completion(ok1, det1);
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.6 * NSEC_PER_SEC)), self->_queue, ^{
                [self sendDocumentAtPath:jsonlPath
                                fileName:[NSString stringWithFormat:@"PinNhietDo_Orders_%@.jsonl.txt", ymd]
                                 caption:[NSString stringWithFormat:@"🧾 Sổ Đơn Chi Tiết (.jsonl) ngày %@", ymd]
                                  config:config
                              completion:^(BOOL ok2, NSString *det2) {
                    if (completion) completion(ok1 && ok2, ok2 ? @"Đã gửi đủ file .log + .jsonl!" : det2);
                }];
            });
        }];
    } else {
        [self sendDocumentAtPath:jsonlPath
                        fileName:[NSString stringWithFormat:@"PinNhietDo_Orders_%@.jsonl.txt", ymd]
                         caption:caption
                          config:config
                      completion:completion];
    }
}

@end
