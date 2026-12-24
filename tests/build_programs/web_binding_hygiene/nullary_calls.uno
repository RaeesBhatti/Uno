type Choice = Empty | Payload(value: Int)

function zero(): Int { return 42 }
export function main(): Int {
  let optional = None()
  let empty = Empty()
  let payload = Payload(value: 42)
  return if (payload == Payload(value: 42) && optional == None && empty == Empty && zero() == 42) { produce 0 } else { produce 1 }
}
