extern "<fcntl.h>" for posix {
  variadic "open" as hostOpen(path: String): Int
}
