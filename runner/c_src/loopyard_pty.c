/*
 * loopyard-pty: a terminal for the runner, which Erlang cannot make.
 *
 *   loopyard-pty shell ROWS COLS   the machine user's login shell on a new
 *                                  pseudo-terminal, its bytes to and from
 *                                  the runner
 *   loopyard-pty tty               the person's own terminal in raw mode,
 *                                  for `loopyard shell`: its keys and size
 *                                  to the program, the shell's bytes back
 *                                  onto it. /dev/tty, or (Erlang starts a
 *                                  port's program in a session of its own,
 *                                  with none) the terminal of the nearest
 *                                  ancestor that has one
 *
 * Both talk to the Erlang program on stdin and stdout in frames: four
 * bytes of length (big-endian), then a kind and what goes with it, as an
 * Erlang port opened with {packet, 4} reads and writes them.
 *
 *   'd' bytes            bytes: typed in, or written out
 *   'r' rows:16 cols:16  the terminal's size
 *   'a' n:32             (shell) the program has passed on n more bytes
 *                        of output: room for that many more
 *   'q'                  (tty) done: put the terminal back as it was and exit
 *
 * A shell ends when its program closes stdin (the person left, the link
 * dropped, the runner stopped) or when the shell exits. Either way every
 * process left in the shell's session is sent SIGHUP, then SIGKILL a
 * moment later if it is still there, so nothing it started is left
 * running: the shell is a session leader (forkpty), and a pipeline it
 * puts in the background is in another process group but the same
 * session. Something started with a session of its own (tmux, a daemon)
 * is meant to outlive it, as after ssh. The helper exits with the shell's
 * status (128 + the signal when a signal ended it).
 *
 * Written for macOS and Linux alike: forkpty is <util.h> on macOS and
 * <pty.h> (-lutil) on Linux; the session is found by proc_listallpids on
 * macOS and /proc on Linux.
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
#include <sys/types.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include <sys/stat.h>
#if defined(__APPLE__)
#include <libproc.h>
#include <sys/sysctl.h>
#include <util.h>
#else
#include <dirent.h>
#include <pty.h>
#endif

#define MAX_FRAME (1 << 20)
#define READ_SIZE 16384
/* Output not yet passed on that the helper may have out at once. */
#define WINDOW (256 * 1024)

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

static int write_all(int fd, const void *buf, size_t len) {
  const char *p = buf;
  while (len > 0) {
    ssize_t n = write(fd, p, len);
    if (n < 0) {
      if (errno == EINTR) continue;
      if (errno == EAGAIN) {
        struct pollfd w = {fd, POLLOUT, 0};
        poll(&w, 1, 1000);
        continue;
      }
      return -1;
    }
    p += n;
    len -= (size_t)n;
  }
  return 0;
}

static int read_all(int fd, void *buf, size_t len) {
  char *p = buf;
  while (len > 0) {
    ssize_t n = read(fd, p, len);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0) return -1;
    p += n;
    len -= (size_t)n;
  }
  return 0;
}

static int send_frame(char kind, const void *body, size_t len) {
  unsigned char head[5];
  uint32_t total = (uint32_t)len + 1;
  head[0] = (unsigned char)(total >> 24);
  head[1] = (unsigned char)(total >> 16);
  head[2] = (unsigned char)(total >> 8);
  head[3] = (unsigned char)total;
  head[4] = (unsigned char)kind;
  if (write_all(1, head, 5) < 0) return -1;
  return len ? write_all(1, body, len) : 0;
}

/* One frame from stdin into buf: its length, 0 for none (an empty
 * frame), or -1 at the end of stdin or on a frame too big. */
static long read_frame(unsigned char *buf) {
  unsigned char head[4];
  if (read_all(0, head, 4) < 0) return -1;
  uint32_t len = ((uint32_t)head[0] << 24) | ((uint32_t)head[1] << 16) |
                 ((uint32_t)head[2] << 8) | head[3];
  if (len > MAX_FRAME) return -1;
  if (len && read_all(0, buf, len) < 0) return -1;
  return (long)len;
}

