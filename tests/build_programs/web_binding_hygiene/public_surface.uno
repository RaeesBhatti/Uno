type Internal = Internal(value: Int)
export type Hidden = Hidden(private value: Int)
export type Public = Public(value: Int)

export function hidden(value: Int): Hidden { return Hidden(value: value) }
export function main(): Int {
  let inside = Internal(value: 42)
  let outside = hidden(value: inside.value)
  outside
  return 0
}

test "erased declaration" {
  return panic("ERASED_TEST_PANIC_42")
}
