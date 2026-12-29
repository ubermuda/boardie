/* What is known about a file, asked in a way that every Linux understands. Zig's own library only does
 * it in a way that came with Linux 4.11. */
#define _GNU_SOURCE
#include <fcntl.h>
#include <sys/stat.h>

struct about {
    unsigned long long size, inode, links;
    long long changed, changed_ns;
    unsigned mode;
};

int boardie_stat(int folder, const char *path, int flags, struct about *to) {
    struct stat s;
    if (fstatat(folder, path, &s, flags) != 0) return -1;
    *to = (struct about){.size = s.st_size, .inode = s.st_ino, .links = s.st_nlink, .changed = s.st_mtim.tv_sec, .changed_ns = s.st_mtim.tv_nsec, .mode = s.st_mode};
    return 0;
}