static unsigned short size_of(const unsigned char *p) {
  unsigned v = ((unsigned)p[0] << 8) | p[1];
  if (v < 1) v = 1;
  if (v > 1000) v = 1000;
  return (unsigned short)v;
}

/* --- shell ------------------------------------------------------------ */

/* Every process whose session is `sid`, as pids: at most `max`. */
static int session_pids(pid_t sid, pid_t *out, int max) {
  int found = 0;
#if defined(__APPLE__)
  int n = proc_listallpids(NULL, 0);
  if (n <= 0) return 0;
  n += 64;
  pid_t *all = calloc((size_t)n, sizeof(pid_t));
  if (!all) return 0;
  n = proc_listallpids(all, n * (int)sizeof(pid_t));
  for (int i = 0; i < n && found < max; i++) {
    if (all[i] > 1 && getsid(all[i]) == sid) out[found++] = all[i];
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
    if (getsid((pid_t)pid) == sid) out[found++] = (pid_t)pid;
  }
  closedir(d);
#endif
  return found;
}

/* Hang up the whole session, then make sure of it. */
static void end_session(pid_t sid) {
  pid_t pids[4096];
  int n = session_pids(sid, pids, 4096);
  kill(-sid, SIGHUP);
  for (int i = 0; i < n; i++) kill(pids[i], SIGHUP);
  for (int i = 0; i < n; i++) kill(pids[i], SIGCONT);

  for (int tries = 0; tries < 20; tries++) {
    struct timespec t = {0, 50 * 1000 * 1000};
    nanosleep(&t, NULL);
    while (waitpid(-1, NULL, WNOHANG) > 0) {}
    if (session_pids(sid, pids, 1) == 0) return;
  }
  n = session_pids(sid, pids, 4096);
  for (int i = 0; i < n; i++) kill(pids[i], SIGKILL);
  while (waitpid(-1, NULL, WNOHANG) > 0) {}
}

static const char *kept_env[] = {"LANG",         "LC_ALL",    "LC_CTYPE",
                                 "TMPDIR",       "SSH_AUTH_SOCK",
                                 "__CF_USER_TEXT_ENCODING", NULL};

/* In the child: the login shell, in the home folder, with a login's
 * environment rather than the runner's own. */
static void exec_shell(void) {
  struct passwd *pw = getpwuid(getuid());
  const char *shell = getenv("SHELL");
  const char *home = getenv("HOME");
  if (!shell || shell[0] != '/' || access(shell, X_OK) != 0)
    shell = (pw && pw->pw_shell && pw->pw_shell[0] == '/') ? pw->pw_shell : "/bin/sh";
  if (!home || home[0] != '/') home = (pw && pw->pw_dir) ? pw->pw_dir : "/";
  const char *user = pw ? pw->pw_name : getenv("USER");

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
  setenv("HOME", home, 1);
  setenv("SHELL", shell, 1);
  if (user) {
    setenv("USER", user, 1);
    setenv("LOGNAME", user, 1);
  }
  setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1);
  setenv("TERM", "xterm-256color", 1);
  setenv("COLORTERM", "truecolor", 1);
  if (!getenv("LANG")) setenv("LANG", "en_US.UTF-8", 1);

  if (chdir(home) != 0) { if (chdir("/") != 0) { /* nowhere better */ } }

  /* A login shell is one whose name starts with a dash, as login(1)
   * starts it: every shell knows that, where -l is not universal. */
  const char *base = strrchr(shell, '/');
  base = base ? base + 1 : shell;
  char argv0[256];
  snprintf(argv0, sizeof argv0, "-%s", base);
  char *argv[] = {argv0, NULL};

  signal(SIGPIPE, SIG_DFL);
  signal(SIGCHLD, SIG_DFL);
  signal(SIGHUP, SIG_DFL);
  signal(SIGTERM, SIG_DFL);
  signal(SIGINT, SIG_DFL);
  signal(SIGQUIT, SIG_DFL);
  execv(shell, argv);
  _exit(127);
}

