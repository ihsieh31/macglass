#import "CPrivate.h"
#import <dlfcn.h>

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)w height:(uint32_t)h refreshRate:(double)r;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(nonatomic) uint32_t hiDPI;
@property(nonatomic, strong) NSArray *modes;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property(nonatomic, strong) NSString *name;
@property(nonatomic) uint32_t maxPixelsWide, maxPixelsHigh, productID, vendorID, serialNum;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, copy, nullable) void (^terminationHandler)(id, id);
@end
@interface CGVirtualDisplay : NSObject
- (nullable instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)d;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)s;
@property(readonly) uint32_t displayID;
@end

@implementation MGVirtualDisplay {
    CGVirtualDisplay *_display;
}

- (nullable instancetype)initWithName:(NSString *)name maxPixelsWide:(uint32_t)maxWide maxPixelsHigh:(uint32_t)maxHigh millimeters:(CGSize)mm {
    if (!(self = [super init])) return nil;
    Class descriptorClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class displayClass = NSClassFromString(@"CGVirtualDisplay");
    if (!descriptorClass || !displayClass) return nil;
    CGVirtualDisplayDescriptor *d = [descriptorClass new];
    d.name = name;
    d.maxPixelsWide = maxWide;
    d.maxPixelsHigh = maxHigh;
    d.sizeInMillimeters = mm;
    // Constant identity, so macOS remembers this display's settings between sessions.
    d.vendorID = 0x4D47;
    d.productID = 0x1;
    d.serialNum = 0x1;
    d.redPrimary = CGPointMake(0.640, 0.330);
    d.greenPrimary = CGPointMake(0.300, 0.600);
    d.bluePrimary = CGPointMake(0.150, 0.060);
    d.whitePoint = CGPointMake(0.3127, 0.3290);
    d.queue = dispatch_get_main_queue();
    _display = [[displayClass alloc] initWithDescriptor:d];
    return _display ? self : nil;
}

- (CGDirectDisplayID)displayID { return _display.displayID; }

- (BOOL)setPointsWide:(uint32_t)wide high:(uint32_t)high refreshRate:(double)hz {
    CGVirtualDisplaySettings *s = [NSClassFromString(@"CGVirtualDisplaySettings") new];
    CGVirtualDisplayMode *mode = [[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:wide height:high refreshRate:hz];
    if (!s || !mode) return NO;
    s.hiDPI = 1;
    s.modes = @[ mode ];
    return [_display applySettings:s];
}
@end

static void *lookup(const char *library, const char *symbol) {
    void *handle = dlopen(library, RTLD_LAZY);
    return handle ? dlsym(handle, symbol) : NULL;
}

BOOL MGSetDisplaysEnabled(const CGDirectDisplayID *displays, uint32_t count, BOOL enabled) {
    CGError (*configure)(CGDisplayConfigRef, CGDirectDisplayID, bool) =
        lookup("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", "SLSConfigureDisplayEnabled");
    if (!configure || count == 0) return NO;
    CGDisplayConfigRef config = NULL;
    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) return NO;
    for (uint32_t i = 0; i < count; i++) {
        if (configure(config, displays[i], enabled) != kCGErrorSuccess) {
            CGCancelDisplayConfiguration(config);
            return NO;
        }
    }
    return CGCompleteDisplayConfiguration(config, kCGConfigureForAppOnly) == kCGErrorSuccess;
}

static const char *kDisplayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices";

float MGGetBrightness(CGDirectDisplayID display) {
    int (*get)(CGDirectDisplayID, float *) = lookup(kDisplayServices, "DisplayServicesGetBrightness");
    float value = -1;
    return get && get(display, &value) == 0 ? value : -1;
}

BOOL MGSetBrightness(CGDirectDisplayID display, float value) {
    int (*set)(CGDirectDisplayID, float) = lookup(kDisplayServices, "DisplayServicesSetBrightness");
    return set && set(display, value) == 0;
}

BOOL MGLockScreen(void) {
    int (*lock)(void) = lookup("/System/Library/PrivateFrameworks/login.framework/login", "SACLockScreenImmediate");
    return lock && lock() == 0;
}
