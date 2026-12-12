export let read: () => Int = () => later

let later: Int = 1

export function main(): Int {
  return read() == 1 ? 0 : 1
}