static int status_code(int status) {
  if (WIFEXITED(status)) return WEXITSTATUS(status);
  if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
  return 1;
}

static int run_shell(int rows, int cols) {
  struct winsize ws;
  memset(&ws, 0, sizeof ws);
  ws.ws_row = (unsigned short)rows;
  ws.ws_col = (unsigned short)cols;

  int master;
  pid_t child = forkpty(&master, NULL, NULL, &ws);
  if (child < 0) {
    perror("loopyard-pty: forkpty");
    return 70;
  }
  if (child == 0) exec_shell();

  fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK);
  fcntl(master, F_SETFD, FD_CLOEXEC);

  static unsigned char frame[MAX_FRAME];
  static unsigned char out[READ_SIZE];
  long credit = WINDOW;
  int exited = 0, status = 0, master_open = 1, hung_up = 0;

  while (master_open) {
    struct pollfd fds[3];
    int n = 0;
    fds[n++] = (struct pollfd){sig_pipe[0], POLLIN, 0};
    int stdin_at = -1, master_at = -1;
    if (!hung_up) { stdin_at = n; fds[n++] = (struct pollfd){0, POLLIN, 0}; }
    if (credit > 0) { master_at = n; fds[n++] = (struct pollfd){master, POLLIN, 0}; }

    if (poll(fds, (nfds_t)n, exited ? 100 : -1) < 0) {
      if (errno == EINTR) continue;
      break;
    }

    if (fds[0].revents & POLLIN) {
      unsigned char s[64];
      ssize_t got = read(sig_pipe[0], s, sizeof s);
      for (ssize_t i = 0; i < got; i++) {
        if (s[i] == SIGCHLD) {
          int st;
          if (!exited && waitpid(child, &st, WNOHANG) == child) { exited = 1; status = st; }
        } else {
          /* SIGTERM, SIGHUP, SIGINT: the same as the runner leaving. */
          hung_up = 1;
        }
      }
    }

    if (stdin_at >= 0 && fds[stdin_at].revents & (POLLIN | POLLHUP | POLLERR)) {
      long len = read_frame(frame);
      if (len < 0) {
        hung_up = 1;
      } else if (len >= 1) {
        switch (frame[0]) {
          case 'd':
            /* Blocking for what the shell does not read yet: typing waits. */
            fcntl(master, F_SETFL, fcntl(master, F_GETFL) & ~O_NONBLOCK);
            write_all(master, frame + 1, (size_t)len - 1);
            fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK);
            break;
          case 'r':
            if (len >= 5) {
              ws.ws_row = size_of(frame + 1);
              ws.ws_col = size_of(frame + 3);
              ioctl(master, TIOCSWINSZ, &ws);
            }
            break;
          case 'a':
            if (len >= 5)
              credit += ((long)frame[1] << 24) | ((long)frame[2] << 16) | ((long)frame[3] << 8) |
                        frame[4];
            if (credit > WINDOW) credit = WINDOW;
            break;
        }
      }
    }

    if (hung_up) break;

    if (master_at >= 0 && fds[master_at].revents & (POLLIN | POLLHUP | POLLERR)) {
      size_t want = credit < READ_SIZE ? (size_t)credit : READ_SIZE;
      ssize_t got = read(master, out, want);
      if (got > 0) {
        if (send_frame('d', out, (size_t)got) < 0) { hung_up = 1; break; }
        credit -= got;
      } else if (got == 0 || (errno != EAGAIN && errno != EINTR)) {
        /* EIO: the last process holding the terminal is gone. */
        master_open = 0;
      }
    } else if (exited && credit > 0) {
      /* The shell is gone; whatever it wrote has been read once poll
       * stops saying there is more. Something it left holding the
       * terminal keeps it open: that ends below with its session. */
      ssize_t got = read(master, out, sizeof out < (size_t)credit ? sizeof out : (size_t)credit);
      if (got > 0) {
        send_frame('d', out, (size_t)got);
        credit -= got;
      } else {
        master_open = 0;
      }
    }
  }

  /* The terminal closed with nobody hanging up: the shell has ended or
   * is ending. Its status is worth a moment's wait. */
  for (int tries = 0; !exited && !hung_up && tries < 40; tries++) {
    int st;
    if (waitpid(child, &st, WNOHANG) == child) { exited = 1; status = st; break; }
    struct timespec t = {0, 50 * 1000 * 1000};
    nanosleep(&t, NULL);
  }
  if (!exited) {
    int st;
    if (waitpid(child, &st, WNOHANG) == child) { exited = 1; status = st; }
  }
  end_session(child);
  close(master);
  return exited ? status_code(status) : 128 + SIGHUP;
}

