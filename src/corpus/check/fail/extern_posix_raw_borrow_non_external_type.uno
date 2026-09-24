extern "./host.h" for posix {
  function "host_read" as read(destination: *Int): Int
}

function main(): Int {
  let destination = 0
  return read(destination: *destination)
}
