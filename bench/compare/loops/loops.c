#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int64_t nested(int64_t seed) {
    int64_t total = 0;
    for (int64_t row = 0; row < 1024; row++)
        for (int64_t col = 0; col < 1024; col++)
            total += ((row ^ col) * (row + seed) + col) & 65535;
    return total;
}

static int64_t math_case(int64_t seed) {
    int64_t total = 0;
    for (int64_t i = 1; i <= 100000; i++) {
        int64_t a = i + seed, b = i * 3 + 7;
        while (b) {
            int64_t r = a % b;
            a = b;
            b = r;
        }
        total += a;
    }
    return total;
}

static inline int64_t fold(const unsigned char *text, size_t len, int64_t value, int reverse) {
    for (int pass = 0; pass < 32; pass++) {
        for (size_t i = 0; i < len; i++) {
            int64_t c = text[i];
            if (reverse ? (c <= 90 && c >= 65) : (c >= 65 && c <= 90)) c += 32;
            value = (value * 31 + c) & 16777215;
        }
    }
    return value;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: loops <op> <seed>\n");
        return 1;
    }
    const char *op = argv[1];
    if (strcmp(op, "nested") && strcmp(op, "math") &&
        strcmp(op, "forward") && strcmp(op, "reverse")) {
        fprintf(stderr, "unknown case: %s\n", op);
        return 1;
    }
    errno = 0;
    char *end = NULL;
    long long parsed = strtoll(argv[2], &end, 10);
    if (argv[2][0] == '\0' || argv[2][0] < '0' || argv[2][0] > '9' ||
        *end != '\0' || errno == ERANGE || parsed < 0 || parsed > 65535) {
        fprintf(stderr, "invalid seed: %s\n", argv[2]);
        return 1;
    }
    int64_t seed = (int64_t)parsed, result;
    unsigned char text[65536];
    FILE *file = fopen("input", "rb");
    if (!file) {
        fprintf(stderr, "cannot open input\n");
        return 1;
    }
    size_t len = fread(text, 1, sizeof text, file);
    if (!feof(file) || ferror(file) || fclose(file)) {
        fprintf(stderr, "cannot read input\n");
        return 1;
    }
    puts("ready");
    fflush(stdout);
    char line[4];
    if (!fgets(line, sizeof line, stdin) || strcmp(line, "go\n")) {
        fprintf(stderr, "expected go on stdin\n");
        return 1;
    }
    if (!strcmp(op, "nested")) result = nested(seed);
    else if (!strcmp(op, "math")) result = math_case(seed);
    else if (!strcmp(op, "forward")) result = fold(text, len, seed, 0);
    else result = fold(text, len, seed, 1);
    printf("%" PRId64 "\n", result);
    return 0;
}
