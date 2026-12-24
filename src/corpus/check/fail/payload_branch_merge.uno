export function run(value: Option<Int>, choose: Bool): Int {
  if (choose) { if (value) { return value } }
  return value
}
