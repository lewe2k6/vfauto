#import "FarePopupOverlayHUD.h"
#import <QuartzCore/QuartzCore.h>
#import <CoreText/CoreText.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>

static NSString *formatPopupVND(NSInteger vnd) {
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

static void drawCTStringInContext(CGContextRef ctx,
                                  NSString *text,
                                  CGFloat fontSizePx,
                                  BOOL bold,
                                  CGFloat r, CGFloat g, CGFloat b, CGFloat a,
                                  CGFloat x, CGFloat baselineY, CGFloat maxWidthPx) {
    if (!ctx || !text || text.length == 0) return;
    NSString *fontName = bold ? @"HelveticaNeue-Bold" : @"HelveticaNeue-Medium";
    CTFontRef font = CTFontCreateWithName((__bridge CFStringRef)fontName, fontSizePx, NULL);
    if (!font) {
        font = CTFontCreateUIFontForLanguage(bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, fontSizePx, NULL);
    }
    if (!font) return;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGFloat comps[4] = { r, g, b, a };
    CGColorRef col = CGColorCreate(cs, comps);
    CGColorSpaceRelease(cs);

    NSDictionary *attrs = @{
        (__bridge NSString *)kCTFontAttributeName: (__bridge id)font,
        (__bridge NSString *)kCTForegroundColorAttributeName: (__bridge id)col
    };
    NSAttributedString *as = [[NSAttributedString alloc] initWithString:text attributes:attrs];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
    if (line) {
        double w = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
        if (maxWidthPx > 20.0 && w > maxWidthPx) {
            // Shrink font proportionally so long addresses/prices fit cleanly without clipping
            CGFloat shrunkSize = fmax(10.0, fontSizePx * (CGFloat)(maxWidthPx / w));
            CFRelease(line);
            CFRelease(font);
            font = CTFontCreateWithName((__bridge CFStringRef)fontName, shrunkSize, NULL);
            if (!font) font = CTFontCreateUIFontForLanguage(bold ? kCTFontUIFontEmphasizedSystem : kCTFontUIFontSystem, shrunkSize, NULL);
            if (font) {
                NSDictionary *sAttrs = @{
                    (__bridge NSString *)kCTFontAttributeName: (__bridge id)font,
                    (__bridge NSString *)kCTForegroundColorAttributeName: (__bridge id)col
                };
                NSAttributedString *sas = [[NSAttributedString alloc] initWithString:text attributes:sAttrs];
                line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)sas);
            } else {
                line = NULL;
            }
        }
        if (line) {
            CGContextSetTextMatrix(ctx, CGAffineTransformIdentity);
            CGContextSetTextPosition(ctx, x, baselineY);
            CTLineDraw(line, ctx);
            CFRelease(line);
        }
    }
    if (col) CGColorRelease(col);
    if (font) CFRelease(font);
}

@implementation FarePopupOverlayHUD {
    dispatch_queue_t _hudQueue;
    CGSize _logicalSize;
    CGFloat _screenScale;

    id _caContext;
    CALayer *_rootLayer;
    CALayer *_pillLayer;
    CALayer *_popupLayer;
    BOOL _contextReady;
    double _lastInitEpoch;

    NSString *_lastPillKey;
    uint64_t _popupGeneration;
}

+ (instancetype)sharedHUD {
    static FarePopupOverlayHUD *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[FarePopupOverlayHUD alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _hudQueue = dispatch_queue_create("com.vn.utility.giagoc.hud", DISPATCH_QUEUE_SERIAL);
        _logicalSize = CGSizeMake(375.0, 667.0);
        _screenScale = 2.0;
        _lastPillKey = @"";
        _popupGeneration = 0;
    }
    return self;
}

+ (CGRect)pillLogicalFrameForScreenSize:(CGSize)screenSize {
    CGFloat sw = (screenSize.width >= 300.0) ? screenSize.width : 375.0;
    CGFloat w  = 92.0;
    CGFloat h  = 16.5;
    CGFloat x  = fmin(sw - w - 68.0, 215.0);
    if (x < 120.0) x = (sw - w) * 0.5;
    return CGRectMake(x, 1.8, w, h);
}

