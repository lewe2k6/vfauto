#ifndef TelegramLogRelay_h
#define TelegramLogRelay_h

#import <Foundation/Foundation.h>
#import "SharedConfig.h"

@interface TelegramLogRelay : NSObject

+ (instancetype)sharedRelay;

// Refresh active Bot Token / Chat ID / Mode from FilterConfig (safe from any thread)
- (void)updateWithConfig:(FilterConfig *)config;

// Enqueue a formatted daemon system log line (batched every 6s when telegramLogMode == 1; 0% rate-limit risk)
- (void)enqueueSystemLogLine:(NSString *)formattedLine;

// Enqueue a structured order decision card (ACCEPT / REJECT / HOLD_50 / AR_ACCEPT)
- (void)enqueueOrderCardRecord:(NSDictionary *)recordDict;

// Enqueue a clickable customer phone card (outside <pre>/<code> so Telegram iOS auto-links tap-to-call)
- (void)enqueuePhoneContactCardHTML:(NSString *)cardHTML;

// Force-flush pending batch asynchronously (e.g. before daemon shutdown or 00:00 rollover)
- (void)flushNow;

// Direct one-shot HTML message send (Test button & "Gửi đơn này lên Telegram")
- (void)sendOneShotHTML:(NSString *)htmlText
                 config:(FilterConfig *)config
             completion:(void (^)(BOOL ok, NSString *detail))completion;

// Direct multipart file upload via Telegram sendDocument (up to 50 MB in 1 single API call)
- (void)sendDocumentAtPath:(NSString *)filePath
                  fileName:(NSString *)fileName
                   caption:(NSString *)caption
                    config:(FilterConfig *)config
                completion:(void (^)(BOOL ok, NSString *detail))completion;

// Send full daily .log (and .jsonl if present) bundle with summary caption
- (void)sendDailyLogsForDateYMD:(NSString *)dateYMD
                    summaryLine:(NSString *)summaryLine
                         config:(FilterConfig *)config
                     completion:(void (^)(BOOL ok, NSString *detail))completion;

// Pure deterministic helpers exposed for native verification suite (TEST 26)
+ (NSString *)escapeHTML:(NSString *)raw;
+ (NSString *)cleanOCRAddressText:(NSString *)raw;
+ (NSString *)formatOrderCardHTMLFromRecord:(NSDictionary *)rec;
+ (NSString *)formatPhoneContactCardHTMLWithPhone:(NSString *)phone
                                        actorName:(NSString *)actorName
                                     serviceTitle:(NSString *)serviceTitle
                                          orderId:(NSString *)orderId
                                        sourceTag:(NSString *)sourceTag
                                        statusStr:(NSString *)statusStr
                                          timeStr:(NSString *)timeStr;
+ (NSString *)formatPhoneContactCardHTMLWithPrimaryPhone:(NSString *)primaryPhone
                                           customerPhone:(NSString *)customerPhone
                                             pickupPhone:(NSString *)pickupPhone
                                            dropoffPhone:(NSString *)dropoffPhone
                                               actorName:(NSString *)actorName
                                            serviceTitle:(NSString *)serviceTitle
                                                 orderId:(NSString *)orderId
                                               sourceTag:(NSString *)sourceTag
                                               statusStr:(NSString *)statusStr
                                                 timeStr:(NSString *)timeStr;
+ (NSArray<NSString *> *)buildBatchedPreHTMLChunksFromLines:(NSArray<NSString *> *)lines
                                               maxChunkChars:(NSUInteger)maxChars;
+ (double)computeNextDelayWithLastSendEpoch:(double)lastSendEpoch
                                   nowEpoch:(double)nowEpoch
                              retryAfterSec:(double)retryAfterSec;
+ (double)parseRetryAfterFromResponseData:(NSData *)data;

@end

#endif /* TelegramLogRelay_h */
