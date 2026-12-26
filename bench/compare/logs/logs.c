#include <stdio.h>
#include <stdint.h>
#include <inttypes.h>

int main(void) {
    FILE *f = fopen("requests.csv", "rb");
    if (!f) return 1;
    unsigned char log[65536];
    size_t n = fread(log, 1, sizeof log, f);
    if (ferror(f) || !feof(f)) return 1;
    fclose(f);
    int64_t requests = 0, errors = 0, bytes = 0, field = 0;
    for (size_t i = 0; i < n; i++) {
        unsigned char c = log[i];
        if (c == ',') {
            if (field >= 500) errors++;
            field = 0;
        } else if (c == '\n') {
            requests++;
            bytes += field;
            field = 0;
        } else {
            field = field * 10 + c - '0';
        }
    }
    printf("%" PRId64 "\n%" PRId64 "\n%" PRId64 "\n", requests, errors, bytes);
    return 0;
}
