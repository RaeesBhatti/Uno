// A record literal stores its fields, so a `Bool` field loses its meaning too.
export function main(): Int {
  let data = { flag: true }
  return data.flag ? 0 : 1
}
