/*
 * loopyard-pty: the person's own terminal for `loopyard shell`, which
 * Erlang cannot put in raw mode.
 *
 *   loopyard-pty tty   the person's own terminal in raw mode: its keys and
 *                      size to the program, the shell's bytes back onto it.
 *                      /dev/tty, or (Erlang starts a port's program in a
 *                      session of its own, with none) the terminal of the
 *                      nearest ancestor that has one
 *
 * It talks to the Erlang program on stdin and stdout in frames: four
 * bytes of length (big-endian), then a kind and what goes with it, as an
 * Erlang port opened with {packet, 4} reads and writes them.
 *
 *   'd' bytes            bytes: typed in, or written out
 *   'r' rows:16 cols:16  the terminal's size
 *   'q'                  done: put the terminal back as it was and exit
 *
 * The machine's shell itself is held by loopyard-keeper
 * (loopyard_keeper.c), so it outlives the runner.
 *
 * Written for macOS and Linux alike.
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

  if (argc == 2 && strcmp(argv[1], "tty") == 0) return run_tty();

  fprintf(stderr, "usage: loopyard-pty tty\n");
  return 64;
}
