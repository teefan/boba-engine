## Minimal POSIX bindings for the development kernel.

external

include "unistd.h"
include "sys/file.h"
include "fcntl.h"

external function read(fd: int, buffer: ptr[void], count: ptr_uint) -> ptr_int
external function write(fd: int, buffer: const_ptr[void], count: ptr_uint) -> ptr_int
external function open(path: cstr, open_flags: int, file_mode: int) -> int
external function close(fd: int) -> int
external function fsync(fd: int) -> int
external function flock(fd: int, operation: int) -> int
external function getpid() -> int
external function usleep(usec: uint) -> int
