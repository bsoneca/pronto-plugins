// total <name> <seconds> <limit MiB>: every millisecond, the summed footprint of the processes of this user called <name>.
// Prints the highest sum, the most processes at once, and how long the sum stayed over the limit.
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <time.h>
#include <unistd.h>

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

int main(int argc, char **argv) {
    if (argc != 4) return 2;
    const char *name = argv[1];
    double seconds = atof(argv[2]), limit = atof(argv[3]), t0 = now(), prev = t0, max = 0, over = 0;
    int mib[] = {CTL_KERN, KERN_PROC, KERN_PROC_UID, (int)getuid()}, maxproc, most = 0;
    size_t len = sizeof maxproc;
    sysctlbyname("kern.maxproc", &maxproc, &len, NULL, 0);
    struct kinfo_proc *table = calloc(maxproc, sizeof *table);
    while (now() - t0 < seconds) {
        len = maxproc * sizeof *table;
        sysctl(mib, 4, table, &len, NULL, 0);
        double sum = 0;
        int n = 0;
        for (size_t i = 0; i < len / sizeof *table; i++) {
            struct rusage_info_v2 r;
            if (strcmp(table[i].kp_proc.p_comm, name) || proc_pid_rusage(table[i].kp_proc.p_pid, RUSAGE_INFO_V2, (rusage_info_t *)&r)) continue;
            sum += r.ri_phys_footprint / 1048576.0;
            n++;
        }
        double t = now();
        if (sum > max) max = sum;
        if (n > most) most = n;
        if (sum > limit) over += t - prev;
        prev = t;
        usleep(1000);
    }
    printf("max_total_MiB=%.1f max_procs=%d over_limit_s=%.3f\n", max, most, over);
    return 0;
}
