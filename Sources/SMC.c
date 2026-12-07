#include "SMC.h"
#include <IOKit/IOKitLib.h>
#include <stdint.h>
#include <string.h>

typedef struct { char major, minor, build, reserved; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpu, gpu, mem; } SMCPLimit;
typedef struct { uint32_t size, type; char attr; } SMCKeyInfo;
typedef struct {
    uint32_t key; SMCVers vers; SMCPLimit pl; SMCKeyInfo ki;
    char result, status, data8; uint32_t data32; unsigned char bytes[32];
} SMCKeyData;

static io_connect_t conn = 0;
static bool tried = false;

static uint32_t fourcc(const char *s) { return ((uint32_t)s[0] << 24) | ((uint32_t)s[1] << 16) | ((uint32_t)s[2] << 8) | (uint32_t)s[3]; }

static bool call(SMCKeyData *in, SMCKeyData *out) {
    size_t n = sizeof(SMCKeyData);
    return IOConnectCallStructMethod(conn, 2, in, sizeof(SMCKeyData), out, &n) == KERN_SUCCESS && out->result == 0;
}

bool smc_read_float(const char *key, double *outv) {
    if (!tried) {
        tried = true;
        io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (s) { if (IOServiceOpen(s, mach_task_self(), 0, &conn) != KERN_SUCCESS) conn = 0; IOObjectRelease(s); }
    }
    if (!conn || strlen(key) != 4) return false;
    SMCKeyData in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.key = fourcc(key); in.data8 = 9;                       // read key info
    if (!call(&in, &out) || out.ki.size != 4 || out.ki.type != fourcc("flt ")) return false;
    uint32_t size = out.ki.size;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.key = fourcc(key); in.ki.size = size; in.data8 = 5;    // read bytes
    if (!call(&in, &out)) return false;
    float f; memcpy(&f, out.bytes, 4);
    *outv = (double)f;
    return true;
}
