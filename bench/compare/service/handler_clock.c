// Run the same quote handlers and fixtures without sockets. Only the loop
// over service calls is timed. Check every result after each batch.
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum { BATCH = 4096, BODY = 256 };
static int64_t catalog[8192 * 2];
static struct {
    uint16_t size;
    uint8_t request[128];
    int64_t expected;
    uint8_t body[BODY];
} cases[BATCH];
static uint8_t output[BATCH][BODY];
static int64_t result[BATCH];

extern int64_t service(const uint8_t *, size_t, const int64_t *, size_t, uint8_t *, size_t);

static void require(int ok, const char *what) {
    if (!ok) {
        fprintf(stderr, "handler clock failed during %s\n", what);
        exit(1);
    }
}

static uint64_t now(void) {
    struct timespec t;
    require(!clock_gettime(CLOCK_MONOTONIC, &t), "monotonic clock");
    return (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
}

// Read the length-prefixed frames produced by run.py on Linux x86-64.
static void read_case(FILE *input, int i) {
    char response[512];
    uint16_t size;
    require(fread(&cases[i].size, 2, 1, input) == 1 && cases[i].size <= sizeof cases[i].request,
            "reading request header");
    require(fread(cases[i].request, cases[i].size, 1, input) == 1, "reading request body");
    require(fread(&size, 2, 1, input) == 1 && size < sizeof response, "reading response header");
    require(fread(response, size, 1, input) == 1, "reading response body");
    response[size] = 0;
    memset(cases[i].body, 0, BODY);
    if (!strncmp(response, "HTTP/1.1 404 ", 13)) {
        cases[i].expected = -404;
        return;
    }
    char *separator = strstr(response, "\r\n\r\n");
    require(separator && !strncmp(response, "HTTP/1.1 200 ", 13), "parsing response status");
    char *body = separator + 4;
    size_t length = (response + size) - body;
    require(length <= BODY, "checking response body size");
    cases[i].expected = length;
    memcpy(cases[i].body, body, length);
}

static uint64_t measure(FILE *input, int count) {
    uint64_t elapsed = 0;
    for (int offset = 0; offset < count; offset += BATCH) {
        int n = count - offset < BATCH ? count - offset : BATCH;
        for (int i = 0; i < n; ++i) read_case(input, i);
        memset(output, 0, sizeof output);
        uint64_t start = now();
        for (int i = 0; i < n; ++i)
            result[i] = service(cases[i].request, cases[i].size, catalog,
                                sizeof catalog / sizeof *catalog, output[i], BODY);
        elapsed += now() - start;
        for (int i = 0; i < n; ++i) {
            if (result[i] != cases[i].expected || memcmp(output[i], cases[i].body, BODY)) {
                fprintf(stderr, "Wrong handler result at request %d\n", offset + i);
                exit(1);
            }
        }
    }
    return elapsed;
}

int main(int argc, char **argv) {
    require(argc == 3, "checking arguments (expected warmup and timed counts)");
    FILE *data = fopen("catalog", "rb");
    require(data != NULL, "opening catalog");
    require(fread(catalog, sizeof catalog, 1, data) == 1, "reading catalog");
    fclose(data);
    FILE *input = fopen("cases", "rb");
    require(input != NULL, "opening cases");
    measure(input, atoi(argv[1]));
    uint64_t elapsed = measure(input, atoi(argv[2]));
    require(elapsed > 0, "measuring elapsed time");
    require(fgetc(input) == EOF && !ferror(input), "checking end of cases");
    fclose(input);
    printf("%" PRIu64 "\n", elapsed);
    return 0;
}
