/*
 * Loopyard, as macOS sees it: the one native program a Mac runs, signed
 * under one identifier, whatever Loopyard's own code is that day.
 *
 * One source, two places:
 *
 *   ~/.local/bin/loopyard (the installed file) carries three sections:
 *     __LOOPYARD,__build     the build's id
 *     __LOOPYARD,__launcher  rel/launcher.sh, filled in
 *     __LOOPYARD,__payload   the runtime and Loopyard, a gzipped tar
 *   All are under its signature. It becomes the launcher script (/bin/sh -c,
 *   the same process), which is where trying a new program and going back
 *   from it is written, one way for every system. The script finds the
 *   payload by LOOPYARD_PAYLOAD ("<offset> <size>" in this file).
 *
 *   Loopyard.app/Contents/MacOS/Loopyard (in the unpacked copy) carries
 *   none. The script ends by becoming it, given the command to run. It
 *   starts that, the Erlang runtime, as its child and stays in front of it
 *   until it ends: so the process macOS holds responsible, and names in its
 *   dialogs, in Activity Monitor and in the firewall's list, is Loopyard,
 *   and whatever the runtime starts is under it.
 *
 * In front of the runtime it does four things: passes signals on; ends as
 * the runtime ended, with its status or by its signal; leaves no runtime
 * behind when it is itself killed (a guard process watches both); and
 * nothing else. It opens no file and no connection.
 */
#include <errno.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/wait.h>
#include <unistd.h>

extern const struct mach_header_64 _mh_execute_header;

static volatile sig_atomic_t child;

static void fail(const char *what) {
  fprintf(stderr, "loopyard: %s: %s\n", what, strerror(errno));
  exit(1);
}

/* One of this file's own sections, from its load commands, or NULL. */
static const struct section_64 *carried(const char *name) {
  const struct load_command *command =
      (const struct load_command *)(&_mh_execute_header + 1);
  for (uint32_t i = 0; i < _mh_execute_header.ncmds; i++) {
    if (command->cmd == LC_SEGMENT_64) {
      const struct segment_command_64 *segment =
          (const struct segment_command_64 *)command;
      const struct section_64 *section = (const struct section_64 *)(segment + 1);
      for (uint32_t n = 0; n < segment->nsects; n++, section++)
        if (!strncmp(section->segname, "__LOOPYARD", 16) &&
            !strncmp(section->sectname, name, 16))
          return section;
    }
    command = (const struct load_command *)((const char *)command +
                                            command->cmdsize);
  }
  return NULL;
}

/* The installed file: become the launcher script it carries. */
static void become_launcher(const struct section_64 *payload, char **argv) {
  unsigned long size = 0;
  const uint8_t *text =
      getsectiondata(&_mh_execute_header, "__LOOPYARD", "__launcher", &size);
  char *copy = text ? malloc(size + 1) : NULL;
  if (!copy) fail("its launcher cannot be read");
  memcpy(copy, text, size);
  copy[size] = 0;

  /* Where this file is, as it was started: found on PATH or not. The script
     reads the payload from it, and names Loopyard by it. */
  char self[4096];
  uint32_t room = sizeof self;
  if (_NSGetExecutablePath(self, &room)) fail("where it is cannot be told");

  char where[64];
  snprintf(where, sizeof where, "%u %llu", payload->offset, payload->size);
  if (setenv("LOOPYARD_PAYLOAD", where, 1)) fail("setenv");

  int argc = 0;
  while (argv[argc]) argc++;
  char **args = calloc((size_t)argc + 5, sizeof *args);
  if (!args) fail("calloc");
  int n = 0;
  args[n++] = "sh";
  args[n++] = "-c";
  args[n++] = copy;
  args[n++] = self; /* the script's $0 */
  for (int i = 1; i < argc; i++) args[n++] = argv[i];
  execv("/bin/sh", args);
  fail("/bin/sh did not start");
}

static void pass_on(int sig, siginfo_t *info, void *context) {
  (void)context;
  int saved = errno;
  /* Ctrl-C and Ctrl-\ from a terminal reach the runtime by themselves: the
     terminal sends them to every process in front. */
  int from_terminal =
      (sig == SIGINT || sig == SIGQUIT) && (info == NULL || info->si_pid == 0);
  if (child > 0 && !from_terminal) kill((pid_t)child, sig);
  errno = saved;
}

static const int passed[] = {SIGTERM, SIGINT,  SIGQUIT,
                             SIGHUP,  SIGUSR1, SIGUSR2};
#define PASSED (int)(sizeof passed / sizeof passed[0])

/* Ends the runtime should Loopyard itself be killed. A process of its own,
   in a session of its own, so nothing sent to Loopyard's group reaches it. */
