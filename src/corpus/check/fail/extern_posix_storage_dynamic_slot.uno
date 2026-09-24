extern "<stdlib.h>" for posix {
  type "char *" as Pointer
  storage "char *" array as =PointerArray {
    zeroed as allocatePointers(capacity: Int): =PointerArray
    get 0 as first(of: *PointerArray): Pointer
    end as releasePointers(of: =PointerArray): void
  }
}
