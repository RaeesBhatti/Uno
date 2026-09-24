// POSIX abort terminates without returning.
import "posix:process"

export function main(): Never {
  return process.abort(reason: "POSIX abort fixture")
}
