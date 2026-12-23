/*
 * compiler/host/host_elf_runner.c
 * Fallback host launcher for Linux x86_64 ELF64 binaries via Docker linux/amd64.
 */
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef LUMA_DOCKER_IMAGE
#define LUMA_DOCKER_IMAGE "luma-toolchain:amd64"
#endif

static const char *get_docker_image(void) {
    const char *env = getenv("LUMA_DOCKER_IMAGE");
    return (env && env[0] != '\0') ? env : LUMA_DOCKER_IMAGE;
}

#if defined(__APPLE__)
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>
static int get_payload(const uint8_t **data_out, size_t *size_out) {
    unsigned long sz = 0;
    const uint8_t *ptr = getsectiondata(&_mh_execute_header, "__DATA", "__luma_elf", &sz);
    if (!ptr || sz == 0) return -1;
    *data_out = ptr; *size_out = (size_t)sz; return 0;
}
#else
extern const uint8_t luma_elf_start[];
extern const uint8_t luma_elf_end[];
static int get_payload(const uint8_t **data_out, size_t *size_out) {
    uintptr_t s = (uintptr_t)&luma_elf_start[0], e = (uintptr_t)&luma_elf_end[0];
    if (e <= s) return -1;
    *data_out = &luma_elf_start[0]; *size_out = (size_t)(e - s); return 0;
}
#endif

#if !defined(_WIN32)
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static int write_all(int fd, const uint8_t *buf, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0) { if (errno == EINTR) continue; return -1; }
        off += (size_t)n;
    }
    return 0;
}

int main(int argc, char **argv) {
    const uint8_t *elf_data = NULL; size_t elf_size = 0;
    if (get_payload(&elf_data, &elf_size) != 0) { fprintf(stderr, "error: missing embedded Luma ELF payload\n"); return 1; }
    char tmpdir[] = "/tmp/luma-run-XXXXXX";
    if (!mkdtemp(tmpdir)) return 1;
    (void)chmod(tmpdir, 0755);
    char prog_path[PATH_MAX];
    if (snprintf(prog_path, sizeof(prog_path), "%s/prog", tmpdir) >= (int)sizeof(prog_path)) { rmdir(tmpdir); return 1; }
    int fd = open(prog_path, O_WRONLY | O_CREAT | O_EXCL, 0755);
    if (fd < 0 || write_all(fd, elf_data, elf_size) != 0 || close(fd) != 0) { unlink(prog_path); rmdir(tmpdir); return 1; }
    char mount_prog[PATH_MAX + 32]; snprintf(mount_prog, sizeof(mount_prog), "%s:/run/luma:ro", tmpdir);
    char cwd[PATH_MAX], mount_cwd[PATH_MAX * 2 + 4];
    int has_cwd = (getcwd(cwd, sizeof(cwd)) != NULL);
    if (has_cwd) snprintf(mount_cwd, sizeof(mount_cwd), "%s:%s", cwd, cwd);
    char **dargv = (char **)calloc((size_t)argc + 16, sizeof(char *));
    if (!dargv) { unlink(prog_path); rmdir(tmpdir); return 1; }
    size_t i = 0;
    dargv[i++] = (char *)"docker"; dargv[i++] = (char *)"run"; dargv[i++] = (char *)"--rm";
    dargv[i++] = (char *)"--platform"; dargv[i++] = (char *)"linux/amd64";
    dargv[i++] = (char *)"-v"; dargv[i++] = mount_prog;
    if (has_cwd) { dargv[i++] = (char *)"-v"; dargv[i++] = mount_cwd; dargv[i++] = (char *)"-w"; dargv[i++] = cwd; }
    dargv[i++] = (char *)get_docker_image(); dargv[i++] = (char *)"/run/luma/prog";
    for (int a = 1; a < argc; a++) dargv[i++] = argv[a];
    pid_t pid = fork();
    if (pid == 0) { execvp("docker", dargv); _exit(127); }
    int status = 0;
    if (pid > 0) while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    free(dargv); unlink(prog_path); rmdir(tmpdir);
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}
#endif
