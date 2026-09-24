extern "./extern_posix_linear_scalar_borrow.h" for posix {
  type int as =Descriptor
  function "uno_test_descriptor_open" as open(): =Descriptor
  function "uno_test_descriptor_observe" as observe(descriptor: *=Descriptor): Int
  function "uno_test_descriptor_close" as close(descriptor: =Descriptor): Int
}

export function main(): Int {
  let =descriptor = open()
  let observed = observe(descriptor: *descriptor)
  let closed = close(descriptor)
  if (observed == 41 && closed == 42) {
    return 0
  }

  return 1
}
