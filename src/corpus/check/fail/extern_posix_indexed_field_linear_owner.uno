extern "<sys/uio.h>" for posix {
  type "void *" as =OwnedPointer
  storage "struct iovec" array as =Vectors {
    zeroed as makeVectors(capacity: Int): =Vectors
    set "iov_base" at index as setBase(of: *Vectors, index: Int, value: =OwnedPointer): void
    end as releaseVectors(of: =Vectors): void
  }
}
