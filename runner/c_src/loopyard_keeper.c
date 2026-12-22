/*
 * loopyard-keeper: holds one long-lived child (an agent's process, or a
 * terminal's shell) so that it outlives the runner that asked for it.
 *
 *   loopyard-keeper pipes SOCKET LABEL STDERR CWD EXE [ARG...]
 *       EXE with ARGs in CWD, in this program's own environment (the
 *       runner starts it with exactly the child's), stdin and stdout
 *       pipes held here, stderr appended to the file STDERR
 *   loopyard-keeper shell SOCKET LABEL ROWS COLS
 *       the machine user's login shell on a new pseudo-terminal, with a
 *       login's environment, in the home folder
 *   loopyard-keeper version
 *       the protocol version it speaks
 *
 * It answers on standard output, once, "ok KEEPER CHILD" (their pids) or
 * "error TEXT", lets go of the caller and lives on by itself: a session of
 * its own, no terminal, no part of the runner's process group, so the
 * runner stopping, crashing or being restarted by launchd leaves it, and
 * its child, running. LABEL is the runner's own description of the child
 * (hex), handed back unread.
 *
 * One runner at a time talks to it over SOCKET, a Unix socket file the
 * runner keeps in a folder of its own (0700); the file is 0600 and a
 * connection is taken only from a process of this same user (the peer's
 * credentials). A second runner while one is attached is told 'n' and let
 * go. Frames both ways: four bytes of length (big-endian), a kind, a body.
 *
 *   keeper to runner
 *     'h' version:16 mode:8 flags:8 status:32 child:32 base:64 taken:64
 *         cookie_len:16 cookie label        first, on every attach. flags:
 *         1 the child has exited, 2 its output has ended
 *     'o' offset:64 bytes                   output, from where the runner
 *                                           asked ('f'), in order
 *     't' n:64                              (pipes) input lines taken so far
 *     'e' status:32                         the child ended and every byte
 *                                           it wrote has been sent: last
 *     'n' text                              refused (another runner holds it)
 *   runner to keeper
 *     'f' offset:64                         send output from this offset
 *     'r' offset:64 cookie                  bytes before offset are passed on
 *                                           for good; keep cookie for the
 *                                           next runner
 *     'i' n:64 bytes                        (pipes) input line n, written to
 *                                           the child once, in order
 *     'd' bytes                             (shell) typed
 *     'z' rows:16 cols:16                   (shell) the terminal's size
 *     'x'                                   the end was passed on: exit
 *     'q'                                   end the child, everything in its
 *                                           session and below it, and exit
 *
 * Bounds. Output not yet released ('r') is kept, at most 64 MiB for pipes
 * (one line can be 48 MB) and 256 KiB for a shell; past it the child's
 * output is not read, so a child that floods with nobody passing its
 * output on blocks in its write: nothing is dropped. A shell also keeps
 * the last 4 MiB already released, so a viewer that comes back can be
 * given what it missed. Input waiting for the child to read it is at most
 * 16 MiB; past it the runner's frames are not read (the runner waits).
 *
 * No orphans. A small guard process is forked beside the child and holds
 * the other end of a pipe: if this keeper dies, however (kill -9 too), the
 * guard reads the end of that pipe and kills the child, every process in
 * the child's session and every process below it. A keeper that ends
 * normally tells the guard first.
 *
 * Written for macOS and Linux alike (forkpty from <util.h> or <pty.h>
 * with -lutil; processes listed by libproc or /proc).
 */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pwd.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <libproc.h>
#include <util.h>
#else
#include <dirent.h>
#include <pty.h>
#endif

#define VERSION 1
#define PIPES_CAP (64u << 20)
#define SHELL_CAP (256u << 10)
#define SHELL_HISTORY (4u << 20)
#define INPUT_CAP (16u << 20)
#define MAX_FRAME (96u << 20)
#define MAX_COOKIE 1024
#define MAX_LABEL 16384
#define OUT_FRAME 65536
#define READ_SIZE 65536
/* An ended child whose end nobody collects is let go after a day. */
#define UNCOLLECTED_S (24 * 3600)

static int sig_pipe[2] = {-1, -1};

static void on_signal(int sig) {
  int saved = errno;
  unsigned char s = (unsigned char)sig;
  if (write(sig_pipe[1], &s, 1) < 0) { /* full: one is enough */ }
  errno = saved;
}

static void watch(int sig) {
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = on_signal;
  sigemptyset(&sa.sa_mask);
  sa.sa_flags = SA_RESTART;
  sigaction(sig, &sa, NULL);
}

static void nonblock(int fd) { fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK); }
static void cloexec(int fd) { fcntl(fd, F_SETFD, FD_CLOEXEC); }

