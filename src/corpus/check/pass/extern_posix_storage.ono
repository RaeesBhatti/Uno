extern "<unistd.h>" for posix {
  type int as CInt(value: Int)
  type "char *" as =OwnedCString
  type "char *" as CStringPointer
  view "char **" as EnvironmentView {
    get index as environmentEntry(of: EnvironmentView, index: Int): CStringPointer
  }
  storage "int[2]" as =PipeSlots {
    zeroed as makePipeSlots(): =PipeSlots
    get 0 as readSlot(of: *PipeSlots): CInt
    get 1 as writeSlot(of: *PipeSlots): CInt
    end as releasePipeSlots(of: =PipeSlots): void
  }
  storage "char *" array as =CStringArray {
    zeroed as allocateCStringArray(capacity: Int): =CStringArray
    set index as putCString(of: *CStringArray, index: Int, value: =OwnedCString): void
    take index as takeCString(of: *CStringArray, index: Int): =OwnedCString
    end as releaseCStringArray(of: =CStringArray): void
  }
}

function main(): Int {
  let =slots = makePipeSlots()
  let descriptor = readSlot(of: *slots)
  releasePipeSlots(of: slots)

  return descriptor.value
}
