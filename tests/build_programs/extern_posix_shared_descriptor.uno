import { type =SharedDescriptor } from "file:./extern_posix_shared_descriptor_lib.uno"
import "file:./extern_posix_shared_descriptor_lib.uno" as descriptor

extern "./extern_posix_shared_descriptor.h" for posix {
  function "uno_test_descriptor_close" as rawClose(value: =SharedDescriptor): Result<Int, Int> where {
    failure: nonzero(errno)
  }
}

export function main(): Int {
  return match descriptor.open(unused: 0) {
    Err(_) => 1,
    Ok(=value) => match rawClose(value) | Ok(_) => 42 | Err(_) => 2,
  }
}
