extern "<stdlib.h>" for posix {
  type "char *" as =OwnedCString
  view "char **" as EnvironmentView {
    get index as entry(of: EnvironmentView, index: Int): =OwnedCString
  }
}
