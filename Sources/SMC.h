#include <stdbool.h>
// Reads one 4-byte float key from the AppleSMC (e.g. "PSTR" = whole-system power, "PDTR" = DC input power).
// No root needed. Returns false if the SMC or the key is unavailable.
bool smc_read_float(const char *key, double *out);
