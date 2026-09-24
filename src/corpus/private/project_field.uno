import "file:./private_handle.uno" as handle

export function main(): Int {
  let value = handle.create(raw: 1)
  return value.raw
}
