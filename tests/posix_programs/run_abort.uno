import "posix:process"

export function main(): Int {
  return process.abort(reason: "runner abort propagation")
}
