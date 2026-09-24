extern "./extern_posix_opaque_failure.h" for posix {
  type "uno_test_descriptor" as Descriptor
  type "uno_test_linear_handle" as =Handle
  function "uno_test_acquire_descriptor" as acquireDescriptor(mode: Int): Result<Descriptor, Int> where {
    failure: negative(errno)
  }
  function "uno_test_descriptor_value" as descriptorValue(descriptor: Descriptor): Int
  function "uno_test_open_handle" as openHandle(mode: Int): Result<=Handle, Int> where {
    failure: minusOne(errno)
  }
  function "uno_test_close_handle" as closeHandle(handle: =Handle): Int
}

function checkDescriptor(successMode: Int, failureMode: Int): Int {
  return match acquireDescriptor(mode: successMode) {
    Err(_) => 1,
    Ok(descriptor) => descriptorValue(descriptor) == 40 ? (match acquireDescriptor(mode: failureMode) | Ok(_) => 2 | Err(code) => code == 13 ? 0 : 3) : 4,
  }
}

function checkHandle(successMode: Int, failureMode: Int): Int {
  return match openHandle(mode: successMode) {
    Err(_) => 5,
    Ok(=handle) => closeHandle(handle) == 42 ? (match openHandle(mode: failureMode) {
      Err(code) => code == 2 ? 0 : 6,
      Ok(=unexpected) => {
        let closed = closeHandle(handle: unexpected)
        produce closed == 42 ? 7 : 8
      },
    }) : 9,
  }
}

export function main(): Int {
  let descriptor = checkDescriptor(successMode: 0, failureMode: 1)
  return descriptor == 0 ? checkHandle(successMode: 0, failureMode: 1) : descriptor
}
