extern "./host.h" for posix {
  type int as =Descriptor
  function "host_open" as open(): =Descriptor
  function "host_observe" as observe(descriptor: *=Descriptor): Int
  function "host_close" as close(descriptor: =Descriptor): Int
}

function main(): Int {
  let =descriptor = open()
  let observed = observe(descriptor: *descriptor atBytes 4)
  let closed = close(descriptor)

  return observed == closed ? 1 : 0
}
