extern "<stdlib.h>" for posix {
  type "char *" as =OwnedCString
  type "char *" as CStringPointer
  storage "char *" array as =CStringArray {
    zeroed as allocateCStringArray(capacity: Int): =CStringArray
    set index as putBorrowedCString(of: *CStringArray, index: Int, value: CStringPointer): void
    take index as takeCString(of: *CStringArray, index: Int): =OwnedCString
    end as releaseCStringArray(of: =CStringArray): void
  }
}
