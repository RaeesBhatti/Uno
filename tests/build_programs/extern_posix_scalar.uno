function rawHostValue(value: Int): Int {
  return value
}

extern "./extern_posix_scalar.h" for posix implements {
  "uno_test_add_two" as rawHostValue
}

export function main(): Int {
  return rawHostValue(value: 40) == 42 ? 0 : 1
}
