type =Resource = Resource(value: Int)
let =handle = Resource(value: 42)

export function main(): Int {
  let Resource(value) = handle
  return value
}
