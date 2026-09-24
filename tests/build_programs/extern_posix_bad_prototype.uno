extern "./extern_posix_bad_prototype.h" for posix {
  function "uno_test_wrong_width" as wrongWidth(value: Int): Int
}

export function main(): Int {
  return wrongWidth(value: 1)
}