+ (CGRect)popupLogicalFrameForPosition:(NSInteger)position screenSize:(CGSize)screenSize {
    CGFloat sw = (screenSize.width >= 300.0) ? screenSize.width : 375.0;
    CGFloat sh = (screenSize.height >= 500.0) ? screenSize.height : 667.0;
    CGFloat w  = fmin(343.0, sw - 24.0);
    CGFloat h  = 98.0;
    CGFloat x  = floor((sw - w) * 0.5);
    CGFloat y  = 108.0; // Top clear of y=52pt [X] button
    if (position == 1) {
        y = floor((sh - h) * 0.42); // Center-ish ~240-260pt
    } else if (position == 2) {
        y = fmax(108.0, sh - h - 74.0); // Just above y=640pt Accept bar (~495pt on iPhone 6s/8)
    }
    return CGRectMake(x, y, w, h);
}

+ (CGImageRef)createStatusPillBitmapWithText:(NSString *)text
                                      dotRed:(CGFloat)r
                                    dotGreen:(CGFloat)g
                                     dotBlue:(CGFloat)b
                                       scale:(CGFloat)scale {
    CGFloat sc = (scale >= 1.0 && scale <= 3.0) ? scale : 2.0;
    size_t w = (size_t)llround(92.0 * sc);
    size_t h = (size_t)llround(16.5 * sc);

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;

    CGContextClearRect(ctx, CGRectMake(0, 0, w, h));

    // Rounded capsule background
    CGFloat pad = 0.75 * sc;
    CGRect box = CGRectMake(pad, pad, w - pad * 2.0, h - pad * 2.0);
    CGFloat radius = box.size.height * 0.5;
    CGPathRef path = CGPathCreateWithRoundedRect(box, radius, radius, NULL);

    CGContextSetRGBFillColor(ctx, 0.04, 0.07, 0.12, 0.92);
    CGContextAddPath(ctx, path);
    CGContextFillPath(ctx);

    CGContextSetRGBStrokeColor(ctx, r, g, b, 0.85);
    CGContextSetLineWidth(ctx, 1.0 * sc);
    CGContextAddPath(ctx, path);
    CGContextStrokePath(ctx);
    CGPathRelease(path);

    // Status dot
    CGFloat dotD = 5.4 * sc;
    CGFloat dotX = 6.5 * sc;
    CGFloat dotY = (h - dotD) * 0.5;
    CGContextSetRGBFillColor(ctx, r, g, b, 1.0);
    CGContextFillEllipseInRect(ctx, CGRectMake(dotX, dotY, dotD, dotD));

    // Crisp text
    CGFloat textX = dotX + dotD + 4.5 * sc;
    CGFloat maxTextW = (CGFloat)w - textX - 5.0 * sc;
    drawCTStringInContext(ctx, text ?: @"SOI GIÁ", 9.6 * sc, YES,
                          0.95, 0.98, 1.0, 1.0,
                          textX, floor(h * 0.28), maxTextW);

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return img;
}

