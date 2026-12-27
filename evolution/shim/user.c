// PostgreSQL asks who runs it. macOS answers through launchd, which a patch
// cannot reach, so this answers for the account itself and for nobody else.
#include <pwd.h>
#include <unistd.h>
static struct passwd *me(uid_t uid) {
  static struct passwd pw = { .pw_name = "_pronto_evolution", .pw_passwd = "*", .pw_class = "", .pw_gecos = "", .pw_dir = "/var/empty", .pw_shell = "/usr/bin/false" };
  if (uid != getuid()) return 0;
  pw.pw_uid = uid;
  pw.pw_gid = getgid();
  return &pw;
}
static int me_r(uid_t uid, struct passwd *out, char *buf, size_t size, struct passwd **result) {
  (void)buf;
  (void)size;
  struct passwd *pw = me(uid);
  if (pw) *out = *pw;
  *result = pw ? out : 0;
  return 0;
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *with, *what; } interpose[] = {
  { me, getpwuid }, { me_r, getpwuid_r },
};
