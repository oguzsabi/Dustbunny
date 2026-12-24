// Reads the processor's temperature from the Mac's own controller (the SMC), through IOKit.
//
// TCMb is the controller's combined figure for the processor: the hottest of its core sensors. Reading it instead of
// the single core sensors needs no table of names per chip, and leaves out the stand-in values those give while their
// cores sleep (docs/PHASE-39-ACCURATE-FIGURES.md has the measurements). Only reads: nothing here writes to the SMC.

#import "DustbunnySensors.h"
#include <IOKit/IOKitLib.h>
#include <math.h>
#include <string.h>

typedef struct {
    uint32_t size;
    uint32_t type;
    uint8_t attributes;
} DBKeyInfo;

/// What the controller's one call takes and gives back: 80 bytes, in this order.
typedef struct {
    uint32_t key;
    uint8_t version[8];
    uint8_t limits[16];
    DBKeyInfo info;
    uint8_t result;
    uint8_t status;
    uint8_t command;
    uint32_t index;
    uint8_t bytes[32];
} DBMessage;

_Static_assert(sizeof(DBMessage) == 80, "the controller expects 80 bytes");

enum { kCall = 2, kReadValue = 5, kReadInfo = 9 };
static const uint32_t kCPUTemperature = 'TCMb';
static const uint32_t kFloat = 'flt ';

static BOOL DBCall(io_connect_t connection, DBMessage *in, DBMessage *out) {
    size_t size = sizeof(DBMessage);
    memset(out, 0, size);
    return IOConnectCallStructMethod(connection, kCall, in, sizeof(DBMessage), out, &size) == KERN_SUCCESS
        && size == sizeof(DBMessage) && out->result == 0;
}

double DBReadCPUTemperature(void) {
    static io_connect_t connection = IO_OBJECT_NULL;
    @synchronized ([NSProcessInfo processInfo]) {
        if (connection == IO_OBJECT_NULL) {
            io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
            if (service == IO_OBJECT_NULL) { return NAN; }
            kern_return_t opened = IOServiceOpen(service, mach_task_self(), 0, &connection);
            IOObjectRelease(service);
            if (opened != KERN_SUCCESS) {
                connection = IO_OBJECT_NULL;
                return NAN;
            }
        }
        DBMessage in = {0}, out;
        in.key = kCPUTemperature;
        in.command = kReadInfo;
        if (!DBCall(connection, &in, &out) || out.info.type != kFloat || out.info.size != sizeof(float)) { return NAN; }
        in.info.size = sizeof(float);
        in.command = kReadValue;
        if (!DBCall(connection, &in, &out)) { return NAN; }
        float value;
        memcpy(&value, out.bytes, sizeof(value));
        return value;
    }
}
