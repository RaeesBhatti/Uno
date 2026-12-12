type Ok =
  | Ok2(value: Int)

function read(wrapper: Ok): Int {
  return wrapper.value
}

export function main(): Int {
  return read(wrapper: Ok2(value: 1))
}
