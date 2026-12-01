#include <chrono>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <unistd.h>

extern "C" int cph_ng_solution_main(int, char **);

namespace {
const char *report_path = nullptr;
std::chrono::steady_clock::time_point start;

void report_time() {
  const char *report = report_path;
  if (!report) return;
  report_path = nullptr;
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
}
} // namespace

int main(int argc, char **argv) {
  if (argc != 2) return 125;
  report_path = argv[1];
  if (std::atexit(report_time) != 0) return 125;
  char *solution_argv[] = {argv[0], nullptr};
  start = std::chrono::steady_clock::now();
  const int status = cph_ng_solution_main(1, solution_argv);
  report_time();
  return status;
}