/* --- tty -------------------------------------------------------------- */

static struct termios saved_tty;
static int tty_fd = -1, tty_raw = 0;

static void restore_tty(void) {
  if (tty_raw) {
    tcsetattr(tty_fd, TCSAFLUSH, &saved_tty);
    tty_raw = 0;
  }
}

static unsigned short said_rows, said_cols;

/* The size, said when it differs from what was said last. */
static int send_size(void) {
  struct winsize ws;
  if (ioctl(tty_fd, TIOCGWINSZ, &ws) != 0 || ws.ws_row == 0) {
    ws.ws_row = 24;
    ws.ws_col = 80;
  }
  if (ws.ws_row == said_rows && ws.ws_col == said_cols) return 0;
  said_rows = ws.ws_row;
  said_cols = ws.ws_col;
  unsigned char b[4] = {(unsigned char)(ws.ws_row >> 8), (unsigned char)ws.ws_row,
                        (unsigned char)(ws.ws_col >> 8), (unsigned char)ws.ws_col};
  return send_frame('r', b, 4);
}

/* The terminal the program that started this was typed in, by name.
 * Erlang starts a port's program in a session of its own, so it has no
 * /dev/tty: the terminal is its nearest ancestor's. */
static int ancestor_tty(void) {
  pid_t pid = getppid();
  for (int depth = 0; depth < 8 && pid > 1; depth++) {
#if defined(__APPLE__)
    struct kinfo_proc kp;
    size_t len = sizeof kp;
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
    if (sysctl(mib, 4, &kp, &len, NULL, 0) != 0 || len == 0) return -1;
    if (kp.kp_eproc.e_tdev != NODEV) {
      char *name = devname(kp.kp_eproc.e_tdev, S_IFCHR);
      if (name) {
        char path[128];
        snprintf(path, sizeof path, "/dev/%s", name);
        int fd = open(path, O_RDWR | O_NOCTTY | O_CLOEXEC);
        if (fd >= 0 && isatty(fd)) return fd;
        if (fd >= 0) close(fd);
      }
    }
    pid = kp.kp_eproc.e_ppid;
#else
    char link[64], path[256];
    snprintf(link, sizeof link, "/proc/%d/fd/0", (int)pid);
    ssize_t n = readlink(link, path, sizeof path - 1);
    if (n > 0) {
      path[n] = 0;
      if (strncmp(path, "/dev/", 5) == 0) {
        int fd = open(path, O_RDWR | O_NOCTTY | O_CLOEXEC);
        if (fd >= 0 && isatty(fd)) return fd;
        if (fd >= 0) close(fd);
      }
    }
    char stat[64], buf[512];
    snprintf(stat, sizeof stat, "/proc/%d/stat", (int)pid);
    FILE *f = fopen(stat, "r");
    if (!f) return -1;
    size_t got = fread(buf, 1, sizeof buf - 1, f);
    fclose(f);
    buf[got] = 0;
    char *close_paren = strrchr(buf, ')');
    int ppid = 0;
    if (!close_paren || sscanf(close_paren + 2, "%*c %d", &ppid) != 1) return -1;
    pid = ppid;
#endif
  }
  return -1;
}

