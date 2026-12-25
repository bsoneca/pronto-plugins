// cue-guard: the memory backstop under the cue budget (machine/guard/README.md). A root daemon that looks every
// INTERVAL_US at the processes of AGENT_UID whose executable is named exactly NAME. When they hold more than LIMIT
// together (physical footprint), it stops the largest, one at a time, until the rest fit: the fewest it takes (all of them
// only when one runaway is all there is), never one that is not a cue of AGENT_UID. Nothing else is counted and nothing else is stopped: not
// the number of processes, not their ancestry, not their environment, not what the budget admitted.
//
// It reads nothing a user can write and runs nothing: its only inputs are the kernel's process table and the
// processes' own sizes, names, working directories and command lines.
//
//   guard            run for ever (launchd)
//   guard --audit    one look, kills nothing, prints what it would stop
//   guard --version  prints the version this binary was built from (the install checks it)
//
// A kill is: measure the victim again (its name, owner and start time must still be the ones the look saw, so a pid
// that was reused is never touched), read its working directory, command line and ancestors (they are gone once it
// is dead; a few tens of microseconds), SIGKILL it, then log one line. No process is ever frozen or signalled
// otherwise, so nothing can be left stopped if the guard dies halfway.
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <libproc.h>
#include <errno.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#ifndef VERSION
#define VERSION "dev"
#endif

// The install reads this string out of the installed file without running it, so a binary it does not know is never executed.
static const char version_tag[] = "cue-guard-version=" VERSION;

#ifdef FIXTURE
// The tests: stand-ins under another name, the caller's own uid, and a GiB is 4 MiB (so a limit of 44 GiB is 176 MiB, and a
// stand-in growing 14 MiB a second is a cue growing 3.5 GiB a second), the look every GUARD_INTERVAL_US.
#ifndef FIXTURE_NAME
#define FIXTURE_NAME "cue-test-6841"   // each test run builds its own (at most 15 characters), so two runs never stop each other's stand-ins
#endif
#define NAME FIXTURE_NAME
// The name a stand-in is looked for by is never the name of a real cue: not empty, not "cue".
_Static_assert(sizeof(NAME) > 1 && !(sizeof(NAME) == 4 && NAME[0] == 'c' && NAME[1] == 'u' && NAME[2] == 'e'), "FIXTURE_NAME must not be empty or cue");
#define GIB (4ULL << 20)
#ifndef AGENT_UID
#define AGENT_UID getuid()
#endif
#else
#define NAME "cue"
#define GIB (1ULL << 30)
#define AGENT_UID 501
#endif
#ifndef LIMIT_GIB
#error "LIMIT_GIB is set by the build, from machine/guard/limits (the one place the limit is written)"
#endif
#define LIMIT (LIMIT_GIB * GIB)
#define INTERVAL_US 50000

typedef struct {
    pid_t pid;
    uint64_t start, bytes;
} Worker;

static int largest(const void *a, const void *b) {
    const Worker *x = a, *y = b;
    return (x->bytes < y->bytes) - (x->bytes > y->bytes);
}

// The worker at pid, measured now: its name, owner and start are read again, so a pid that was reused since the
// table was read is not the one asked for.
static int measure(pid_t pid, Worker *w) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info ||
        strcmp(info.pbi_comm, NAME) || info.pbi_uid != AGENT_UID) return 0;
    struct rusage_info_v2 r;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&r)) return 0;
    *w = (Worker){pid, r.ri_proc_start_abstime, r.ri_phys_footprint};
    return 1;
}

// Appends s to out, escaped so that nothing a process chose can end the line or fake a field.
static size_t quote(char *out, size_t room, const char *s, size_t n) {
    size_t o = 0;
    for (size_t i = 0; i < n && o + 5 < room; i++) {
        unsigned char c = s[i];
        if (c == '"' || c == '\\') { out[o++] = '\\'; out[o++] = c; }
        else if (c < 0x20 || c == 0x7f) o += snprintf(out + o, 5, "\\x%02x", c);
        else out[o++] = c;
    }
    out[o] = 0;
    return o;
}

static char *argbuf;
static size_t argmax;

