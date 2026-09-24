import "uno:log"

type Box = Box(value: Int)

export function main(): Int {
  let Box(value) = Box(value: 42)
  if (!(value == 42)) {
    panic("constructor let-pattern did not bind its payload")
  }

  log.info(message: "let constructor pattern ok")
  return 0
}
