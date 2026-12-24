// The rule reaches a `Bool` inside a nested literal and inside a type argument.
export function main(): Int {
  let data = { zip: { cached: Some(true) } }
  return data.zip.cached == None ? 1 : 0
}
