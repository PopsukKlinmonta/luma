#ifndef LUMA_TOOLING_H
#define LUMA_TOOLING_H

#include <dirent.h>
#include <sys/wait.h>
#include <sys/time.h>
#include <mach-o/dyld.h>

/* ---------- 1. Parallel 16-Core Test Runner (`luma test [dir|file.lm]`) ---------- */

typedef struct {
    char path[PATH_MAX];
    char out_path[PATH_MAX];
    bool has_expected;
    bool passed;
    double ms;
    char fail_reason[256];
} TestCase;

typedef struct {
    const char *self_exe;
    TestCase   *cases;
} TestRunCtx;

static double now_ms(void) {
    struct timeval tv; gettimeofday(&tv, NULL);
    return (double)tv.tv_sec * 1000.0 + (double)tv.tv_usec / 1000.0;
}

static bool read_all_fd(int fd, char *buf, size_t cap, size_t *out_len) {
    size_t n = 0;
    while (n + 1 < cap) {
        ssize_t r = read(fd, buf + n, cap - 1 - n);
        if (r <= 0) break;
        n += (size_t)r;
    }
    buf[n] = '\0';
    if (out_len) *out_len = n;
    return true;
}

static void test_worker(void *arg, size_t idx) {
    TestRunCtx *ctx = (TestRunCtx *)arg;
    TestCase *tc = &ctx->cases[idx];
    double t0 = now_ms();

    int pfd[2];
    if (pipe(pfd) != 0) { snprintf(tc->fail_reason, sizeof(tc->fail_reason), "pipe failed"); return; }
    pid_t pid = fork();
    if (pid == 0) {
        close(pfd[0]);
        dup2(pfd[1], 1);
        dup2(pfd[1], 2);
        close(pfd[1]);
        execl(ctx->self_exe, ctx->self_exe, "run", tc->path, (char *)NULL);
        _exit(127);
    }
    close(pfd[1]);
    char actual[65536]; size_t alen = 0;
    read_all_fd(pfd[0], actual, sizeof(actual), &alen);
    close(pfd[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    tc->ms = now_ms() - t0;

    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        int rc = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        snprintf(tc->fail_reason, sizeof(tc->fail_reason), "exit status %d", rc);
        tc->passed = false;
        return;
    }
    if (tc->has_expected) {
        int efd = open(tc->out_path, O_RDONLY);
        if (efd >= 0) {
            char expected[65536]; size_t elen = 0;
            read_all_fd(efd, expected, sizeof(expected), &elen);
            close(efd);
            if (alen != elen || memcmp(actual, expected, elen) != 0) {
                snprintf(tc->fail_reason, sizeof(tc->fail_reason), "output mismatch (%zu vs %zu bytes)", alen, elen);
                tc->passed = false;
                return;
            }
        }
    }
    tc->passed = true;
}

static int cmp_testcase(const void *a, const void *b) {
    return strcmp(((const TestCase *)a)->path, ((const TestCase *)b)->path);
}

static int cmd_test(const char *target_path) {
    char self_exe[PATH_MAX]; uint32_t sz = sizeof(self_exe);
    if (_NSGetExecutablePath(self_exe, &sz) != 0) strcpy(self_exe, "./build/luma");

    TestCase *cases = (TestCase *)calloc(512, sizeof(TestCase));
    int ncases = 0;
    if (!cases) return 1;

    struct stat st;
    const char *dir_path = target_path;
    if (!dir_path) {
        if (stat("tests/run", &st) == 0 && S_ISDIR(st.st_mode)) dir_path = "tests/run";
        else if (stat("tests", &st) == 0 && S_ISDIR(st.st_mode)) dir_path = "tests";
        else { fprintf(stderr, "error: no 'tests' directory found\n"); free(cases); return 1; }
    }

    if (stat(dir_path, &st) == 0 && S_ISREG(st.st_mode)) {
        TestCase *tc = &cases[ncases++];
        snprintf(tc->path, sizeof(tc->path), "%s", dir_path);
        size_t pl = strlen(dir_path);
        if (pl > 3 && strcmp(dir_path + pl - 3, ".lm") == 0) {
            snprintf(tc->out_path, sizeof(tc->out_path), "%.*s.out", (int)(pl - 3), dir_path);
            tc->has_expected = (stat(tc->out_path, &st) == 0);
        }
    } else {
        DIR *d = opendir(dir_path);
        if (!d) { fprintf(stderr, "error: cannot open test path '%s'\n", dir_path); free(cases); return 1; }
        struct dirent *de;
        while ((de = readdir(d)) != NULL && ncases < 512) {
            size_t nl = strlen(de->d_name);
            if (nl < 4 || strcmp(de->d_name + nl - 3, ".lm") != 0) continue;
            TestCase *tc = &cases[ncases++];
            snprintf(tc->path, sizeof(tc->path), "%s/%s", dir_path, de->d_name);
            snprintf(tc->out_path, sizeof(tc->out_path), "%s/%.*s.out", dir_path, (int)(nl - 3), de->d_name);
            tc->has_expected = (stat(tc->out_path, &st) == 0);
        }
        closedir(d);
    }
    qsort(cases, (size_t)ncases, sizeof(TestCase), cmp_testcase);

    double t0 = now_ms();
    TestRunCtx ctx = { self_exe, cases };
    if (ncases > 1 && !g_single_core) {
        dispatch_apply_f((size_t)ncases, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), &ctx, test_worker);
    } else {
        for (int i = 0; i < ncases; i++) test_worker(&ctx, (size_t)i);
    }
    double elapsed = now_ms() - t0;

    int passed = 0, failed = 0;
    for (int i = 0; i < ncases; i++) {
        if (cases[i].passed) {
            passed++;
            printf("  [PASS] %-44s (%.1f ms)\n", cases[i].path, cases[i].ms);
        } else {
            failed++;
            printf("  [FAIL] %-44s (%s)\n", cases[i].path, cases[i].fail_reason);
        }
    }
    printf("\ntest result: %s. %d passed; %d failed; finished in %.2f ms (%d CPUs)\n",
           failed == 0 ? "ok" : "FAILED", passed, failed, elapsed, get_cpu_count());
    fflush(stdout);
    free(cases);
    return failed == 0 ? 0 : 1;
}

