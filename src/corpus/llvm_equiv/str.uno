import "uno:string"
export function main(): Int {
  let s = string.slice(of: "abcdef", from: 0, to: 2)
  if (s == "ab") {
    return 42
  } else {
    return 0
  }
}
