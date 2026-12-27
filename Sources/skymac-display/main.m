// Makes one virtual display for skymac, puts it at the bottom right corner of the main one, prints its id and keeps it
// until its input closes or its parent is gone. It is a program of its own, because whoever moves a display keeps a stale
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
static const unsigned int vendor = 0x5359, product = 0x4D41, serial = 1;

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

int main(void) {
    @autoreleasepool {
        pid_t parent = getppid();
        if (parent == 1) return fail("skymac is gone");
        dispatch_source_t gone = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, parent, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
        dispatch_source_set_event_handler(gone, ^{ exit(0); });
        dispatch_resume(gone);
        // Also while the display is still being made.
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            char byte;
            while (read(0, &byte, 1) > 0) {}
            exit(0);
        });

        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        CGDirectDisplayID online[32];
        uint32_t count = 0;
        if (CGGetOnlineDisplayList(32, online, &count) != kCGErrorSuccess) return fail("the displays could not be listed");
        for (uint32_t i = 0; i < count; i++) {
            if (CGDisplayVendorNumber(online[i]) == vendor && CGDisplayModelNumber(online[i]) == product && CGDisplaySerialNumber(online[i]) == serial)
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
        CGConfigureDisplayOrigin(change, made, (int32_t)CGRectGetMaxX(bounds), (int32_t)CGRectGetMaxY(bounds));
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