// The process's command line, its arguments joined by spaces, escaped (empty when it cannot be read).
static void commandline(pid_t pid, char *out, size_t room) {
    int mib[] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t len = argmax;
    out[0] = 0;
    if (sysctl(mib, 3, argbuf, &len, NULL, 0) || len < sizeof(int)) return;
    int argc;
    memcpy(&argc, argbuf, sizeof argc);
    char *p = argbuf + sizeof argc, *end = argbuf + len;
    while (p < end && *p) p++;          // the executable's path
    while (p < end && !*p) p++;         // its padding
    size_t o = 0;
    for (; argc > 0 && p < end; argc--) {
        size_t n = strnlen(p, end - p);
        if (o && o + 1 < room) out[o++] = ' ';
        o += quote(out + o, room - o, p, n);
        p += n + 1;
    }
}

typedef struct {
    char cwd[PROC_PIDPATHINFO_MAXSIZE * 2], cmd[4096], anc[128];
    pid_t ppid;
} Where;

// What a log line says of a worker, read while it still exists. A field it cannot read stays empty.
static void whereis(pid_t pid, Where *at) {
    struct proc_vnodepathinfo v;
    memset(at, 0, sizeof *at);
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, sizeof v) == sizeof v)
        quote(at->cwd, sizeof at->cwd, v.pvi_cdir.vip_path, strnlen(v.pvi_cdir.vip_path, sizeof v.pvi_cdir.vip_path));
    commandline(pid, at->cmd, sizeof at->cmd);
    // Its ancestors (the wrapper that started it is among them), so that wrapper can tell which line is its run's.
    size_t o = 0;
    pid_t p = pid;
    for (int i = 0; i < 16 && p > 1; i++) {
        struct proc_bsdinfo info;
        if (proc_pidinfo(p, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info) break;
        p = info.pbi_ppid;
        if (i == 0) at->ppid = p;
        if (p <= 1 || o + 12 > sizeof at->anc) break;
        o += snprintf(at->anc + o, sizeof at->anc - o, "%s%d", o ? "," : "", p);
    }
}

static void say(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void say(const char *fmt, ...) {
    char line[8192], when[40];
    time_t now = time(NULL);
    struct tm tm;
    localtime_r(&now, &tm);
    strftime(when, sizeof when, "%Y-%m-%dT%H:%M:%S%z", &tm);
    int n = snprintf(line, sizeof line, "%s t=%ld ", when, (long)now);
    va_list ap;
    va_start(ap, fmt);
    n += vsnprintf(line + n, sizeof line - n, fmt, ap);
    va_end(ap);
    if (n >= (int)sizeof line - 1) n = sizeof line - 2;
    line[n++] = '\n';
    (void)!write(STDERR_FILENO, line, n);
}

#ifndef KILL
#define KILL kill      // a test puts a kill that the kernel refuses in its place
#endif

typedef enum { STOPPED, GONE, CHANGED, FAILED } Outcome;

// Stops one victim of a look in which `count` workers held `total` bytes. GONE: it is no longer there (it exited,
// or was killed by someone else); CHANGED: something else holds its pid now, or the same pid is a process that
// started later; FAILED: kill was refused. None of these touches anything, and none is logged as a stop.
static Outcome stop(const Worker *w, int count, uint64_t total) {
    Worker now;
    if (!measure(w->pid, &now)) return kill(w->pid, 0) && errno == ESRCH ? GONE : CHANGED;
    if (now.start != w->start) return CHANGED;
    Where at;
    whereis(w->pid, &at);
    if (KILL(w->pid, SIGKILL)) {
        if (errno == ESRCH) return GONE;
        say("stop-failed pid=%d reason=memory count=%d totalGiB=%.1f limitGiB=%.1f workerGiB=%.1f error=\"%s\" cwd=\"%s\" cmd=\"%s\"",
            w->pid, count, (double)total / GIB, (double)LIMIT / GIB, (double)w->bytes / GIB, strerror(errno), at.cwd, at.cmd);
        return FAILED;
    }
    say("stopped pid=%d reason=memory count=%d totalGiB=%.1f limitGiB=%.1f workerGiB=%.1f ppid=%d anc=%s cwd=\"%s\" cmd=\"%s\"",
        w->pid, count, (double)total / GIB, (double)LIMIT / GIB, (double)w->bytes / GIB, at.ppid, at.anc, at.cwd, at.cmd);
    return STOPPED;
}

// The workers to stop: the largest first, as few as bring the rest under LIMIT. Returns how many (the first ones
// of w, which it sorts).
static int victims(Worker *w, int n, uint64_t total) {
    if (total <= LIMIT) return 0;
    qsort(w, n, sizeof *w, largest);
    int v = 0;
    while (v < n && total > LIMIT) total -= w[v++].bytes;
    return v;
}

static int enforce(Worker *w, int n, uint64_t total, int audit) {
    if (audit) printf("version=%s workers=%d footprintGiB=%.1f limitGiB=%.1f\n", VERSION, n, (double)total / GIB, (double)LIMIT / GIB);
    int v = victims(w, n, total), done = 0;
    for (int i = 0; i < v; i++) {
        if (audit) printf("would-stop pid=%d workerGiB=%.1f\n", w[i].pid, (double)w[i].bytes / GIB);
        else if (stop(&w[i], n, total) == STOPPED) done++;
    }
    return audit ? v : done;
}

// Every worker of AGENT_UID now, with its footprint; returns how many, their total in *total.
static int look(struct kinfo_proc *table, size_t room, Worker *workers, uint64_t *total) {
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_UID, (int)AGENT_UID};
    size_t len = room;
    if (sysctl(mib, 4, table, &len, NULL, 0)) { perror("cue-guard: sysctl"); return -1; }
    int n = 0;
    *total = 0;
    for (size_t i = 0; i < len / sizeof *table; i++) {
        struct extern_proc *p = &table[i].kp_proc;
        if (!strcmp(p->p_comm, NAME) && measure(p->p_pid, &workers[n])) *total += workers[n++].bytes;
    }
    return n;
}

