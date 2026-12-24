// Reads temperature sensors through the IOHID event system.
//
// Based on freedomtan/sensors (https://github.com/freedomtan/sensors, commit 595f675),
// BSD 3-Clause License, Copyright (c) 2016-2018, "freedom" Koan-Sin Tan.
// The full license text is in ThirdParty/freedomtan-sensors-LICENSE.txt.
// Changes: reduced to temperature reading only, client cached, memory released, the hottest kept of sensors that share a name.

#import "DustbunnySensors.h"
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>

// Declarations from IOKit's open-source headers (not in the public SDK).
typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef double IOHIDFloat;

IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef, int64_t, int32_t, int64_t);
CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef property);
IOHIDFloat IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

#define IOHIDEventFieldBase(type) (type << 16)
#define kIOHIDEventTypeTemperature 15

// Apple vendor page, temperature sensor usage.
static const int kPage = 0xff00;
static const int kUsage = 5;

NSDictionary<NSString *, NSNumber *> *DBReadTemperatures(void) {
    static IOHIDEventSystemClientRef client = NULL;
    @synchronized ([NSProcessInfo processInfo]) {
        if (!client) {
            client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
            if (!client) { return @{}; }
            NSDictionary *match = @{@"PrimaryUsagePage": @(kPage), @"PrimaryUsage": @(kUsage)};
            IOHIDEventSystemClientSetMatching(client, (__bridge CFDictionaryRef)match);
        }
        CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
        if (!services) { return @{}; }
        NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
        for (CFIndex i = 0; i < CFArrayGetCount(services); i++) {
            IOHIDServiceClientRef sc = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
            NSString *name = CFBridgingRelease(IOHIDServiceClientCopyProperty(sc, CFSTR("Product")));
            IOHIDEventRef event = IOHIDServiceClientCopyEvent(sc, kIOHIDEventTypeTemperature, 0, 0);
            if (!event) { continue; }
            double value = IOHIDEventGetFloatValue(event, IOHIDEventFieldBase(kIOHIDEventTypeTemperature));
            CFRelease(event);
            if (name && value > 0 && value < 150 && value > out[name].doubleValue) { out[name] = @(value); }
        }
        CFRelease(services);
        return out;
    }
}
