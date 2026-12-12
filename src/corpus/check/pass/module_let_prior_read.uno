let greeting = "hello"

function message() {
  return greeting
}

export function main(): Int {
  return message() == "hello" ? 0 : 1
}