static void put16(unsigned char *p, unsigned v) { p[0] = v >> 8; p[1] = v; }
static void put32(unsigned char *p, uint32_t v) {
  p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v;
}
static void put64(unsigned char *p, uint64_t v) {
  put32(p, (uint32_t)(v >> 32));
  put32(p + 4, (uint32_t)v);
}
static uint32_t get32(const unsigned char *p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}
static uint64_t get64(const unsigned char *p) { return ((uint64_t)get32(p) << 32) | get32(p + 4); }
static unsigned get16(const unsigned char *p) { return ((unsigned)p[0] << 8) | p[1]; }

static int hexval(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static void sleep_ms(long ms) {
  struct timespec t = {ms / 1000, (ms % 1000) * 1000000L};
  nanosleep(&t, NULL);
}

static int status_code(int status) {
  if (WIFEXITED(status)) return WEXITSTATUS(status);
  if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
  return 1;
}

/* --- processes ---------------------------------------------------------- */

/* Every process: its pid and parent, at most `max`. */
static int all_procs(pid_t *pids, pid_t *parents, int max) {
  int found = 0;
#if defined(__APPLE__)
  int n = proc_listallpids(NULL, 0);
  if (n <= 0) return 0;
  n += 64;
  pid_t *all = calloc((size_t)n, sizeof(pid_t));
  if (!all) return 0;
  n = proc_listallpids(all, n * (int)sizeof(pid_t));
  for (int i = 0; i < n && found < max; i++) {
    struct proc_bsdinfo info;
    if (all[i] <= 1) continue;
    if (proc_pidinfo(all[i], PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) continue;
    pids[found] = all[i];
    parents[found] = (pid_t)info.pbi_ppid;
    found++;
  }
  free(all);
#else
  DIR *d = opendir("/proc");
  if (!d) return 0;
  struct dirent *e;
  while ((e = readdir(d)) && found < max) {
    char *end;
    long pid = strtol(e->d_name, &end, 10);
    if (*end || pid <= 1) continue;
    char path[64], buf[512];
    snprintf(path, sizeof path, "/proc/%ld/stat", pid);
    FILE *f = fopen(path, "r");
    if (!f) continue;
    size_t got = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[got] = 0;
    char *close_paren = strrchr(buf, ')');
    int ppid = 0;
    if (!close_paren || sscanf(close_paren + 2, "%*c %d", &ppid) != 1) continue;
    pids[found] = (pid_t)pid;
    parents[found] = (pid_t)ppid;
    found++;
  }
  closedir(d);
#endif
  return found;
}

#define MAX_PROCS 16384

/* `root`, every process below it, and every process in session `sid`. */
static int family(pid_t root, pid_t sid, pid_t *out, int max) {
  static pid_t pids[MAX_PROCS], parents[MAX_PROCS];
  int n = all_procs(pids, parents, MAX_PROCS);
  int found = 0;
  if (root > 1 && found < max) out[found++] = root;
  /* Below root: a few passes over the table reach every depth. */
  for (int changed = 1; changed;) {
    changed = 0;
    for (int i = 0; i < n && found < max; i++) {
      int in = 0, parent_in = 0;
      for (int j = 0; j < found; j++) {
        if (out[j] == pids[i]) in = 1;
        if (out[j] == parents[i]) parent_in = 1;
      }
      if (!in && (parent_in || (sid > 1 && getsid(pids[i]) == sid))) {
        out[found++] = pids[i];
        changed = 1;
      }
    }
  }
  return found;
}

/* End `root`, its session and everything below it: politely first when
 * `grace_ms` is more than nothing, then for certain. */
static void end_family(pid_t root, pid_t sid, long grace_ms) {
  static pid_t pids[MAX_PROCS];
  int n = family(root, sid, pids, MAX_PROCS);
  if (grace_ms > 0) {
    if (sid > 1) kill(-sid, SIGHUP);
    for (int i = 0; i < n; i++) kill(pids[i], SIGTERM);
    for (int i = 0; i < n; i++) kill(pids[i], SIGHUP);
    for (int i = 0; i < n; i++) kill(pids[i], SIGCONT);
    /* By the clock, not by counting naps: a busy machine stretches them. */
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (;;) {
      clock_gettime(CLOCK_MONOTONIC, &t1);
      long waited = (t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000;
      if (waited >= grace_ms) break;
      sleep_ms(50);
      int left = 0;
      for (int i = 0; i < n; i++) {
        if (kill(pids[i], 0) == 0) left = 1;
      }
      while (waitpid(-1, NULL, WNOHANG) > 0) {}
      if (!left) break;
    }
    /* What it started meanwhile, too. */
    static pid_t more[MAX_PROCS];
    int m = family(root, sid, more, MAX_PROCS);
    for (int i = 0; i < m; i++) kill(more[i], SIGKILL);
  }
  for (int i = 0; i < n; i++) kill(pids[i], SIGKILL);
  if (sid > 1) kill(-sid, SIGKILL);
}

/* --- the guard ---------------------------------------------------------- */

/* Forked beside the child: waits on the pipe the keeper holds. 'd' from
 * the keeper is its normal end; the end of the pipe without it is the
 * keeper gone some other way, and the child goes with it. */
static pid_t start_guard(pid_t child, pid_t sid, int *to_guard) {
  int p[2];
  if (pipe(p) != 0) return -1;
  pid_t g = fork();
  if (g < 0) {
    close(p[0]);
    close(p[1]);
    return -1;
  }
  if (g == 0) {
    signal(SIGTERM, SIG_IGN);
    signal(SIGHUP, SIG_IGN);
    signal(SIGINT, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_DFL);
    long max = sysconf(_SC_OPEN_MAX);
    if (max < 0 || max > 65536) max = 65536;
    for (int fd = 0; fd < max; fd++) {
      if (fd != p[0]) close(fd);
    }
    int null = open("/dev/null", O_RDWR);
    if (null >= 0) {
      dup2(null, 0);
      dup2(null, 1);
      dup2(null, 2);
      if (null > 2) close(null);
    }
    unsigned char c;
    for (;;) {
      ssize_t n = read(p[0], &c, 1);
      if (n < 0 && errno == EINTR) continue;
      if (n == 1 && c == 'd') _exit(0);
      if (n == 1) continue;
      break;
    }
    end_family(child, sid, 0);
    _exit(0);
  }
  close(p[0]);
  cloexec(p[1]);
  *to_guard = p[1];
  return g;
}

/* --- the shell's environment (as loopyard-pty starts one) ---------------- */

static const char *kept_env[] = {"LANG",          "LC_ALL", "LC_CTYPE", "TMPDIR",
                                 "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING", NULL};

static void exec_shell(void) {
  struct passwd *pw = getpwuid(getuid());
  const char *shell = getenv("SHELL");
  const char *home = getenv("HOME");
  if (!shell || shell[0] != '/' || access(shell, X_OK) != 0)
    shell = (pw && pw->pw_shell && pw->pw_shell[0] == '/') ? pw->pw_shell : "/bin/sh";
  if (!home || home[0] != '/') home = (pw && pw->pw_dir) ? pw->pw_dir : "/";
  const char *user = pw ? pw->pw_name : getenv("USER");
  char *shell_c = strdup(shell), *home_c = strdup(home), *user_c = user ? strdup(user) : NULL;

  char *keep[16];
  int k = 0;
  for (int i = 0; kept_env[i]; i++) {
    const char *v = getenv(kept_env[i]);
    if (v) {
      size_t len = strlen(kept_env[i]) + strlen(v) + 2;
      char *kv = malloc(len);
      snprintf(kv, len, "%s=%s", kept_env[i], v);
      keep[k++] = kv;
    }
  }
#if defined(__APPLE__)
  extern char **environ;
  static char *empty[] = {NULL};
  environ = empty;
#else
  clearenv();
#endif
  for (int i = 0; i < k; i++) putenv(keep[i]);
  setenv("HOME", home_c, 1);
  setenv("SHELL", shell_c, 1);
  if (user_c) {
    setenv("USER", user_c, 1);
    setenv("LOGNAME", user_c, 1);
  }
  setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1);
  setenv("TERM", "xterm-256color", 1);
  setenv("COLORTERM", "truecolor", 1);
  if (!getenv("LANG")) setenv("LANG", "en_US.UTF-8", 1);
  if (chdir(home_c) != 0) { if (chdir("/") != 0) { /* nowhere better */ } }

  const char *base = strrchr(shell_c, '/');
  base = base ? base + 1 : shell_c;
  char argv0[256];
  snprintf(argv0, sizeof argv0, "-%s", base);
  char *argv[] = {argv0, NULL};
  execv(shell_c, argv);
  _exit(127);
}

static void default_signals(void) {
  signal(SIGPIPE, SIG_DFL);
  signal(SIGCHLD, SIG_DFL);
  signal(SIGHUP, SIG_DFL);
  signal(SIGTERM, SIG_DFL);
  signal(SIGINT, SIG_DFL);
  signal(SIGQUIT, SIG_DFL);
  sigset_t none;
  sigemptyset(&none);
  sigprocmask(SIG_SETMASK, &none, NULL);
}

/* --- the keeper's state ------------------------------------------------- */

static int shell_mode;
static pid_t child = -1, guard = -1;
static int to_guard = -1;
static int child_in = -1, child_out = -1; /* for a shell both are the master */
static int exited, status, out_eof;
static time_t ended_at;
static const char *sock_path;
static unsigned char label[MAX_LABEL];
static size_t label_len;
static unsigned char cookie[MAX_COOKIE];
static size_t cookie_len;
static uint64_t taken;

/* Output: buf[0] is at offset buf_off; base is the release point; sent the
 * next offset to send. */
static unsigned char *buf;
static size_t buf_len, buf_cap;
static uint64_t buf_off, base, sent;
static int sending;

/* Input waiting for the child. */
static unsigned char *in_q;
static size_t in_len, in_cap;

/* The runner, if one is attached: what waits to be written to it, and the
 * frame being read from it. */
static int conn = -1;
static unsigned char *wq;
static size_t wq_len, wq_cap, wq_at;
static int ended_said;
static unsigned char head[4];
static size_t head_got;
static unsigned char *frame;
static size_t frame_len, frame_got;

static uint64_t out_end(void) { return buf_off + buf_len; }
static size_t cap(void) { return shell_mode ? SHELL_CAP : PIPES_CAP; }

static int grow(unsigned char **p, size_t *have, size_t need) {
  if (need <= *have) return 0;
  size_t n = *have ? *have : 65536;
  while (n < need) n *= 2;
  unsigned char *q = realloc(*p, n);
  if (!q) return -1;
  *p = q;
  *have = n;
  return 0;
}

static void wq_put(char kind, const void *a, size_t alen, const void *b, size_t blen) {
  if (conn < 0) return;
  size_t total = 1 + alen + blen;
  if (grow(&wq, &wq_cap, wq_len + 4 + total) != 0) return;
  put32(wq + wq_len, (uint32_t)total);
  wq[wq_len + 4] = (unsigned char)kind;
  if (alen) memcpy(wq + wq_len + 5, a, alen);
  if (blen) memcpy(wq + wq_len + 5 + alen, b, blen);
  wq_len += 4 + total;
}

static void drop_conn(void) {
  if (conn >= 0) close(conn);
  conn = -1;
  wq_len = wq_at = 0;
  head_got = 0;
  free(frame);
  frame = NULL;
  frame_len = frame_got = 0;
  sending = 0;
  ended_said = 0;
}

/* Bytes before the release point that are no longer kept: all of them for
 * pipes, all but the last few MiB for a shell. */
static void trim(void) {
  uint64_t keep_from = base;
  if (shell_mode) keep_from = base > SHELL_HISTORY ? base - SHELL_HISTORY : 0;
  if (keep_from <= buf_off) return;
  size_t drop = (size_t)(keep_from - buf_off);
  if (drop > buf_len) drop = buf_len;
  /* Moved only once enough is freed, so a stream of small releases does
   * not copy the whole buffer each time. */
  if (drop < buf_len && drop < (1u << 20) && drop * 2 < buf_len) return;
  memmove(buf, buf + drop, buf_len - drop);
  buf_len -= drop;
  buf_off += drop;
  if (sent < buf_off) sent = buf_off;
  if (buf_cap > (8u << 20) && buf_len * 4 < buf_cap) {
    size_t n = buf_len > 65536 ? buf_len * 2 : 65536;
    unsigned char *q = realloc(buf, n);
    if (q) {
      buf = q;
      buf_cap = n;
    }
  }
}

static void say_hello(void) {
  unsigned char h[2 + 1 + 1 + 4 + 4 + 8 + 8 + 2];
  put16(h, VERSION);
  h[2] = shell_mode ? 't' : 'p';
  h[3] = (unsigned char)((exited ? 1 : 0) | (out_eof ? 2 : 0));
  put32(h + 4, (uint32_t)(exited ? status_code(status) : 0));
  put32(h + 8, (uint32_t)child);
  put64(h + 12, base);
  put64(h + 20, taken);
  put16(h + 28, (unsigned)cookie_len);
  unsigned char *body = malloc(cookie_len + label_len + 1);
  if (!body) return;
  memcpy(body, cookie, cookie_len);
  memcpy(body + cookie_len, label, label_len);
  wq_put('h', h, sizeof h, body, cookie_len + label_len);
  free(body);
}

/* Who is at the other end of a connection: their user id, or -1. */
static long peer_uid(int c) {
#if defined(__APPLE__)
  uid_t uid;
  gid_t gid;
  if (getpeereid(c, &uid, &gid) != 0) return -1;
  return (long)uid;
#else
  struct ucred cred;
  socklen_t len = sizeof cred;
  if (getsockopt(c, SOL_SOCKET, SO_PEERCRED, &cred, &len) != 0) return -1;
  return (long)cred.uid;
#endif
}

static void take_conn(int listener) {
  int c = accept(listener, NULL, NULL);
  if (c < 0) return;
  cloexec(c);
  if (peer_uid(c) != (long)getuid()) {
    close(c);
    return;
  }
  if (conn >= 0) {
    /* One runner at a time. */
    unsigned char no[5 + 5];
    put32(no, 6);
    no[4] = 'n';
    memcpy(no + 5, "taken", 5);
    if (write(c, no, sizeof no) < 0) { /* it is let go either way */ }
    close(c);
    return;
  }
  nonblock(c);
  conn = c;
  say_hello();
}

/* The child is gone and everything it wrote has been read. */
static int ended(void) { return exited && out_eof; }

static void finish(int code) {
  /* The guard is told this is an ordinary end. */
  if (to_guard >= 0) {
    if (write(to_guard, "d", 1) < 0) { /* it ends anyway */ }
  }
  if (sock_path) unlink(sock_path);
  exit(code);
}

static void reap(void) {
  int st;
  pid_t p;
  while ((p = waitpid(-1, &st, WNOHANG)) > 0) {
    if (p == child && !exited) {
      exited = 1;
      status = st;
    }
  }
}

/* Let go of the child's end of things first, so that nothing it does on
 * its way out waits for this keeper: a terminal drains what was written
 * to it before its last holder may exit, and a full pipe blocks its
 * writer. A shell's session is hung up by the terminal closing. */
static void let_go_of_child(void) {
  if (child_out >= 0) close(child_out);
  if (child_in >= 0 && child_in != child_out) close(child_in);
  child_in = child_out = -1;
  in_len = 0;
}

static void end_child(void) {
  let_go_of_child();
  if (child > 0) end_family(exited ? -1 : child, child, 2000);
  /* Collected if it goes in time; the keeper ends either way, never
   * waiting on a process the system will not let finish. */
  struct timespec t0, t1;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  for (;;) {
    reap();
    if (exited) break;
    clock_gettime(CLOCK_MONOTONIC, &t1);
    if ((t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000 > 3000) break;
    sleep_ms(50);
  }
  finish(0);
}

static void handle(const unsigned char *f, size_t len) {
  if (len < 1) return;
  const unsigned char *b = f + 1;
  size_t n = len - 1;
  switch (f[0]) {
    case 'f':
      if (n >= 8) {
        uint64_t at = get64(b);
        if (at < buf_off) at = buf_off;
        if (at > out_end()) at = out_end();
        sent = at;
        sending = 1;
      }
      break;
    case 'r':
      if (n >= 8) {
        uint64_t at = get64(b);
        if (at > out_end()) at = out_end();
        if (at > base) base = at;
        if (n - 8 <= MAX_COOKIE) {
          memcpy(cookie, b + 8, n - 8);
          cookie_len = n - 8;
        }
        trim();
      }
      break;
    case 'i':
      if (!shell_mode && n >= 8) {
        uint64_t line = get64(b);
        if (line == taken + 1) {
          if (child_in >= 0 && grow(&in_q, &in_cap, in_len + n - 8) == 0) {
            memcpy(in_q + in_len, b + 8, n - 8);
            in_len += n - 8;
          }
          taken = line;
        }
        unsigned char t[8];
        put64(t, taken);
        wq_put('t', t, 8, NULL, 0);
      }
      break;
    case 'd':
      if (shell_mode && child_in >= 0 && grow(&in_q, &in_cap, in_len + n) == 0) {
        memcpy(in_q + in_len, b, n);
        in_len += n;
      }
      break;
    case 'z':
      if (shell_mode && n >= 4 && child_out >= 0) {
        struct winsize ws;
        memset(&ws, 0, sizeof ws);
        unsigned r = get16(b), c = get16(b + 2);
        ws.ws_row = (unsigned short)(r < 1 ? 1 : r > 1000 ? 1000 : r);
        ws.ws_col = (unsigned short)(c < 1 ? 1 : c > 1000 ? 1000 : c);
        ioctl(child_out, TIOCSWINSZ, &ws);
      }
      break;
    case 'x':
      if (ended() && ended_said) finish(0);
      break;
    case 'q':
      end_child();
      break;
  }
}

/* Read what the runner sent, as far as it goes without waiting. */
static void read_conn(void) {
  for (int rounds = 0; rounds < 64 && conn >= 0; rounds++) {
    if (head_got < 4) {
      ssize_t got = read(conn, head + head_got, 4 - head_got);
      if (got == 0 || (got < 0 && errno != EAGAIN && errno != EINTR)) {
        drop_conn();
        return;
      }
      if (got < 0) return;
      head_got += (size_t)got;
      if (head_got < 4) return;
      frame_len = get32(head);
      if (frame_len > MAX_FRAME) {
        drop_conn();
        return;
      }
      frame = malloc(frame_len ? frame_len : 1);
      if (!frame) {
        drop_conn();
        return;
      }
      frame_got = 0;
    }
    if (frame_got < frame_len) {
      ssize_t got = read(conn, frame + frame_got, frame_len - frame_got);
      if (got == 0 || (got < 0 && errno != EAGAIN && errno != EINTR)) {
        drop_conn();
        return;
      }
      if (got < 0) return;
      frame_got += (size_t)got;
      if (frame_got < frame_len) return;
    }
    unsigned char *f = frame;
    size_t len = frame_len;
    frame = NULL;
    head_got = 0;
    handle(f, len);
    free(f);
    /* Input past its bound waits in the socket. */
    if (in_len >= INPUT_CAP) return;
  }
}

/* What there is to say to the runner: queued frames, then output from
 * `sent`, then the end once all of it is out. */
static void fill_wq(void) {
  if (conn < 0 || wq_at < wq_len) return;
  wq_len = wq_at = 0;
  if (!sending) return;
  if (sent < out_end()) {
    size_t at = (size_t)(sent - buf_off);
    size_t n = buf_len - at;
    if (n > OUT_FRAME) n = OUT_FRAME;
    unsigned char o[8];
    put64(o, sent);
    wq_put('o', o, 8, buf + at, n);
    sent += n;
  } else if (ended() && !ended_said) {
    unsigned char s[4];
    put32(s, (uint32_t)status_code(status));
    wq_put('e', s, 4, NULL, 0);
    ended_said = 1;
  }
}

static void write_conn(void) {
  while (conn >= 0) {
    fill_wq();
    if (wq_at >= wq_len) return;
    ssize_t n = write(conn, wq + wq_at, wq_len - wq_at);
    if (n < 0) {
      if (errno == EINTR) continue;
      if (errno != EAGAIN) drop_conn();
      return;
    }
    wq_at += (size_t)n;
    if (wq_at < wq_len) return;
  }
}

static void read_child(void) {
  if (child_out < 0) return;
  size_t room = cap() - (size_t)(out_end() - base);
  if ((size_t)(out_end() - base) >= cap()) return;
  if (room > READ_SIZE) room = READ_SIZE;
  if (grow(&buf, &buf_cap, buf_len + room) != 0) return;
  ssize_t got = read(child_out, buf + buf_len, room);
  if (got > 0) {
    buf_len += (size_t)got;
  } else if (got == 0 || (errno != EAGAIN && errno != EINTR)) {
    /* EIO on a terminal: the last process holding it is gone. */
    close(child_out);
    if (shell_mode) {
      child_in = -1;
      in_len = 0;
    }
    child_out = -1;
    out_eof = 1;
  }
}

static void write_child(void) {
  if (child_in < 0 || in_len == 0) return;
  ssize_t n = write(child_in, in_q, in_len);
  if (n > 0) {
    memmove(in_q, in_q + n, in_len - (size_t)n);
    in_len -= (size_t)n;
  } else if (n < 0 && errno != EAGAIN && errno != EINTR) {
    /* The child closed its input: what is left is not wanted. */
    in_len = 0;
    if (!shell_mode) {
      close(child_in);
      child_in = -1;
    }
  }
}


/* --- starting ----------------------------------------------------------- */

static int listen_on(const char *path) {
  struct sockaddr_un a;
  memset(&a, 0, sizeof a);
  a.sun_family = AF_UNIX;
  if (strlen(path) >= sizeof a.sun_path) return -2;
  strcpy(a.sun_path, path);

  /* A file there that something answers on is held: never taken over. */
  int probe = socket(AF_UNIX, SOCK_STREAM, 0);
  if (probe >= 0) {
    if (connect(probe, (struct sockaddr *)&a, sizeof a) == 0) {
      close(probe);
      return -3;
    }
    close(probe);
  }
  struct stat st;
  if (lstat(path, &st) == 0) {
    if (!S_ISSOCK(st.st_mode)) return -4;
    unlink(path);
  }
  int s = socket(AF_UNIX, SOCK_STREAM, 0);
  if (s < 0) return -1;
  mode_t old = umask(077);
  int ok = bind(s, (struct sockaddr *)&a, sizeof a);
  umask(old);
  if (ok != 0 || listen(s, 4) != 0) {
    close(s);
    return -1;
  }
  chmod(path, 0600);
  cloexec(s);
  nonblock(s);
  return s;
}

static int unhex(const char *hex) {
  size_t n = strlen(hex);
  if (n % 2 || n / 2 > MAX_LABEL) return -1;
  for (size_t i = 0; i < n / 2; i++) {
    int hi = hexval(hex[2 * i]), lo = hexval(hex[2 * i + 1]);
    if (hi < 0 || lo < 0) return -1;
    label[i] = (unsigned char)(hi * 16 + lo);
  }
  label_len = n / 2;
  return 0;
}

static void close_from(int lowest, int except1, int except2) {
  long max = sysconf(_SC_OPEN_MAX);
  if (max < 0 || max > 65536) max = 65536;
  for (int fd = lowest; fd < max; fd++) {
    if (fd != except1 && fd != except2) close(fd);
  }
}

/* Start the child: 0, or -1 with `why` filled in. */
static int start_child(int argc, char **argv, int rows, int cols, char *why, size_t why_len) {
  int err[2];
  if (pipe(err) != 0) {
    snprintf(why, why_len, "pipe: %s", strerror(errno));
    return -1;
  }
  cloexec(err[0]);
  cloexec(err[1]);

  if (shell_mode) {
    struct winsize ws;
    memset(&ws, 0, sizeof ws);
    ws.ws_row = (unsigned short)rows;
    ws.ws_col = (unsigned short)cols;
    int master;
    child = forkpty(&master, NULL, NULL, &ws);
    if (child < 0) {
      snprintf(why, why_len, "forkpty: %s", strerror(errno));
      return -1;
    }
    if (child == 0) {
      default_signals();
      close_from(3, err[1], -1);
      exec_shell();
    }
    child_in = child_out = master;
    cloexec(master);
    nonblock(master);
  } else {
    const char *stderr_path = argv[0], *cwd = argv[1];
    char **exe_argv = argv + 2;
    (void)argc;
    int in[2], out[2];
    if (pipe(in) != 0 || pipe(out) != 0) {
      snprintf(why, why_len, "pipe: %s", strerror(errno));
      return -1;
    }
    child = fork();
    if (child < 0) {
      snprintf(why, why_len, "fork: %s", strerror(errno));
      return -1;
    }
    if (child == 0) {
      default_signals();
      setsid();
      dup2(in[0], 0);
      dup2(out[1], 1);
      int e = open(stderr_path, O_WRONLY | O_APPEND | O_CREAT, 0600);
      if (e < 0) e = open("/dev/null", O_WRONLY);
      if (e >= 0 && e != 2) {
        dup2(e, 2);
        close(e);
      }
      close_from(3, err[1], -1);
      if (chdir(cwd) != 0) {
        int code = errno;
        if (write(err[1], &code, sizeof code) < 0) { /* the parent sees an end */ }
        _exit(127);
      }
      execvp(exe_argv[0], exe_argv);
      int code = errno;
      if (write(err[1], &code, sizeof code) < 0) { /* the parent sees an end */ }
      _exit(127);
    }
    close(in[0]);
    close(out[1]);
    child_in = in[1];
    child_out = out[0];
    cloexec(child_in);
    cloexec(child_out);
    nonblock(child_in);
    nonblock(child_out);
  }

  close(err[1]);
  int code = 0;
  ssize_t got;
  do {
    got = read(err[0], &code, sizeof code);
  } while (got < 0 && errno == EINTR);
  close(err[0]);
  if (got == (ssize_t)sizeof code) {
    snprintf(why, why_len, "cannot run %s: %s", shell_mode ? "the shell" : argv[2],
             strerror(code));
    waitpid(child, NULL, 0);
    child = -1;
    return -1;
  }
  return 0;
}

static int usage(void) {
  fprintf(stderr,
          "usage: loopyard-keeper pipes SOCKET LABEL STDERR CWD EXE [ARG...]\n"
          "       loopyard-keeper shell SOCKET LABEL ROWS COLS\n"
          "       loopyard-keeper version\n");
  return 64;
}

int main(int argc, char **argv) {
  if (argc == 2 && strcmp(argv[1], "version") == 0) {
    printf("%d\n", VERSION);
    return 0;
  }
  int rows = 24, cols = 80;
  if (argc >= 7 && strcmp(argv[1], "pipes") == 0) {
    shell_mode = 0;
  } else if (argc == 6 && strcmp(argv[1], "shell") == 0) {
    shell_mode = 1;
    rows = atoi(argv[4]);
    cols = atoi(argv[5]);
    if (rows < 1 || rows > 1000) rows = 24;
    if (cols < 1 || cols > 1000) cols = 80;
  } else {
    return usage();
  }
  sock_path = argv[2];
  if (unhex(argv[3]) != 0) {
    printf("error the label is not hex\n");
    return 1;
  }

  /* Answered on stdout once the child runs, by the first process, which
   * then ends: the keeper itself goes on in a session of its own. */
  int ready[2];
  if (pipe(ready) != 0) {
    printf("error pipe: %s\n", strerror(errno));
    return 1;
  }
  fflush(stdout);
  pid_t keeper = fork();
  if (keeper < 0) {
    printf("error fork: %s\n", strerror(errno));
    return 1;
  }
  if (keeper > 0) {
    close(ready[1]);
    char line[512];
    size_t have = 0;
    for (;;) {
      ssize_t n = read(ready[0], line + have, sizeof line - 1 - have);
      if (n < 0 && errno == EINTR) continue;
      if (n <= 0) break;
      have += (size_t)n;
      if (have >= sizeof line - 1) break;
    }
    line[have] = 0;
    if (have == 0) {
      printf("error the keeper ended as it started\n");
      return 1;
    }
    fputs(line, stdout);
    return strncmp(line, "ok ", 3) == 0 ? 0 : 1;
  }

  close(ready[0]);
  sock_path = NULL; /* not ours to remove until it is bound */
  setsid();
  if (chdir("/") != 0) { /* the child is given its own folder */ }
  if (pipe(sig_pipe) != 0) _exit(70);
  nonblock(sig_pipe[0]);
  nonblock(sig_pipe[1]);
  cloexec(sig_pipe[0]);
  cloexec(sig_pipe[1]);
  cloexec(ready[1]);
  signal(SIGPIPE, SIG_IGN);
  signal(SIGHUP, SIG_IGN);
  watch(SIGCHLD);
  watch(SIGTERM);
  watch(SIGINT);

  char why[400];
  int listener = listen_on(argv[2]);
  if (listener < 0) {
    const char *what = listener == -2   ? "the socket's path is too long"
                       : listener == -3 ? "another keeper holds that socket"
                       : listener == -4 ? "something else is at the socket's path"
                                        : strerror(errno);
    dprintf(ready[1], "error %s\n", what);
    _exit(1);
  }
  sock_path = argv[2];

  if (start_child(argc - 4, argv + 4, rows, cols, why, sizeof why) != 0) {
    dprintf(ready[1], "error %s\n", why);
    unlink(sock_path);
    _exit(1);
  }
  guard = start_guard(child, child, &to_guard);
  if (guard < 0) {
    end_family(child, child, 0);
    dprintf(ready[1], "error could not start the guard\n");
    unlink(sock_path);
    _exit(1);
  }

  dprintf(ready[1], "ok %d %d\n", (int)getpid(), (int)child);
  close(ready[1]);
  int null = open("/dev/null", O_RDWR);
  if (null >= 0) {
    dup2(null, 0);
    dup2(null, 1);
    dup2(null, 2);
    if (null > 2) close(null);
  }

  for (;;) {
    struct pollfd fds[5];
    int n = 0;
    int at_sig = n;
    fds[n++] = (struct pollfd){sig_pipe[0], POLLIN, 0};
    int at_listen = n;
    fds[n++] = (struct pollfd){listener, POLLIN, 0};
    int at_conn = -1, at_out = -1, at_in = -1;
    if (conn >= 0) {
      fill_wq();
      short ev = 0;
      if (in_len < INPUT_CAP) ev |= POLLIN;
      if (wq_at < wq_len) ev |= POLLOUT;
      at_conn = n;
      fds[n++] = (struct pollfd){conn, ev, 0};
    }
    if (child_out >= 0 && (size_t)(out_end() - base) < cap()) {
      at_out = n;
      fds[n++] = (struct pollfd){child_out, POLLIN, 0};
    }
    if (child_in >= 0 && in_len > 0) {
      at_in = n;
      fds[n++] = (struct pollfd){child_in, POLLOUT, 0};
    }

    /* A shell that has exited is drained, then its session is ended so
     * that whatever it left holding the terminal lets it go. */
    int timeout = -1;
    if (shell_mode && exited && !out_eof) timeout = 100;
    if (ended() && conn < 0) timeout = 60000;

    int ready_n = poll(fds, (nfds_t)n, timeout);
    if (ready_n < 0) {
      if (errno == EINTR) continue;
      break;
    }

    if (fds[at_sig].revents & POLLIN) {
      unsigned char s[64];
      ssize_t got = read(sig_pipe[0], s, sizeof s);
      for (ssize_t i = 0; i < got; i++) {
        if (s[i] == SIGCHLD) reap();
        else end_child(); /* SIGTERM, SIGINT: the keeper was told to end */
      }
    }
    if (fds[at_listen].revents & POLLIN) take_conn(listener);
    if (at_conn >= 0 && conn >= 0 && (fds[at_conn].revents & (POLLIN | POLLHUP | POLLERR)))
      read_conn();
    if (at_out >= 0 && (fds[at_out].revents & (POLLIN | POLLHUP | POLLERR))) read_child();
    if (at_in >= 0 && child_in >= 0 && (fds[at_in].revents & (POLLOUT | POLLHUP | POLLERR)))
      write_child();
    write_conn();

    if (shell_mode && exited && !out_eof && ready_n == 0 && (size_t)(out_end() - base) < cap()) {
      let_go_of_child();
      end_family(-1, child, 1000);
      out_eof = 1;
    }
    if (ended()) {
      if (!ended_at) ended_at = time(NULL);
      if (conn < 0 && time(NULL) - ended_at > UNCOLLECTED_S) finish(0);
    }
  }
  finish(1);
  return 1;
}
