// Folds or turns the iPhone Duo simulator. Runs inside it: simctl spawn <udid> fold angle 180 | fold turn portrait
// Sends the same event as the hinge slider in Xcode's Device Hub. Apple has no command for this,
// so a new Xcode may break it. The event format was worked out by github.com/artemnovichkov/hinge (MIT).
#import <Foundation/Foundation.h>
#include <mach/mach_time.h>

typedef const void *Ref;
extern Ref IOHIDEventCreateVendorDefinedEvent(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, const uint8_t *, CFIndex, uint32_t);
extern Ref IOHIDEventSystemClientCreateWithType(CFAllocatorRef, int, CFDictionaryRef);
extern void IOHIDEventSystemClientDispatchEvent(Ref, Ref);
extern CFDataRef IOCFSerialize(CFTypeRef, CFOptionFlags);

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 64;
        BOOL angle = !strcmp(argv[1], "angle");
        NSDictionary *payload = @{
            @"provider": @"com.apple.Virtualization.VirtualMachines",
            @"source": angle ? @"hinge-slider-control" : @"orientation-picker-control",
            @"type": angle ? @"range" : @"enum",
            @"value": angle ? (id)@(atof(argv[2])) : (id)@(argv[2]),
        };
        NSData *data = CFBridgingRelease(IOCFSerialize((__bridge CFTypeRef)payload, 1));
        Ref client = IOHIDEventSystemClientCreateWithType(NULL, 4, NULL);
        Ref event = IOHIDEventCreateVendorDefinedEvent(NULL, mach_absolute_time(), 0xFF61, 0x5B, 0, data.bytes, data.length, 0);
        if (!client || !event) return 1;
        IOHIDEventSystemClientDispatchEvent(client, event);
        usleep(50000);
    }
    return 0;
}
