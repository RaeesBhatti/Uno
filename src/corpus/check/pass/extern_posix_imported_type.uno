import { type =SharedDescriptor } from "file:./extern_posix_exported_type_lib.uno"

extern "<unistd.h>" for posix {
  function close as closeDescriptor(descriptor: =SharedDescriptor): Int
}

function closeOwned(descriptor: =SharedDescriptor): Int {
  return closeDescriptor(descriptor)
}
