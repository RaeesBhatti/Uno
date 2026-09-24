extern "./extern_posix_shared_descriptor.h" for posix {
  export type int as =SharedDescriptor
  function "uno_test_descriptor_open" as rawOpen(unused: Int): Result<=SharedDescriptor, Int> where {
    failure: negative(errno)
  }
}

export type OpenError =
  | OpenError(code: Int)

export function open(unused: Int): Result<=SharedDescriptor, OpenError> {
  return match rawOpen(unused) | Ok(=value) => Ok(value) | Err(code) => Err(OpenError(code))
}
