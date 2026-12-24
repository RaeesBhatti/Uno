// A C result declared `void` would escape R-NO-DISCARD, so the native build
// rejects it. A variadic function has no whole-prototype check to catch it.
extern "<stdio.h>" for posix {
  type "int" as Descriptor(value: Int)
  variadic function "dprintf" as show(descriptor: Descriptor, format: *String): void
}

export function main(): Int {
  let format = "text"
  show(descriptor: Descriptor(value: 1), format: *format)

  return 0
}
