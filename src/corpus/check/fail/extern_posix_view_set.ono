extern "<stdlib.h>" for posix {
  type "char *" as CStringPointer
  view "char **" as EnvironmentView {
    set index as replace(of: EnvironmentView, index: Int, value: CStringPointer): void
  }
}
