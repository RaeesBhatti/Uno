extern "<stdlib.h>" for posix {
  type "char *" as =OwnedCString
  storage "char *" array as =CStringArray {
    zeroed as allocateCStringArray(capacity: Int): =CStringArray
    get index as duplicateOwner(of: *CStringArray, index: Int): =OwnedCString
    end as releaseCStringArray(of: =CStringArray): void
  }
}
