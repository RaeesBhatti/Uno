// A type argument cannot carry `Bool` out of the module.
type Box<T> = Box(item: T)

export let wrapped: Box<Bool> = Box(item: true)
