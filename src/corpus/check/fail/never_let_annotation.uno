import "posix:process"

export function main(): Int {
  let value: Never = process.exit(code: 1)
  return value
}
