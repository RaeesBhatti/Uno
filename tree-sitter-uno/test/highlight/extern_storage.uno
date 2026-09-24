extern "<unistd.h>" for posix {
// <- keyword.function
  type "int" as CInt(value: Int)
  //             ^^^^ type

  view "char **" as EnvironmentView {
  // <- keyword
    get index as entry(of: EnvironmentView, index: Int): CInt
    //  ^^^^^ keyword
    //           ^^^^^ function
  }

  storage "int[2]" as =PipeSlots {
  // <- keyword
    zeroed as makePipeSlots(): =PipeSlots
    //          ^^^^^^^^^^^^^ function
    get value as descriptor(of: *PipeSlots): CInt
    //  ^^^^^ keyword
    set 0 as setDescriptor(of: *PipeSlots, to: CInt): void
    // <- keyword
    end as releasePipeSlots(of: =PipeSlots): void
    //       ^^^^^^^^^^^^^^^^ function
  }

  storage "char *" array as =CStringArray {
                   // ^^^^^ keyword
    take index as takeCString(of: *CStringArray, index: Int): CInt
    // <- keyword
  }
}
