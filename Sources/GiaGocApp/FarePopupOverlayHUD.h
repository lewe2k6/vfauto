#ifndef FarePopupOverlayHUD_h
#define FarePopupOverlayHUD_h

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@interface FarePopupOverlayHUD : NSObject

+ (instancetype)sharedHUD;

- (void)configureWithLogicalScreenSize:(CGSize)logicalSize scale:(CGFloat)scale;

// Update 0%-CPU Status Bar Pill (x=215..307pt, y=1.8..18.3pt, ~24KB VRAM)
- (void)updatePillWithText:(NSString *)text
                    dotRed:(CGFloat)r
                  dotGreen:(CGFloat)g
                   dotBlue:(CGFloat)b
                   enabled:(BOOL)enabled;

// Show 1-shot static @2x Original Fare Popup (343x98pt, 36pt bold fare, 0% GPU/CPU during display, auto-freed after durationSec)
- (void)showFarePopupWithOrigFare:(NSInteger)origFare
                          payFare:(NSInteger)payFare
                         discount:(NSInteger)discount
                     serviceTitle:(NSString *)serviceTitle
                        routeMeta:(NSString *)routeMeta
                       detailLine:(NSString *)detailLine
                       isShopee2H:(BOOL)isShopee2H
                           isFood:(BOOL)isFood
                         position:(NSInteger)position
                      durationSec:(double)durationSec;

- (void)hideAllImmediately;
- (void)invalidateAndResetContext;

// Exposed pure CoreGraphics/CoreText renderers & geometry helpers for native unit test verification (TEST 27)
+ (CGRect)pillLogicalFrameForScreenSize:(CGSize)screenSize;
+ (CGRect)popupLogicalFrameForPosition:(NSInteger)position screenSize:(CGSize)screenSize;
+ (CGImageRef)createStatusPillBitmapWithText:(NSString *)text
                                      dotRed:(CGFloat)r
                                    dotGreen:(CGFloat)g
                                     dotBlue:(CGFloat)b
                                       scale:(CGFloat)scale CF_RETURNS_RETAINED;
+ (CGImageRef)createFarePopupBitmapWithOrigFare:(NSInteger)origFare
                                        payFare:(NSInteger)payFare
                                       discount:(NSInteger)discount
                                   serviceTitle:(NSString *)serviceTitle
                                      routeMeta:(NSString *)routeMeta
                                     detailLine:(NSString *)detailLine
                                     isShopee2H:(BOOL)isShopee2H
                                         isFood:(BOOL)isFood
                                          scale:(CGFloat)scale CF_RETURNS_RETAINED;

@end

#endif /* FarePopupOverlayHUD_h */
