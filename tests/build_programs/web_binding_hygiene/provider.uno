export function value(): Int { return 42 }
export function delete(value: Int): Int { return value }
export function class(class: Int, secondary: Int): Int {
  return secondary == 0 ? class : secondary
}
export let default: Int = 42
