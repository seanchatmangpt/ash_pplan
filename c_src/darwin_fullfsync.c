/*
 * darwin_fullfsync.c — Minimal zero-dependency Darwin F_FULLFSYNC helper
 * (0xE308 durability remediation, per R-03).
 *
 * Usage: darwin_fullfsync <absolute_path>
 * Exit codes:
 *   0 — F_FULLFSYNC succeeded and fd closed cleanly
 *   1 — open / F_FULLFSYNC / close failed (errno reported to stderr)
 *   2 — invalid arguments (argc != 2, empty path, or non-absolute path)
 *   3 — UNSUPPORTED_PLATFORM (compiled on non-Apple target)
 */

#include <stdio.h>

#ifdef __APPLE__
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>
#endif

int main(int argc, char *argv[]) {
    if (argc != 2 || argv[1] == NULL || argv[1][0] != '/') {
        fprintf(stderr, "darwin_fullfsync: usage: %s <absolute_path>\n",
                (argc > 0 && argv[0] != NULL) ? argv[0] : "darwin_fullfsync");
        return 2;
    }

#ifdef __APPLE__
    const char *path = argv[1];
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) {
        int err = errno;
        fprintf(stderr, "darwin_fullfsync: open(%s) failed: %s (errno=%d)\n",
                path, strerror(err), err);
        return 1;
    }

    int status = 0;
    if (fcntl(fd, F_FULLFSYNC) != 0) {
        int err = errno;
        fprintf(stderr, "darwin_fullfsync: fcntl(F_FULLFSYNC, %s) failed: %s (errno=%d)\n",
                path, strerror(err), err);
        status = 1;
    }

    if (close(fd) != 0) {
        int err = errno;
        fprintf(stderr, "darwin_fullfsync: close(%s) failed: %s (errno=%d)\n",
                path, strerror(err), err);
        status = 1;
    }

    return status;
#else
    fprintf(stderr, "darwin_fullfsync: UNSUPPORTED_PLATFORM (requires __APPLE__ F_FULLFSYNC)\n");
    return 3;
#endif
}