+ (CGImageRef)createFarePopupBitmapWithOrigFare:(NSInteger)origFare
                                        payFare:(NSInteger)payFare
                                       discount:(NSInteger)discount
                                   serviceTitle:(NSString *)serviceTitle
                                      routeMeta:(NSString *)routeMeta
                                     detailLine:(NSString *)detailLine
                                     isShopee2H:(BOOL)isShopee2H
                                         isFood:(BOOL)isFood
                                          scale:(CGFloat)scale {
    CGFloat sc = (scale >= 1.0 && scale <= 3.0) ? scale : 2.0;
    size_t w = (size_t)llround(343.0 * sc);
    size_t h = (size_t)llround(98.0 * sc);

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;

    CGContextClearRect(ctx, CGRectMake(0, 0, w, h));

    // Border accent color by order type / voucher presence
    CGFloat br = 0.14, bg = 0.85, bb = 0.58; // Emerald default
    if (isFood) {
        br = 0.98; bg = 0.36; bb = 0.32;     // Coral Red for Food
    } else if (isShopee2H) {
        br = 1.00; bg = 0.54; bb = 0.16;     // Shopee Orange for Shopee 2H
    } else if (discount >= 1000) {
        br = 1.00; bg = 0.78; bb = 0.16;     // Gold Amber when voucher applied!
    }

    CGFloat pad = 1.5 * sc;
    CGRect box = CGRectMake(pad, pad, w - pad * 2.0, h - pad * 2.0);
    CGPathRef cardPath = CGPathCreateWithRoundedRect(box, 16.0 * sc, 16.0 * sc, NULL);

    // High-contrast dark backdrop for outdoor sunlight readability on iPhone 6s
    CGContextSetRGBFillColor(ctx, 0.04, 0.06, 0.11, 0.95);
    CGContextAddPath(ctx, cardPath);
    CGContextFillPath(ctx);

    // Crisp colored glow border
    CGContextSetRGBStrokeColor(ctx, br, bg, bb, 0.95);
    CGContextSetLineWidth(ctx, 2.2 * sc);
    CGContextAddPath(ctx, cardPath);
    CGContextStrokePath(ctx);
    CGPathRelease(cardPath);

    // Left vertical accent stripe
    CGRect bar = CGRectMake(10.0 * sc, 12.0 * sc, 4.5 * sc, h - 24.0 * sc);
    CGPathRef barPath = CGPathCreateWithRoundedRect(bar, 2.25 * sc, 2.25 * sc, NULL);
    CGContextSetRGBFillColor(ctx, br, bg, bb, 1.0);
    CGContextAddPath(ctx, barPath);
    CGContextFillPath(ctx);
    CGPathRelease(barPath);

    CGFloat leftX = 22.0 * sc;
    CGFloat maxW  = (CGFloat)w - leftX - 14.0 * sc;

    // Row 1 (Top): Service title + km meta (CoreGraphics y=0 is bottom, so top row is near y=75pt!)
    NSString *topStr = (routeMeta.length > 0)
        ? [NSString stringWithFormat:@"%@  •  %@", (serviceTitle.length > 0 ? serviceTitle.uppercaseString : @"XANH SM"), routeMeta]
        : (serviceTitle.length > 0 ? serviceTitle.uppercaseString : @"XANH SM");
    drawCTStringInContext(ctx, topStr, 12.0 * sc, YES,
                          br, fmin(1.0, bg + 0.12), fmin(1.0, bb + 0.12), 1.0,
                          leftX, 75.5 * sc, maxW);

    // Row 2 (Center — HUGE 34pt Bold Original Fare!)
    NSString *fareStr = (origFare > 0)
        ? [NSString stringWithFormat:@"GIÁ GỐC: %@", formatPopupVND(origFare)]
        : @"ĐANG ĐỌC GIÁ GỐC...";
    drawCTStringInContext(ctx, fareStr, 31.0 * sc, YES,
                          1.0, 1.0, 1.0, 1.0,
                          leftX, 34.0 * sc, maxW);

    // Row 3 (Bottom): Voucher discount highlight OR sender -> receiver / pickup summary
    if (discount >= 1000 && payFare > 0 && payFare < origFare) {
        NSString *vStr = [NSString stringWithFormat:@"Khách trả: %@  •  Mã giảm: -%@",
                          formatPopupVND(payFare), formatPopupVND(discount)];
        drawCTStringInContext(ctx, vStr, 12.8 * sc, YES,
                              1.0, 0.82, 0.25, 1.0,
                              leftX, 12.0 * sc, maxW);
    } else {
        NSString *sub = (detailLine.length > 0) ? detailLine : @"Không mã giảm giá";
        drawCTStringInContext(ctx, sub, 12.0 * sc, NO,
                              0.78, 0.86, 0.94, 0.95,
                              leftX, 12.0 * sc, maxW);
    }

    CGImageRef outImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return outImg;
}

