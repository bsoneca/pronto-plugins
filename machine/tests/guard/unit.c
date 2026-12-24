// What the guard decides, and what it does to a process it should not touch, without the daemon: guard.c's own
// functions, called. Built as cue-test-6841 so the guard's fixture build measures this process and its forks as workers.
#include <unistd.h>
static uid_t agent_uid;               // the user the guard looks at; a case changes it to see that another user's process is not touched
#define AGENT_UID (agent_uid)
#include <errno.h>
#include <signal.h>
static int deny_kill;                 // a case makes the kernel refuse the SIGKILL
static int test_kill(pid_t p, int sig) {
    if (deny_kill && sig == SIGKILL) { errno = EPERM; return -1; }
    return kill(p, sig);
}
#define KILL test_kill
#define main guard_main
#include "../../guard/guard.c"
#undef main
#include <sys/wait.h>

static int fails;
#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); fails++; } } while (0)

static pid_t child(void) {
    pid_t p = fork();
    if (!p) { pause(); _exit(0); }
    usleep(50000);
    return p;
}
static int alive(pid_t p) { return kill(p, 0) == 0; }

int main(void) {
    struct kinfo_proc *table;
    Worker *workers;
    size_t room;
    CHECK(setup(&table, &room, &workers));
    agent_uid = getuid();

    // Which workers are stopped: the largest first, as few as bring the rest to the limit, never all of them.
    // Sizes are fractions of the limit, so the cases hold for any limit.
    const uint64_t L = LIMIT;
    { Worker w[] = {{1, 0, L * 3 / 10}, {2, 0, L * 6 / 10}, {3, 0, L / 10}, {4, 0, L / 20}};
      CHECK(victims(w, 4, L * 1050 / 1000) == 1 && w[0].pid == 2); }          // 1.05 of the limit: the largest alone is enough
    { Worker w[] = {{1, 0, L / 2}, {2, 0, L / 2}, {3, 0, 0}};
      CHECK(victims(w, 3, L) == 0); }                                         // exactly at the limit: nothing
    { Worker w[] = {{1, 0, L / 2}, {2, 0, L / 2}, {3, 0, L / 50}};
      CHECK(victims(w, 3, L + L / 50) == 1 && w[0].bytes == L / 2); }         // a little over: one of the big, not the small
    { Worker w[10]; for (int i = 0; i < 10; i++) w[i] = (Worker){i + 1, 0, L * 12 / 100};
      CHECK(victims(w, 10, L * 12 / 10) == 2); }                              // ten of 0.12 of the limit: two stopped, not every cue
    { Worker w[] = {{1, 0, L * 2}};
      CHECK(victims(w, 1, L * 2) == 1); }                                     // a lone runaway
    { Worker w[] = {{1, 0, L * 2}, {2, 0, L / 20}};
      CHECK(victims(w, 2, L * 2 + L / 20) == 1 && w[0].pid == 1); }           // a small one beside a runaway is not a victim

    // A pid whose start time is not the one the look saw (a reused pid) is not touched.
    { pid_t c = child();
      Worker w;
      CHECK(measure(c, &w));
      Worker other = w;
      other.start += 1;
      CHECK(stop(&other, 3, L + GIB) == CHANGED);
      CHECK(alive(c));
      CHECK(stop(&w, 3, L + GIB) == STOPPED);          // the same worker, the right start: it is stopped
      int st;
      CHECK(waitpid(c, &st, 0) == c && WIFSIGNALED(st) && WTERMSIG(st) == SIGKILL);
      CHECK(stop(&w, 3, L + GIB) == GONE); }            // and when it is gone, nothing else is hit in its place

    // The same pid, measured as a cue, then another program run in it (exec keeps the pid and the start time): only the name tells.
    { int go[2];
      CHECK(pipe(go) == 0);
      pid_t c = fork();
      if (!c) { char b; (void)!read(go[0], &b, 1); execl("/bin/sleep", "sleep", "30", (char *)NULL); _exit(127); }
      usleep(50000);
      Worker w;
      CHECK(measure(c, &w));
      (void)!write(go[1], "x", 1);
      Worker again;
      for (int i = 0; i < 100 && measure(c, &again); i++) usleep(20000);
      CHECK(!measure(c, &again));                         // it is not a cue now
      CHECK(stop(&w, 2, L + GIB) == CHANGED);
      CHECK(alive(c));
      kill(c, SIGKILL); waitpid(c, NULL, 0); }

    // A cue of another user is not looked at, whatever its size: the guard's user is not this process's.
    { pid_t c = child();
      Worker w;
      CHECK(measure(c, &w));
      agent_uid = getuid() + 1;
      Worker other;
      CHECK(!measure(c, &other));
      CHECK(stop(&w, 2, L + GIB) != STOPPED);
      CHECK(alive(c));
      agent_uid = getuid();
      kill(c, SIGKILL); waitpid(c, NULL, 0); }

    // A pid that is another program now (not a cue at all) is not touched, whatever its size says.
    { pid_t c = fork();
      if (!c) { execl("/bin/sleep", "sleep", "30", (char *)NULL); _exit(127); }
      usleep(100000);
      Worker w = {c, 0, L * 2};
      CHECK(stop(&w, 2, L * 2) == CHANGED);
      CHECK(alive(c));
      kill(c, SIGKILL); waitpid(c, NULL, 0); }

    // A process that exits while it is being looked at or read: nothing is stopped, nothing crashes, the line has empty fields.
    { pid_t c = fork();
      if (!c) _exit(0);
      usleep(100000);                                    // exited, not yet reaped: a zombie
      Worker w = {c, 0, L * 2};
      CHECK(stop(&w, 2, L * 2) != STOPPED);
      Where at;
      whereis(c, &at);
      CHECK(at.cwd[0] == 0 && at.cmd[0] == 0);
      waitpid(c, NULL, 0);
      whereis(c, &at);                                   // and gone
      CHECK(at.cwd[0] == 0 && at.cmd[0] == 0 && at.anc[0] == 0);
      CHECK(stop(&w, 2, L * 2) == GONE); }

    // A kill the kernel refuses is not a stop: the process is left alone, and the refusal is in the log.
    { pid_t c = child();
      Worker w;
      CHECK(measure(c, &w));
      char name[] = "/tmp/guard-unit-log.XXXXXX";
      int fd = mkstemp(name), saved = dup(STDERR_FILENO);
      dup2(fd, STDERR_FILENO);
      deny_kill = 1;
      Outcome o = stop(&w, 2, L + GIB);
      deny_kill = 0;
      dup2(saved, STDERR_FILENO);
      char line[2048] = {0};
      lseek(fd, 0, SEEK_SET);
      (void)!read(fd, line, sizeof line - 1);
      close(fd); close(saved); unlink(name);
      CHECK(o == FAILED);
      CHECK(alive(c));
      char want[64];
      snprintf(want, sizeof want, " stop-failed pid=%d reason=memory ", c);
      CHECK(strstr(line, want) != NULL && strstr(line, "error=\"Operation not permitted\"") != NULL);
      CHECK(strstr(line, " stopped pid=") == NULL);
      kill(c, SIGKILL); waitpid(c, NULL, 0); }

    // The line is one line, whatever the command line holds.
    { char out[256];
      quote(out, sizeof out, "a\"b\\c\nd\re\x01", 10);
      CHECK(strcmp(out, "a\\\"b\\\\c\\x0ad\\x0de\\x01") == 0); }

    puts(fails ? "FAILED" : "ok");
    return fails != 0;
}
