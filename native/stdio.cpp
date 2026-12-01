#include <cerrno>
#include <cstdio>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>

namespace {
int descriptor(const char *mode) {
  if (mode && mode[0] == 'r') return STDIN_FILENO;
  if (mode && (mode[0] == 'w' || mode[0] == 'a')) return STDOUT_FILENO;
  errno = EINVAL;
  return -1;
}

int duplicate(int fd, bool cloexec) {
  return fcntl(fd, cloexec ? F_DUPFD_CLOEXEC : F_DUPFD, 3);
}

FILE *input_output(const char *mode) {
  const int target = descriptor(mode);
  if (target < 0) return nullptr;
  const int fd = duplicate(target, false);
  if (fd < 0) return nullptr;
  FILE *stream = fdopen(fd, target == STDIN_FILENO ? "r" : "w");
  if (!stream) { const int saved = errno; close(fd); errno = saved; }
  return stream;
}

using Reopen = FILE *(*)(const char *, const char *, FILE *);
FILE *redirect(const char *name, const char *mode, FILE *stream, const char *symbol) {
  if (name) {
    const int target = descriptor(mode);
    if (target < 0) return nullptr;
    if ((stream == stdin && target == STDIN_FILENO && fileno(stream) == target)
        || (stream == stdout && target == STDOUT_FILENO && fileno(stream) == target)) {
      clearerr(stream);
      return stream;
    }
    name = target == STDIN_FILENO ? "/proc/self/fd/0" : "/proc/self/fd/1";
    mode = target == STDIN_FILENO ? "r" : "w";
  }
  const auto reopen = reinterpret_cast<Reopen>(dlsym(RTLD_NEXT, symbol));
  if (!reopen) { errno = ENOSYS; return nullptr; }
  return reopen(name, mode, stream);
}

int open_io(int flags) {
  const bool reads = (flags & O_ACCMODE) == O_RDONLY && !(flags & O_APPEND);
  return duplicate(reads ? STDIN_FILENO : STDOUT_FILENO, (flags & O_CLOEXEC) != 0);
}
} // namespace

extern "C" {
FILE *fopen(const char *, const char *mode) { return input_output(mode); }
FILE *fopen64(const char *, const char *mode) { return input_output(mode); }
FILE *freopen(const char *name, const char *mode, FILE *stream) {
  return redirect(name, mode, stream, "freopen");
}
FILE *freopen64(const char *name, const char *mode, FILE *stream) {
  return redirect(name, mode, stream, "freopen64");
}
int open(const char *, int flags, ...) { return open_io(flags); }
int open64(const char *, int flags, ...) { return open_io(flags); }
}
