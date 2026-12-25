// A stand-in for a cue: hold <MiB> [<growth MiB per second> <largest MiB>] [ignored arguments].
// Run it under another name than `cue` (the guard's fixture build looks for cue-test-6841). Random bytes, since the
// memory compressor makes uniform ones almost free, and the compiler is told the memory is used, since it would drop the stores.
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

// A stand-in ends with its test: when its parent is gone (adopted by launchd), or the test's own process (GUARD_TEST_PID) is.
static void orphaned(void) {
    const char *tp = getenv("GUARD_TEST_PID");
    if (getppid() == 1 || (tp && atoi(tp) > 1 && kill(atoi(tp), 0) && errno == ESRCH)) _exit(0);
}

int main(int argc, char **argv) {
    size_t mb = argc > 1 ? atol(argv[1]) : 1, most = argc > 3 ? atol(argv[3]) : mb;
    double rate = argc > 2 ? atof(argv[2]) : 0;
    size_t cap = (most > mb ? most : mb) << 20, used = 0, want = mb << 20;
    char *p = malloc(cap + 8);
    unsigned long long x = 88172645463325252ULL;
    struct timespec t0, t;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (;;) {
        if (want > cap) want = cap;
        for (; used + 8 <= want; used += 8) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; *(unsigned long long *)(p + used) = x; }
        __asm__ volatile("" ::"r"(p) : "memory");
        if (rate <= 0 || used >= cap) { (void)!write(1, "r", 1); for (;;) { orphaned(); usleep(200000); } }
        usleep(5000);
        orphaned();
        clock_gettime(CLOCK_MONOTONIC, &t);
        want = (mb << 20) + (size_t)(rate * ((t.tv_sec - t0.tv_sec) + (t.tv_nsec - t0.tv_nsec) / 1e9) * 1048576);
    }
}
