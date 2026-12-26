#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Undocumented CoreGraphics classes, declared as found on macOS 26.6. Looked up at run time so a
// future macOS without them makes us fall back instead of failing to launch.
@interface MGVirtualDisplay : NSObject
/// Returns nil when macOS refuses or no longer offers virtual displays.
- (nullable instancetype)initWithName:(NSString *)name
                       maxPixelsWide:(uint32_t)maxWide
                       maxPixelsHigh:(uint32_t)maxHigh
                         millimeters:(CGSize)millimeters;
@property(readonly) CGDirectDisplayID displayID;
/// Width and height are in points; the backing store has twice as many pixels.
- (BOOL)setPointsWide:(uint32_t)wide high:(uint32_t)high refreshRate:(double)hz;
@end

/// Switches a display fully off or on. The change is undone by macOS if this process exits.
BOOL MGSetDisplaysEnabled(const CGDirectDisplayID *displays, uint32_t count, BOOL enabled);

/// Returns a negative value when the brightness cannot be read.
float MGGetBrightness(CGDirectDisplayID display);
BOOL MGSetBrightness(CGDirectDisplayID display, float value);

/// Shows the lock screen at once.
BOOL MGLockScreen(void);

NS_ASSUME_NONNULL_END