- (void)configureWithLogicalScreenSize:(CGSize)logicalSize scale:(CGFloat)scale {
    dispatch_async(_hudQueue, ^{
        if (logicalSize.width >= 300.0 && logicalSize.height >= 500.0) {
            self->_logicalSize = logicalSize;
        }
        if (scale >= 1.0 && scale <= 3.0) {
            self->_screenScale = scale;
        }
    });
}

- (BOOL)isContextValidLocked {
    if (!_caContext) return NO;
    @try {
        SEL vSel = NSSelectorFromString(@"valid");
        if ([_caContext respondsToSelector:vSel]) {
            if (!((BOOL (*)(id, SEL))objc_msgSend)(_caContext, vSel)) return NO;
        }
        SEL idSel = NSSelectorFromString(@"contextId");
        if ([_caContext respondsToSelector:idSel]) {
            if (((uint32_t (*)(id, SEL))objc_msgSend)(_caContext, idSel) == 0) return NO;
        }
        return YES;
    } @catch (NSException *e) {
        return NO;
    }
}

- (void)invalidateLocked {
    @try {
        if (_pillLayer || _popupLayer) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _pillLayer.hidden = YES;
            _pillLayer.contents = nil;
            _popupLayer.hidden = YES;
            _popupLayer.contents = nil;
            [CATransaction commit];
            [CATransaction flush];
        }
        if (_caContext) {
            SEL invSel = NSSelectorFromString(@"invalidate");
            if ([_caContext respondsToSelector:invSel]) {
                ((void (*)(id, SEL))objc_msgSend)(_caContext, invSel);
            }
        }
    } @catch (NSException *e) {}
    _caContext = nil;
    _rootLayer = nil;
    _pillLayer = nil;
    _popupLayer = nil;
    _contextReady = NO;
    _lastInitEpoch = 0.0;
    _lastPillKey = @"";
}

