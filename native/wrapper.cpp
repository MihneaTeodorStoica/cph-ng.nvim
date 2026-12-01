#include <chrono>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <sys/resource.h>
#include <unistd.h>

extern "C" int cph_ng_solution_main(int, char **);

int main(int argc, char **argv) {
  if (argc != 3) return 125;
  if (argv[2][0] == '1') {
    rlimit limit{};
    if (getrlimit(RLIMIT_STACK, &limit) != 0) {
      std::perror("CPH-NG getrlimit(RLIMIT_STACK)");
      return 125;
    }
    limit.rlim_cur = limit.rlim_max;
    if (setrlimit(RLIMIT_STACK, &limit) != 0) {
      std::perror("CPH-NG setrlimit(RLIMIT_STACK)");
      return 125;
    }
  }
  const char *report = argv[1];
  char *solution_argv[] = {argv[0], nullptr};
  const auto start = std::chrono::steady_clock::now();
  const int status = cph_ng_solution_main(1, solution_argv);
  const auto elapsed = std::chrono::steady_clock::now() - start;
  const double ms = std::chrono::duration<double, std::milli>(elapsed).count();
  char value[64];
  const int length = std::snprintf(value, sizeof value, "%.6f\n", ms);
  const int fd = openat(AT_FDCWD, report, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
  if (fd >= 0) {
    if (length > 0 && length < int(sizeof value)) {
      int offset = 0;
      while (offset < length) {
        const auto written = write(fd, value + offset, length - offset);
        if (written > 0) offset += written;
        else if (written < 0 && errno == EINTR) continue;
        else { unlink(report); break; }
      }
    }
    close(fd);
  }
  return status;
}
