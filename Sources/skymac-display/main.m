// Its argument is the display's serial, 1 to 4: several of them stand side by side, one program each.
// Makes one virtual display for skymac, puts it at the bottom right corner of the main one, prints its id and keeps it
// until its input closes or its parent is gone. A line with a process id on its input names the app on the display: that one
// is hidden before the display goes, or macOS would put its windows on the person's screen. 0 names none. It is a program of its own, because whoever moves a display keeps a stale
// list of displays afterwards, and because the display goes with its process. On failure it prints "error: why".
//
// CGVirtualDisplay is a part of macOS that Apple does not document. Every class and method is looked up before it is used.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>

@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) NSString *name;
@property unsigned int maxPixelsWide, maxPixelsHigh, vendorID, productID, serialNum;
@property CGSize sizeInMillimeters;
@property(retain) dispatch_queue_t queue;
@end
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(unsigned int)width height:(unsigned int)height refreshRate:(double)rate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property unsigned int hiDPI;
@property(retain) NSArray *modes;
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property(readonly) unsigned int displayID;
@end

// HiddenDisplay.swift knows the display by these.
static const unsigned int vendor = 0x5359, product = 0x4D41;

static int fail(const char *why) {
    printf("error: %s\n", why);
    fflush(stdout);
    return 1;
}

// Nil if this macOS lacks the class or one of its methods.
static Class found(NSString *name, NSArray<NSString *> *methods) {
    Class type = NSClassFromString(name);
    for (NSString *method in methods) {
        if (![type instancesRespondToSelector:NSSelectorFromString(method)]) return nil;
    }
    return type;
}

// The app to hide, and whether its windows show.
static _Atomic pid_t entrusted = 0;

static bool shows(pid_t pid) {
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
    for (NSDictionary *window in windows) {
        if ([window[(id)kCGWindowOwnerPID] intValue] == pid) return true;
    }
    return false;
}

// Not on the main queue: whether the app is active is only known while that runs.
// macOS keeps drawing a sheet of an app that is hidden. The display then stays until the sheet is gone, the app has quit or
// the person turned to it, as it would jump to their screen.
static void leave(void) {
    pid_t pid = entrusted;
    for (int i = 0; pid > 0; i++) {
        @autoreleasepool {
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
            if (!app || app.terminated || app.active || !shows(pid)) break;
            if (i < 50 && i % 10 == 0) [app hide];
        }
        usleep(i < 50 ? 20000 : 250000);
    }
    exit(0);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        int serial = argc > 1 ? atoi(argv[1]) : 1;
        if (serial < 1 || serial > 4) return fail("that is not one of skymac's displays");
        pid_t parent = getppid();
        if (parent == 1) return fail("skymac is gone");
        dispatch_source_t gone = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, parent, DISPATCH_PROC_EXIT, dispatch_get_global_queue(0, 0));
        dispatch_source_set_event_handler(gone, ^{ leave(); });
        dispatch_resume(gone);
        // Also while the display is still being made.
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            char byte;
            pid_t pid = 0;
            while (read(0, &byte, 1) > 0) {
                if (byte >= '0' && byte <= '9') {
                    pid = pid * 10 + (byte - '0');
                } else {
                    entrusted = pid;
                    pid = 0;
                }
            }
            leave();
        });

        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        CGDirectDisplayID online[32];
        uint32_t count = 0;
        if (CGGetOnlineDisplayList(32, online, &count) != kCGErrorSuccess) return fail("the displays could not be listed");
        for (uint32_t i = 0; i < count; i++) {
            if (CGDisplayVendorNumber(online[i]) == vendor && CGDisplayModelNumber(online[i]) == product && CGDisplaySerialNumber(online[i]) == (uint32_t)serial)
                return fail("a hidden display is there already");
        }

        Class Descriptor = found(@"CGVirtualDisplayDescriptor", @[ @"setName:", @"setMaxPixelsWide:", @"setMaxPixelsHigh:", @"setSizeInMillimeters:", @"setVendorID:", @"setProductID:", @"setSerialNum:", @"setQueue:" ]);
        Class Mode = found(@"CGVirtualDisplayMode", @[ @"initWithWidth:height:refreshRate:" ]);
        Class Settings = found(@"CGVirtualDisplaySettings", @[ @"setModes:", @"setHiDPI:" ]);
        Class Display = found(@"CGVirtualDisplay", @[ @"initWithDescriptor:", @"applySettings:", @"displayID" ]);
        if (!Descriptor || !Mode || !Settings || !Display) return fail("this version of macOS does not have what a hidden display needs");

        CGVirtualDisplayDescriptor *descriptor = [Descriptor new];
        descriptor.name = @"skymac hidden";
        descriptor.maxPixelsWide = 1280;
        descriptor.maxPixelsHigh = 800;
        descriptor.sizeInMillimeters = CGSizeMake(338, 211);
        descriptor.vendorID = vendor;
        descriptor.productID = product;
        descriptor.serialNum = serial;
        descriptor.queue = dispatch_get_main_queue();
        CGVirtualDisplay *display = [[Display alloc] initWithDescriptor:descriptor];
        if (!display) return fail("macOS did not make the display");
        CGVirtualDisplaySettings *settings = [Settings new];
        settings.hiDPI = 0;
        settings.modes = @[ [[Mode alloc] initWithWidth:1280 height:800 refreshRate:60] ];
        if (![display applySettings:settings]) return fail("macOS did not take the display's size");

        CGDirectDisplayID main = CGMainDisplayID(), made = display.displayID;
        for (int i = 0; i < 100 && !CGDisplayIsActive(made); i++) usleep(20000);
        if (!CGDisplayIsActive(made) || made == main) return fail("the display did not become active beside the main one");
        CGRect bounds = CGDisplayBounds(main);
        CGDisplayConfigRef change;
        if (CGBeginDisplayConfiguration(&change) != kCGErrorSuccess) return fail("the display could not be placed");
        CGConfigureDisplayOrigin(change, made, (int32_t)CGRectGetMaxX(bounds) + (serial - 1) * 1280, (int32_t)CGRectGetMaxY(bounds));
        // For this program only, so that nothing is kept.
        if (CGCompleteDisplayConfiguration(change, kCGConfigureForAppOnly) != kCGErrorSuccess) return fail("the display could not be placed");

        printf("%u\n", made);
        fflush(stdout);
        [NSRunLoop.mainRunLoop run];
        // Held until the end.
        (void)display;
        (void)gone;
    }
    return 0;
}
