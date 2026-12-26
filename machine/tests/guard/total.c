// total <name> <seconds> <limit MiB> <MiB per GiB> [<ceiling MiB>]: every millisecond, the summed footprint of the processes of this user called <name>.
// Prints the highest sum seen (what the guard sees), the highest sum with the memory of killed processes still counted
// until the kernel has freed it (what the Mac holds), the most processes at once, how long the sum stayed over the limit and, with a
// ceiling, how long what the Mac holds stayed over that.
//
// A killed process leaves the process table in 1 to 3 ms and its memory is freed afterwards, at about 16 ms a GiB (measured: 2 GiB in 33 ms, 12 GiB in
// 136 ms). The sampler counts a process that vanished as still holding what it held at the last look, draining at that rate; <MiB per GiB> is the
// fixture's scale, so the drain time is that of the real GiB the stand-in stands for.
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

#define SECONDS_PER_GIB 0.016
#define MAXP 4096

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

typedef struct { int pid; double mib; } Seen;
typedef struct { int pid; double at, mib; } Gone;

int main(int argc, char **argv) {
    if (argc != 5 && argc != 6) return 2;
    const char *name = argv[1];
    double seconds = atof(argv[2]), limit = atof(argv[3]), scale = atof(argv[4]), ceiling = argc == 6 ? atof(argv[5]) : 0, above = 0;
    double t0 = now(), prev = t0, max = 0, maxreal = 0, maxflight = 0, flight_s = 0, over = 0, drain = scale / SECONDS_PER_GIB; // MiB freed a second
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_UID, (int)getuid()}, maxproc, most = 0;
    size_t len = sizeof maxproc;
    sysctlbyname("kern.maxproc", &maxproc, &len, NULL, 0);
    struct kinfo_proc *table = calloc(maxproc, sizeof *table);
    static Seen before[MAXP], after[MAXP];
    static Gone gone[MAXP];
    int nbefore = 0, ngone = 0;
    while (now() - t0 < seconds) {
        len = maxproc * sizeof *table;
        sysctl(mib, 4, table, &len, NULL, 0);
        double sum = 0;
        int n = 0;
        for (size_t i = 0; i < len / sizeof *table && n < MAXP; i++) {
            struct rusage_info_v2 r;
            struct proc_bsdinfo info;
            // As the guard reads a process (measure() in guard.c): a process that is dying, a zombie that the table still lists with no memory, is not there.
            if (strcmp(table[i].kp_proc.p_comm, name) ||
                proc_pidinfo(table[i].kp_proc.p_pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info || info.pbi_status == SZOMB ||
                proc_pid_rusage(table[i].kp_proc.p_pid, RUSAGE_INFO_V2, (rusage_info_t *)&r)) continue;
            after[n].pid = table[i].kp_proc.p_pid;
            after[n].mib = r.ri_phys_footprint / 1048576.0;
            sum += after[n].mib;
            n++;
        }
        double t = now(), inflight = 0;
        for (int i = 0; i < nbefore; i++) {
            int found = 0;
            for (int j = 0; j < n && !found; j++) found = after[j].pid == before[i].pid;
            if (!found && ngone < MAXP) gone[ngone++] = (Gone){before[i].pid, t, before[i].mib};
        }
        // One that only failed to be read this once is not gone: it is back in this table, and its record is dropped.
        for (int i = 0; i < ngone; i++)
            for (int j = 0; j < n; j++)
                if (after[j].pid == gone[i].pid) { gone[i--] = gone[--ngone]; break; }
        for (int i = 0; i < ngone; i++) {
            double left = gone[i].mib - (t - gone[i].at) * drain;
            if (left > 0) inflight += left;
        }
        memcpy(before, after, n * sizeof *after);
        nbefore = n;
        if (sum > max) max = sum;
        if (sum + inflight > maxreal) maxreal = sum + inflight;
        if (inflight > maxflight) maxflight = inflight;
        if (inflight > 0) flight_s += t - prev;
        if (n > most) most = n;
        if (sum > limit) over += t - prev;
        if (ceiling > 0 && sum + inflight > ceiling) above += t - prev;
        prev = t;
        usleep(1000);
    }
    printf("max_total_MiB=%.1f max_real_MiB=%.1f max_inflight_MiB=%.1f inflight_s=%.3f max_procs=%d over_limit_s=%.3f over_ceiling_s=%.3f\n", max, maxreal, maxflight, flight_s, most, over, above);
    return 0;
}