static void guard(pid_t front, pid_t runtime, int ready) {
  setsid();
  for (int i = 0; i < PASSED; i++) signal(passed[i], SIG_IGN);
  int queue = kqueue();
  struct kevent watch[2], gone;
  EV_SET(&watch[0], front, EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, NULL);
  EV_SET(&watch[1], runtime, EVFILT_PROC, EV_ADD, NOTE_EXIT, 0, NULL);
  int ok = queue >= 0 && kevent(queue, watch, 2, NULL, 0, NULL) == 0;
  char byte = ok ? 'k' : 'n';
  (void)write(ready, &byte, 1);
  close(ready);
  if (!ok) _exit(1);
  /* What it was started with is not its to hold open. */
  for (int fd = 0; fd < 3; fd++) close(fd);

  while (kevent(queue, NULL, 0, &gone, 1, NULL) < 0 && errno == EINTR) {
  }
  if ((pid_t)gone.ident == runtime) _exit(0);

  /* Loopyard is gone and the runtime is not: told to stop, then stopped. */
  kill(runtime, SIGTERM);
  struct timespec wait = {10, 0};
  while (1) {
    int n = kevent(queue, NULL, 0, &gone, 1, &wait);
    if (n < 0 && errno == EINTR) continue;
    if (n == 0) kill(runtime, SIGKILL);
    if (n == 0 || (pid_t)gone.ident == runtime) _exit(0);
  }
}

/* Loopyard itself: run the command and stay in front of it. */
static int stay_in_front(char **command) {
  sigset_t held, before;
  sigemptyset(&held);
  for (int i = 0; i < PASSED; i++) sigaddset(&held, passed[i]);
  sigprocmask(SIG_BLOCK, &held, &before);

  /* The runtime waits on `go` until the guard watches it, so there is no
     moment when it could be left behind. */
  int go[2], ready[2];
  if (pipe(go) || pipe(ready)) fail("pipe");

  /* launchd's name for this job. macOS sets it to "0" in a forked child, and
     the runtime asks it whether launchd keeps it going: without it no runner
     would ever restart itself into a new program. */
  char *service = getenv("XPC_SERVICE_NAME");
  if (service && !(service = strdup(service))) fail("strdup");

  pid_t front = getpid();
  pid_t pid = fork();
  if (pid < 0) fail("fork");
  if (pid == 0) {
    char byte;
    close(go[1]);
    close(ready[0]);
    close(ready[1]);
    ssize_t n;
    while ((n = read(go[0], &byte, 1)) < 0 && errno == EINTR) {
    }
    if (n != 1) _exit(1); /* Loopyard died first */
    close(go[0]);
    sigprocmask(SIG_SETMASK, &before, NULL);
    if (service) setenv("XPC_SERVICE_NAME", service, 1);
    execv(command[0], command);
    fprintf(stderr, "loopyard: %s did not start: %s\n", command[0],
            strerror(errno));
    _exit(127);
  }
  child = pid;
  close(go[0]);

  /* Forked twice: no child of Loopyard's for the runtime's wait to see. */
  pid_t between = fork();
  if (between < 0) {
    kill(pid, SIGKILL);
    fail("fork");
  }
  if (between == 0) {
    close(go[1]);
    close(ready[0]);
    pid_t watcher = fork();
    if (watcher == 0) guard(front, pid, ready[1]);
    _exit(watcher < 0 ? 1 : 0);
  }
  close(ready[1]);
  while (waitpid(between, NULL, 0) < 0 && errno == EINTR) {
  }
  char byte = 'n';
  while (read(ready[0], &byte, 1) < 0 && errno == EINTR) {
  }
  close(ready[0]);
  if (byte != 'k') {
    errno = ESRCH;
    kill(pid, SIGKILL);
    fail("nothing could watch the runtime");
  }

  struct sigaction act;
  memset(&act, 0, sizeof act);
  act.sa_sigaction = pass_on;
  act.sa_flags = SA_SIGINFO | SA_RESTART;
  sigemptyset(&act.sa_mask);
  for (int i = 0; i < PASSED; i++) {
    struct sigaction was;
    /* One it was started to ignore (nohup) stays ignored, there and here. */
    if (sigaction(passed[i], NULL, &was) == 0 && was.sa_handler == SIG_IGN)
      continue;
    sigaction(passed[i], &act, NULL);
  }
  (void)write(go[1], "g", 1);
  close(go[1]);
  sigprocmask(SIG_SETMASK, &before, NULL);

  int status;
  while (waitpid(pid, &status, 0) < 0) {
    if (errno != EINTR) fail("waitpid");
  }
  child = 0;
  if (WIFEXITED(status)) return WEXITSTATUS(status);

  /* Ended by a signal: end by the same one, so whatever keeps Loopyard
     going sees what happened. */
  int sig = WTERMSIG(status);
  signal(sig, SIG_DFL);
  sigset_t one;
  sigemptyset(&one);
  sigaddset(&one, sig);
  sigprocmask(SIG_UNBLOCK, &one, NULL);
  kill(getpid(), sig);
  return 128 + sig;
}

int main(int argc, char **argv) {
  const struct section_64 *payload = carried("__payload");
  if (payload && carried("__launcher")) become_launcher(payload, argv);

  if (argc < 2 || argv[1][0] != '/') {
    fprintf(stderr,
            "Loopyard runs what the loopyard command gives it: use that.\n");
    return 2;
  }
  return stay_in_front(argv + 1);
}
