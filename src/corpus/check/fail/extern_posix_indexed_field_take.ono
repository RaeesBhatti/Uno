extern "<sys/uio.h>" for posix {
  type "void *" as =OwnedPointer
  storage "struct iovec" array as =Vectors {
    zeroed as makeVectors(capacity: Int): =Vectors
    take "iov_base" at index as takeBase(of: *Vectors, index: Int): =OwnedPointer
    end as releaseVectors(of: =Vectors): void
  }
}