static int setup(struct kinfo_proc **table, size_t *room, Worker **workers) {
    int maxproc, maxarg;
    size_t len = sizeof maxproc;
    if (sysctlbyname("kern.maxproc", &maxproc, &len, NULL, 0)) return 0;
    len = sizeof maxarg;
    if (sysctlbyname("kern.argmax", &maxarg, &len, NULL, 0)) return 0;
    argmax = maxarg;
    *room = maxproc * sizeof **table;
    *table = calloc(maxproc, sizeof **table);
    *workers = calloc(maxproc, sizeof **workers);
    argbuf = malloc(argmax);
    return *table && *workers && argbuf;
}

#ifdef FIXTURE
static volatile sig_atomic_t stopped;
static void stop_looking(int sig) { (void)sig; stopped = 1; }
#endif

int main(int argc, char **argv) {
    int audit = argc == 2 && !strcmp(argv[1], "--audit");
    if (argc == 2 && !strcmp(argv[1], "--version")) { puts(version_tag + sizeof "cue-guard-version="  - 1); return 0; }
    if (argc != 1 && !audit) return 2;
    struct kinfo_proc *table;
    Worker *workers;
    size_t room;
    if (!setup(&table, &room, &workers)) return 1;
    int interval = INTERVAL_US;
#ifdef FIXTURE
    if (getenv("GUARD_INTERVAL_US")) interval = atoi(getenv("GUARD_INTERVAL_US"));
    // The tests ask how long a look takes: SIGTERM prints the mean and the longest.
    uint64_t looks = 0, look_ns = 0, max_ns = 0;
    signal(SIGTERM, stop_looking);
#endif
    if (!audit) say("started version=%s pid=%d limitGiB=%.1f intervalMs=%d", VERSION, getpid(), (double)LIMIT / GIB, interval / 1000);
    do {
#ifdef FIXTURE
        // A test guard ends with its test: when the folder it stands in (GUARD_TEST) is gone, or when the process of the test (GUARD_TEST_PID) is: the test
        // runner exits on INT, and is killed with KILL, before it can remove anything.
        { const char *home = getenv("GUARD_TEST"), *tp = getenv("GUARD_TEST_PID");
          if (home && access(home, F_OK)) return 0;
          if (tp && atoi(tp) > 1 && kill(atoi(tp), 0) && errno == ESRCH) return 0; }
        struct timespec t0, t1;
        clock_gettime(CLOCK_MONOTONIC, &t0);
#endif
        uint64_t total;
        int n = look(table, room, workers, &total);
        if (n < 0) return 1;
#ifdef FIXTURE
        clock_gettime(CLOCK_MONOTONIC, &t1);
        uint64_t ns = (t1.tv_sec - t0.tv_sec) * 1000000000ULL + (t1.tv_nsec - t0.tv_nsec);
        looks++; look_ns += ns;
        if (ns > max_ns) max_ns = ns;
#endif
        enforce(workers, n, total, audit);
        if (!audit) usleep(interval);
#ifdef FIXTURE
        if (stopped) {
            fprintf(stderr, "stats looks=%llu meanlook_us=%llu maxlook_us=%llu\n", (unsigned long long)looks,
                    (unsigned long long)(look_ns / looks / 1000), (unsigned long long)(max_ns / 1000));
            return 0;
        }
#endif
    } while (!audit);
    return 0;
}
