extern "./host.h" for posix {
  function "host_name" as name(unused: Int): String
}

export function main(): Int {
  return name(unused: 0) == "" ? 1 : 0
}