/* ---------- 2. Native Source Formatter (`luma fmt [--check] <file.lm>`) ---------- */

static int cmd_fmt(const char *path, bool check_only) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) { fprintf(stderr, "error: could not open '%s'\n", path); return 1; }
    struct stat st;
    if (fstat(fd, &st) != 0) { close(fd); return 1; }
    size_t len = (size_t)st.st_size;
    char *src = (char *)malloc(len + 2);
    char *out = (char *)malloc(len * 2 + 4096);
    if (!src || !out) { close(fd); free(src); free(out); return 1; }
    ssize_t rd = read(fd, src, len); close(fd);
    if (rd < 0) { free(src); free(out); return 1; }
    len = (size_t)rd; src[len] = '\0';

    size_t o = 0; int indent = 0; size_t i = 0;
    bool prev_blank = false;
    while (i < len) {
        size_t ls = i;
        while (i < len && src[i] != '\n') i++;
        size_t le = i;
        if (i < len && src[i] == '\n') i++;
        while (ls < le && (src[ls] == ' ' || src[ls] == '\t' || src[ls] == '\r')) ls++;
        while (le > ls && (src[le - 1] == ' ' || src[le - 1] == '\t' || src[le - 1] == '\r')) le--;
        if (ls == le) {
            if (!prev_blank && o > 0) { out[o++] = '\n'; prev_blank = true; }
            continue;
        }
        prev_blank = false;
        /* Count leading closing braces for dedent before emitting line */
        int lead_close = 0;
        for (size_t k = ls; k < le && src[k] == '}'; k++) lead_close++;
        indent -= lead_close;
        if (indent < 0) indent = 0;
        for (int s = 0; s < indent * 4; s++) out[o++] = ' ';
        /* Emit line while tracking braces outside strings and // comments */
        bool in_str = false; int open_b = 0, close_b = 0;
        for (size_t k = ls; k < le; k++) {
            char c = src[k];
            out[o++] = c;
            if (!in_str && c == '/' && k + 1 < le && src[k + 1] == '/') {
                while (++k < le) out[o++] = src[k];
                break;
            }
            if (c == '"' && (k == ls || src[k - 1] != '\\')) in_str = !in_str;
            else if (!in_str) {
                if (c == '{') open_b++;
                else if (c == '}' && (int)(k - ls) >= lead_close) close_b++;
            }
        }
        out[o++] = '\n';
        indent += open_b - close_b;
        if (indent < 0) indent = 0;
    }

    bool changed = (o != len || memcmp(src, out, len) != 0);
    if (check_only) {
        free(src); free(out);
        if (changed) { fprintf(stderr, "Diff in %s\n", path); return 1; }
        printf("Formatted OK: %s\n", path); fflush(stdout);
        return 0;
    }
    if (changed) {
        int wfd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (wfd < 0) { fprintf(stderr, "error: failed to write '%s'\n", path); free(src); free(out); return 1; }
        (void)write(wfd, out, o); close(wfd);
    }
    printf("Formatted %s (%zu bytes)\n", path, o); fflush(stdout);
    free(src); free(out);
    return 0;
}

