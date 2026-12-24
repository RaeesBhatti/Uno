// E0423: an annotation states the dropped type when the value leaves it open.
function make<T>(): T {
  return panic("no value")
}

export function main(): Int {
  let _: Int = make()
  return 0
}