static int run_tty(void) {
  tty_fd = open("/dev/tty", O_RDWR | O_NOCTTY | O_CLOEXEC);
  if (tty_fd < 0) tty_fd = ancestor_tty();
  if (tty_fd < 0) {
    fprintf(stderr, "This needs a terminal to type in.\n");
    return 2;
  }
  if (tcgetattr(tty_fd, &saved_tty) != 0) {
    fprintf(stderr, "This needs a terminal to type in.\n");
    return 2;
  }
  struct termios raw = saved_tty;
  cfmakeraw(&raw);
  raw.c_cc[VMIN] = 1;
  raw.c_cc[VTIME] = 0;
  if (tcsetattr(tty_fd, TCSAFLUSH, &raw) != 0) return 2;
  tty_raw = 1;
  atexit(restore_tty);
  watch(SIGWINCH);

  send_size();
  static unsigned char frame[MAX_FRAME];
  unsigned char in[READ_SIZE];

  for (;;) {
    struct pollfd fds[3] = {{sig_pipe[0], POLLIN, 0}, {0, POLLIN, 0}, {tty_fd, POLLIN, 0}};
    /* SIGWINCH goes only to the terminal's own session, which this may
     * not be in: the size is looked at a few times a second as well. */
    int ready = poll(fds, 3, 250);
    if (ready < 0) {
      if (errno == EINTR) continue;
      break;
    }
    if (ready == 0) {
      if (send_size() < 0) break;
      continue;
    }
    if (fds[0].revents & POLLIN) {
      unsigned char s[64];
      ssize_t got = read(sig_pipe[0], s, sizeof s);
      int done = 0;
      for (ssize_t i = 0; i < got; i++) {
        if (s[i] == SIGWINCH) send_size(); else done = 1;
      }
      if (done) break;
    }
    if (fds[1].revents & (POLLIN | POLLHUP | POLLERR)) {
      long len = read_frame(frame);
      if (len < 0) break;
      if (len >= 1 && frame[0] == 'd') write_all(tty_fd, frame + 1, (size_t)len - 1);
      if (len >= 1 && frame[0] == 'q') break;
    }
    if (fds[2].revents & (POLLIN | POLLHUP | POLLERR)) {
      ssize_t got = read(tty_fd, in, sizeof in);
      if (got <= 0 && errno != EINTR && errno != EAGAIN) break;
      if (got > 0 && send_frame('d', in, (size_t)got) < 0) break;
    }
  }
  restore_tty();
  return 0;
}

int main(int argc, char **argv) {
  if (pipe(sig_pipe) != 0) return 70;
  fcntl(sig_pipe[0], F_SETFL, O_NONBLOCK);
  fcntl(sig_pipe[1], F_SETFL, O_NONBLOCK);
  fcntl(sig_pipe[0], F_SETFD, FD_CLOEXEC);
  fcntl(sig_pipe[1], F_SETFD, FD_CLOEXEC);
  signal(SIGPIPE, SIG_IGN);
  watch(SIGCHLD);
  watch(SIGTERM);
  watch(SIGHUP);
  watch(SIGINT);
  fcntl(0, F_SETFD, FD_CLOEXEC);
  fcntl(1, F_SETFD, FD_CLOEXEC);

  if (argc == 4 && strcmp(argv[1], "shell") == 0) {
    int rows = atoi(argv[2]), cols = atoi(argv[3]);
    if (rows < 1 || rows > 1000) rows = 24;
    if (cols < 1 || cols > 1000) cols = 80;
    return run_shell(rows, cols);
  }
  if (argc == 2 && strcmp(argv[1], "tty") == 0) return run_tty();

  fprintf(stderr, "usage: loopyard-pty shell ROWS COLS | loopyard-pty tty\n");
  return 64;
}
