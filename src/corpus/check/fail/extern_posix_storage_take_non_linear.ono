extern "<stdlib.h>" for posix {
  type "char *" as CString
  storage "char *" array as =CStringArray {
    zeroed as allocateCStringArray(capacity: Int): =CStringArray
    take index as takeCString(of: *CStringArray, index: Int): CString
    end as releaseCStringArray(of: =CStringArray): void
  }
}
