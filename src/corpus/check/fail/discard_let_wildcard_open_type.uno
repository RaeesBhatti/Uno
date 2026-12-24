// E0423: an annotation states the dropped type when the value leaves it open.
import "posix:process"

function make<T>(): T {
  return process.exit(code: 1)
}

export function main(): Int {
  let _: Int = make()
  return 0
}
