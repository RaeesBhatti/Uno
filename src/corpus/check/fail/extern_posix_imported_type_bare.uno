// E0418: the imported host capability retains its linear identity.
import { type SharedDescriptor } from "file:./../pass/extern_posix_exported_type_lib.uno"

extern "<unistd.h>" for posix {
  function "close" as closeDescriptor(
    descriptor: SharedDescriptor,
  ): Int
}
