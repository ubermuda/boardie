// The admin page shows the local calendar date and the disk space available to it.
#include <time.h>
#include <errno.h>
#include <signal.h>
#include <locale.h>
#ifdef __APPLE__
#include <sys/mount.h>
#else
#include <sys/statvfs.h>
#endif

int admin_disk(const char *path, long long *used, long long *free_bytes) {
#ifdef __APPLE__
    struct statfs s;
    if (statfs(path, &s) != 0) return errno == ENOENT ? 0 : -1;
    long long block = s.f_bsize;
#else
    struct statvfs s;
    if (statvfs(path, &s) != 0) return errno == ENOENT ? 0 : -1;
    long long block = s.f_frsize;
#endif
    *used = (s.f_blocks - s.f_bfree) * block;
    *free_bytes = s.f_bavail * block;
    return 1;
}

void admin_day(long long when, int offset, int *date) {
    time_t t = when;
    struct tm v = {0};
    localtime_r(&t, &v);
    if (offset) {
        v.tm_mday += offset;
        v.tm_isdst = -1;
        mktime(&v);
    }
    date[0] = v.tm_year + 1900;
    date[1] = v.tm_mon;
    date[2] = v.tm_mday;
}

static sigset_t signals;

int admin_start(void) {
    if (!setlocale(LC_CTYPE, "C.UTF-8") && !setlocale(LC_CTYPE, "UTF-8")) return -1;
    sigemptyset(&signals);
    sigaddset(&signals, SIGINT);
    sigaddset(&signals, SIGTERM);
    return sigprocmask(SIG_BLOCK, &signals, 0);
}

void admin_wait(void) {
    int signal;
    sigwait(&signals, &signal);
}