- (BOOL)ensureContextReadyLocked {
    double now = [[NSDate date] timeIntervalSince1970];
    if (_contextReady && _caContext && _rootLayer && _pillLayer && _popupLayer) {
        if ([self isContextValidLocked]) return YES;
        [self invalidateLocked];
    }
    if ((now - _lastInitEpoch) < 1.2) return NO;
    _lastInitEpoch = now;

    @try {
        void *qc = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY);
        Class caCtxCls = NSClassFromString(@"CAContext");
        Class caDispCls = NSClassFromString(@"CADisplay");
        if (!caCtxCls) return NO;

        uint32_t dispId = 1;
        if (caDispCls && [caDispCls respondsToSelector:NSSelectorFromString(@"mainDisplay")]) {
            id mainDisp = [caDispCls valueForKey:@"mainDisplay"];
            if (mainDisp && [mainDisp respondsToSelector:NSSelectorFromString(@"displayId")]) {
                NSNumber *dn = [mainDisp valueForKey:@"displayId"];
                if ([dn respondsToSelector:@selector(unsignedIntValue)] && [dn unsignedIntValue] > 0) {
                    dispId = [dn unsignedIntValue];
                }
            }
        }

        NSMutableDictionary *opts = [NSMutableDictionary dictionaryWithDictionary:@{
            @"displayable": @YES,
            @"secure": @YES,
            @"ignoresHitTest": @YES,
            @"displayId": @(dispId)
        }];
        if (qc) {
            NSString * const *kDisp = (NSString * const *)dlsym(qc, "kCAContextDisplayable");
            if (kDisp && *kDisp) opts[*kDisp] = @YES;
            NSString * const *kSec  = (NSString * const *)dlsym(qc, "kCAContextSecure");
            if (kSec && *kSec) opts[*kSec] = @YES;
            NSString * const *kHit  = (NSString * const *)dlsym(qc, "kCAContextIgnoresHitTest");
            if (kHit && *kHit) opts[*kHit] = @YES;
            NSString * const *kDid  = (NSString * const *)dlsym(qc, "kCAContextDisplayId");
            if (kDid && *kDid) opts[*kDid] = @(dispId);
        }

        id ctx = nil;
        SEL remOptSel = NSSelectorFromString(@"remoteContextWithOptions:");
        SEL remSel = NSSelectorFromString(@"remoteContext");
        if ([caCtxCls respondsToSelector:remOptSel]) {
            ctx = ((id (*)(id, SEL, NSDictionary *))objc_msgSend)(caCtxCls, remOptSel, opts);
        }
        if (!ctx && [caCtxCls respondsToSelector:remSel]) {
            ctx = ((id (*)(id, SEL))objc_msgSend)(caCtxCls, remSel);
        }
        if (!ctx) return NO;

        SEL hitSel = NSSelectorFromString(@"setIgnoresHitTest:");
        if ([ctx respondsToSelector:hitSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(ctx, hitSel, YES);
        SEL secSel = NSSelectorFromString(@"setSecure:");
        if ([ctx respondsToSelector:secSel]) ((void (*)(id, SEL, BOOL))objc_msgSend)(ctx, secSel, YES);
        SEL lvlSel = NSSelectorFromString(@"setLevel:");
        if ([ctx respondsToSelector:lvlSel]) ((void (*)(id, SEL, float))objc_msgSend)(ctx, lvlSel, 2500.0f);

        CGFloat physW = _logicalSize.width * _screenScale;
        CGFloat physH = _logicalSize.height * _screenScale;

        [CATransaction begin];
        [CATransaction setDisableActions:YES];

        CALayer *root = [CALayer layer];
        root.anchorPoint = CGPointZero;
        root.position = CGPointZero;
        root.bounds = CGRectMake(0, 0, physW, physH);
        root.backgroundColor = NULL;

        CGRect pLog = [FarePopupOverlayHUD pillLogicalFrameForScreenSize:_logicalSize];
        CALayer *pill = [CALayer layer];
        pill.anchorPoint = CGPointZero;
        pill.frame = CGRectMake(pLog.origin.x * _screenScale, pLog.origin.y * _screenScale,
                                pLog.size.width * _screenScale, pLog.size.height * _screenScale);
        pill.contentsGravity = kCAGravityResize;
        pill.hidden = YES;
        [root addSublayer:pill];

        CGRect popLog = [FarePopupOverlayHUD popupLogicalFrameForPosition:0 screenSize:_logicalSize];
        CALayer *popup = [CALayer layer];
        popup.anchorPoint = CGPointZero;
        popup.frame = CGRectMake(popLog.origin.x * _screenScale, popLog.origin.y * _screenScale,
                                 popLog.size.width * _screenScale, popLog.size.height * _screenScale);
        popup.contentsGravity = kCAGravityResize;
        popup.hidden = YES;
        [root addSublayer:popup];

        SEL layerSel = NSSelectorFromString(@"setLayer:");
        if ([ctx respondsToSelector:layerSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(ctx, layerSel, root);
        }
        [CATransaction commit];
        [CATransaction flush];

        _caContext = ctx;
        _rootLayer = root;
        _pillLayer = pill;
        _popupLayer = popup;
        _contextReady = YES;
        return YES;
    } @catch (NSException *e) {
        return NO;
    }
}

- (void)updatePillWithText:(NSString *)text
                    dotRed:(CGFloat)r
                  dotGreen:(CGFloat)g
                   dotBlue:(CGFloat)b
                   enabled:(BOOL)enabled {
    NSString *tCopy = [text copy] ?: @"";
    dispatch_async(_hudQueue, ^{
        @autoreleasepool {
            if (!enabled) {
                if (self->_pillLayer && !self->_pillLayer.hidden) {
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    self->_pillLayer.hidden = YES;
                    self->_pillLayer.contents = nil;
                    [CATransaction commit];
                    [CATransaction flush];
                }
                self->_lastPillKey = @"";
                return;
            }
            NSString *key = [NSString stringWithFormat:@"%@|%.2f|%.2f|%.2f", tCopy, r, g, b];
            if ([key isEqualToString:self->_lastPillKey] && self->_pillLayer && !self->_pillLayer.hidden) {
                return; // 0% CPU/GPU when unchanged!
            }
            if (![self ensureContextReadyLocked]) return;
            CGImageRef img = [FarePopupOverlayHUD createStatusPillBitmapWithText:tCopy dotRed:r dotGreen:g dotBlue:b scale:self->_screenScale];
            if (!img) return;
            CGRect pLog = [FarePopupOverlayHUD pillLogicalFrameForScreenSize:self->_logicalSize];
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            self->_pillLayer.frame = CGRectMake(pLog.origin.x * self->_screenScale, pLog.origin.y * self->_screenScale,
                                                pLog.size.width * self->_screenScale, pLog.size.height * self->_screenScale);
            self->_pillLayer.contents = (__bridge id)img;
            self->_pillLayer.hidden = NO;
            [CATransaction commit];
            [CATransaction flush];
            CGImageRelease(img);
            self->_lastPillKey = key;
        }
    });
}

- (void)showFarePopupWithOrigFare:(NSInteger)origFare
                          payFare:(NSInteger)payFare
                         discount:(NSInteger)discount
                     serviceTitle:(NSString *)serviceTitle
                        routeMeta:(NSString *)routeMeta
                       detailLine:(NSString *)detailLine
                       isShopee2H:(BOOL)isShopee2H
                           isFood:(BOOL)isFood
                         position:(NSInteger)position
                      durationSec:(double)durationSec {
    NSString *sCopy = [serviceTitle copy] ?: @"";
    NSString *rCopy = [routeMeta copy] ?: @"";
    NSString *dCopy = [detailLine copy] ?: @"";
    double safeDur  = fmax(1.5, fmin(6.0, durationSec > 0.0 ? durationSec : 3.0));

    dispatch_async(_hudQueue, ^{
        @autoreleasepool {
            if (![self ensureContextReadyLocked]) return;
            CGImageRef img = [FarePopupOverlayHUD createFarePopupBitmapWithOrigFare:origFare
                                                                            payFare:payFare
                                                                           discount:discount
                                                                       serviceTitle:sCopy
                                                                          routeMeta:rCopy
                                                                         detailLine:dCopy
                                                                         isShopee2H:isShopee2H
                                                                             isFood:isFood
                                                                              scale:self->_screenScale];
            if (!img) return;
            self->_popupGeneration += 1;
            uint64_t myGen = self->_popupGeneration;

            CGRect popLog = [FarePopupOverlayHUD popupLogicalFrameForPosition:position screenSize:self->_logicalSize];
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            self->_popupLayer.frame = CGRectMake(popLog.origin.x * self->_screenScale, popLog.origin.y * self->_screenScale,
                                                 popLog.size.width * self->_screenScale, popLog.size.height * self->_screenScale);
            self->_popupLayer.contents = (__bridge id)img;
            self->_popupLayer.hidden = NO;
            [CATransaction commit];
            [CATransaction flush];
            CGImageRelease(img);

            // Single 1-shot release timer: 0% CPU/GPU during display, 0 KB VRAM retained after expiry!
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(safeDur * NSEC_PER_SEC)), self->_hudQueue, ^{
                if (self->_popupGeneration != myGen) return;
                if (self->_popupLayer) {
                    [CATransaction begin];
                    [CATransaction setDisableActions:YES];
                    self->_popupLayer.hidden = YES;
                    self->_popupLayer.contents = nil;
                    [CATransaction commit];
                    [CATransaction flush];
                }
            });
        }
    });
}

- (void)hideAllImmediately {
    dispatch_async(_hudQueue, ^{
        self->_popupGeneration += 1;
        if (self->_pillLayer || self->_popupLayer) {
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            self->_pillLayer.hidden = YES;
            self->_pillLayer.contents = nil;
            self->_popupLayer.hidden = YES;
            self->_popupLayer.contents = nil;
            [CATransaction commit];
            [CATransaction flush];
        }
        self->_lastPillKey = @"";
    });
}

- (void)invalidateAndResetContext {
    dispatch_async(_hudQueue, ^{
        self->_popupGeneration += 1;
        [self invalidateLocked];
    });
}

@end
