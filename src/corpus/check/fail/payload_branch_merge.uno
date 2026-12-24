type Switch =
  | On
  | Off

export function run(value: Option<Int>, choose: Switch): Int {
  if (choose == On) { if (value) { return value } }
  return value
}