/* ---------- 3. Native Language Server Protocol (`luma lsp`, JSON-RPC 2.0 stdio) ---------- */

static void lsp_send(const char *json) {
    size_t n = strlen(json);
    char hdr[128];
    int hl = snprintf(hdr, sizeof(hdr), "Content-Length: %zu\r\n\r\n", n);
    (void)write(1, hdr, (size_t)hl);
    (void)write(1, json, n);
}

static bool lsp_extract_str(const char *json, const char *key, char *dst, size_t cap) {
    char pat[128]; snprintf(pat, sizeof(pat), "\"%s\"", key);
    const char *p = strstr(json, pat);
    if (!p) return false;
    p += strlen(pat);
    while (*p == ' ' || *p == ':' || *p == '\t') p++;
    if (*p != '"') return false;
    p++;
    size_t o = 0;
    while (*p && *p != '"' && o + 1 < cap) {
        if (*p == '\\' && p[1]) {
            p++;
            if (*p == 'n') dst[o++] = '\n';
            else if (*p == 'r') dst[o++] = '\r';
            else if (*p == 't') dst[o++] = '\t';
            else dst[o++] = *p;
        } else {
            dst[o++] = *p;
        }
        p++;
    }
    dst[o] = '\0';
    return true;
}

static void lsp_json_escape(const char *src, char *dst, size_t cap) {
    size_t o = 0;
    for (size_t i = 0; src[i] && o + 3 < cap; i++) {
        char c = src[i];
        if (c == '"' || c == '\\') { dst[o++] = '\\'; dst[o++] = c; }
        else if (c == '\n') { dst[o++] = '\\'; dst[o++] = 'n'; }
        else if (c == '\r') {}
        else if (c == '\t') { dst[o++] = '\\'; dst[o++] = 't'; }
        else dst[o++] = c;
    }
    dst[o] = '\0';
}

