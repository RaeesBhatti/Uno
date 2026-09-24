// Shared scalar host-memory ABI facts for direct POSIX extern declarations.
//
// Raw pointers are opaque and copyable because they are only observations at
// the C boundary. Modules that allocate storage immediately wrap the pointer
// in an ordinary linear Uno type that records ownership and its exact end.

extern "<stddef.h>" for posix {
  export type "int" as HostInt(value: Int)
  export type "size_t" as HostSize(value: Int)
  export type "char *" as CStringStorage
}

extern "<sys/types.h>" for posix {
  export type "ssize_t" as HostSignedSize(value: Int)
}
