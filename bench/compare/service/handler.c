#include <stdint.h>
#include <string.h>

static size_t decimal(uint8_t *out, size_t at, int64_t n) {
    size_t end = at;
    do {
        out[end++] = '0' + n % 10;
        n /= 10;
    } while (n);
    for (size_t l = at, r = end - 1; l < r; ++l, --r) {
        uint8_t tmp = out[l];
        out[l] = out[r];
        out[r] = tmp;
    }
    return end;
}

int64_t service(const uint8_t *req, size_t size, const int64_t *catalog,
                size_t count, uint8_t *out, size_t capacity) {
    const char *tokens[] = {"GET /v1/quote/", "?qty=",
        " HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\nX-Request-ID: "};
    int64_t fields[3];
    size_t i = 0;
    for (int k = 0; k < 3; ++k) {
        size_t len = strlen(tokens[k]);
        if (i + len > size || memcmp(req + i, tokens[k], len)) return -400;
        i += len;
        size_t start = i;
        int64_t value = 0;
        while (i < size && req[i] >= '0' && req[i] <= '9') {
            if (i - start >= 9) return -400;
            value = value * 10 + req[i++] - '0';
        }
        if (!value) return -400;
        fields[k] = value;
    }
    if (i + 4 != size || memcmp(req + i, "\r\n\r\n", 4) || fields[1] > 99) return -400;
    int64_t sku = fields[0], qty = fields[1];
    size_t index = (sku - 1) * 2;
    if (index + 1 >= count) return -404;
    int64_t price = catalog[index], stock = catalog[index + 1];
    // Six nonnegative integers with at most 19 digits each and fixed JSON keys.
    if (capacity < 256) return -1;
    size_t p = 0;
#define APPEND(s) do { memcpy(out + p, s, sizeof(s) - 1); p += sizeof(s) - 1; } while (0)
    APPEND("{\"request_id\":");
    p = decimal(out, p, fields[2]);
    APPEND(",\"sku\":");
    p = decimal(out, p, sku);
    APPEND(",\"quantity\":");
    p = decimal(out, p, qty);
    APPEND(",\"unit_cents\":");
    p = decimal(out, p, price);
    APPEND(",\"total_cents\":");
    p = decimal(out, p, price * qty);
    APPEND(",\"stock\":");
    p = decimal(out, p, stock);
    APPEND(",\"available\":");
    if (qty <= stock) APPEND("true}\n");
    else APPEND("false}\n");
    return p;
}
