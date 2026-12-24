let answer = 7
let packet = { value: answer }
let answers = [packet.value]
export function main(): Int {
  let local = packet.value
  return answers == [local] ? local : 0
}