static void lsp_publish_diags(const char *uri, const char *text) {
    char tmp[128];
    snprintf(tmp, sizeof(tmp), "/tmp/luma_lsp_%d.lm", (int)getpid());
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd >= 0) { (void)write(fd, text, strlen(text)); close(fd); }

    uint32_t e = 0, b = 0;
    bool ok = compile_all(tmp, &e, &b);
    unlink(tmp);

    char out[4096];
    if (ok) {
        snprintf(out, sizeof(out),
                 "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":\"%s\",\"diagnostics\":[]}}",
                 uri);
    } else {
        uint32_t ln = 1, cl = 1;
        const char *c1 = strchr(g_err_msg, ':');
        if (c1 && c1[1] >= '0' && c1[1] <= '9') (void)sscanf(c1 + 1, "%u:%u:", &ln, &cl);
        if (ln > 0) ln--; if (cl > 0) cl--;
        char esc[2048]; lsp_json_escape(g_err_msg, esc, sizeof(esc));
        snprintf(out, sizeof(out),
                 "{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/publishDiagnostics\",\"params\":{\"uri\":\"%s\","
                 "\"diagnostics\":[{\"range\":{\"start\":{\"line\":%u,\"character\":%u},\"end\":{\"line\":%u,\"character\":%u}},"
                 "\"severity\":1,\"source\":\"luma\",\"message\":\"%s\"}]}}",
                 uri, ln, cl, ln, cl + 1, esc);
    }
    lsp_send(out);
}

static int cmd_lsp(void) {
    char *body = (char *)malloc(262144);
    if (!body) return 1;
    for (;;) {
        char hdr[512]; size_t hlen = 0;
        while (hlen + 1 < sizeof(hdr)) {
            char c = 0; ssize_t r = read(0, &c, 1);
            if (r <= 0) { free(body); return 0; }
            hdr[hlen++] = c; hdr[hlen] = '\0';
            if (hlen >= 4 && memcmp(hdr + hlen - 4, "\r\n\r\n", 4) == 0) break;
        }
        const char *cl = strstr(hdr, "Content-Length:");
        if (!cl) continue;
        size_t len = (size_t)strtoul(cl + 15, NULL, 10);
        if (len >= 262140) len = 262140;
        size_t got = 0;
        while (got < len) { ssize_t r = read(0, body + got, len - got); if (r <= 0) break; got += (size_t)r; }
        body[got] = '\0';

        char method[128] = {0};
        (void)lsp_extract_str(body, "method", method, sizeof(method));
        long id = -1;
        const char *idp = strstr(body, "\"id\"");
        if (idp) { idp += 4; while (*idp == ' ' || *idp == ':') idp++; id = strtol(idp, NULL, 10); }

        if (strcmp(method, "initialize") == 0) {
            char resp[512];
            snprintf(resp, sizeof(resp),
                     "{\"jsonrpc\":\"2.0\",\"id\":%ld,\"result\":{\"capabilities\":{\"textDocumentSync\":1,\"hoverProvider\":true},"
                     "\"serverInfo\":{\"name\":\"luma-lsp\",\"version\":\"%s\"}}}", id, LUMA_VER_STR);
            lsp_send(resp);
        } else if (strcmp(method, "textDocument/didOpen") == 0 || strcmp(method, "textDocument/didChange") == 0) {
            char uri[512] = {0}; char *txt = (char *)malloc(131072);
            if (txt) {
                if (lsp_extract_str(body, "uri", uri, sizeof(uri)) && lsp_extract_str(body, "text", txt, 131072))
                    lsp_publish_diags(uri, txt);
                free(txt);
            }
        } else if (strcmp(method, "textDocument/hover") == 0) {
            char resp[512];
            snprintf(resp, sizeof(resp),
                     "{\"jsonrpc\":\"2.0\",\"id\":%ld,\"result\":{\"contents\":{\"kind\":\"markdown\","
                     "\"value\":\"**Luma v%s** — 100%% Native Multi-Target Systems Language (ARM64 + x86_64)\"}}}", id, LUMA_VER_STR);
            lsp_send(resp);
        } else if (strcmp(method, "shutdown") == 0) {
            char resp[128]; snprintf(resp, sizeof(resp), "{\"jsonrpc\":\"2.0\",\"id\":%ld,\"result\":null}", id);
            lsp_send(resp);
        } else if (strcmp(method, "exit") == 0) {
            free(body); return 0;
        }
    }
}

#endif /* LUMA_TOOLING_H */
