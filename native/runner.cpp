#include <algorithm>
#include <cerrno>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

namespace {
using Clock = std::chrono::steady_clock;
using Milliseconds = std::chrono::duration<double, std::milli>;

long peak_rss(const char *path) {
  long kib = 0;
  if (FILE *file = std::fopen(path, "r")) {
    char line[256];
    while (std::fgets(line, sizeof line, file)) {
      if (line[0] == 'V' && std::sscanf(line, "VmHWM: %ld kB", &kib) == 1) break;
    }
    std::fclose(file);
  }
  return kib;
}

double cpu_ms(const timeval &t) { return t.tv_sec * 1000.0 + t.tv_usec / 1000.0; }

// The supervisor and solution share a private group so the editor can stop both.
// Kill residual children here too: they may still hold the editor's output pipes.
[[noreturn]] void finish(const char *error = nullptr) {
  if (error) std::perror(error);
  kill(0, SIGKILL);
  _exit(125);
}
} // namespace

int main(int argc, char **argv) {
  if (argc < 6 || getpgrp() != getpid()) {
    std::fputs("CPH-NG runner requires its own process group\n", stderr);
    return 125;
  }
  const double hard_ms = std::strtod(argv[2], nullptr), hard_mib = std::strtod(argv[3], nullptr);
  sigset_t child_exit, original_mask;
  sigemptyset(&child_exit);
  sigaddset(&child_exit, SIGCHLD);
  if (sigprocmask(SIG_BLOCK, &child_exit, &original_mask) != 0) finish("CPH-NG runner: sigprocmask");

  const auto start = Clock::now();
  const pid_t child = fork();
  if (child < 0) finish("CPH-NG runner: fork");
  if (child == 0) {
    if (sigprocmask(SIG_SETMASK, &original_mask, nullptr) != 0) finish("CPH-NG runner: restore signal mask");
    if (argv[4][0] == '1') {
      rlimit stack{};
      if (getrlimit(RLIMIT_STACK, &stack) != 0) finish("CPH-NG runner: getrlimit(RLIMIT_STACK)");
      stack.rlim_cur = stack.rlim_max;
      if (setrlimit(RLIMIT_STACK, &stack) != 0) finish("CPH-NG runner: setrlimit(RLIMIT_STACK)");
    }
    execv(argv[5], argv + 5);
    finish("CPH-NG runner: execv");
  }

  char path[64];
  std::snprintf(path, sizeof path, "/proc/%ld/status", static_cast<long>(child));
  long peak_kib = 0;
  char reason = '-';
  int status;
  rusage usage{};
  for (;;) {
    const pid_t exited = wait4(child, &status, WNOHANG, &usage);
    if (exited == child) break;
    if (exited < 0) {
      if (errno == EINTR) continue;
      finish("CPH-NG runner: wait4");
    }
    peak_kib = std::max(peak_kib, peak_rss(path));
    const double remaining = hard_ms - Milliseconds(Clock::now() - start).count();
    if (remaining <= 0) reason = 'T';
    else if (peak_kib / 1024.0 > hard_mib) reason = 'M';
    if (reason != '-') {
      kill(child, SIGKILL);
      pid_t result;
      do { result = wait4(child, &status, 0, &usage); } while (result < 0 && errno == EINTR);
      if (result < 0) finish("CPH-NG runner: reap");
      break;
    }
    // Wake immediately on exit; otherwise sample peak RSS at five-millisecond intervals.
    const timespec delay{0, std::max(1L, static_cast<long>(std::min(5.0, remaining) * 1e6))};
    if (sigtimedwait(&child_exit, nullptr, &delay) < 0 && errno != EAGAIN && errno != EINTR)
      finish("CPH-NG runner: sigtimedwait");
  }

  const double wall = Milliseconds(Clock::now() - start).count();
  const double cpu = cpu_ms(usage.ru_utime) + cpu_ms(usage.ru_stime);
  const double memory = std::max(peak_kib, usage.ru_maxrss) / 1024.0;
  const int code = WIFEXITED(status) ? WEXITSTATUS(status) : 0;
  const int signal = WIFSIGNALED(status) ? WTERMSIG(status) : 0;
  FILE *report = std::fopen(argv[1], "wx");
  if (!report) finish("CPH-NG runner: open report");
  const int written = std::fprintf(report, "%c %.6f %.6f %.6f %d %d\n", reason, wall, cpu, memory, code, signal);
  if (std::fclose(report) != 0 || written < 0) finish("CPH-NG runner: write report");
  finish();
}
