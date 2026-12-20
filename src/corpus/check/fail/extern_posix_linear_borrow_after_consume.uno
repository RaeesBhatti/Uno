extern "./host.h" for posix {
  type int as =Descriptor
  function "host_open" as open(): =Descriptor
  function "host_observe" as observe(descriptor: *=Descriptor): Int
  function "host_close" as close(descriptor: =Descriptor): Int
}

function main(): Int {
  let =descriptor = open()
  let closed = close(descriptor)
  let observed = observe(descriptor: *descriptor)
  if (observed == closed) {
    return 1
  }

  return 0
}
