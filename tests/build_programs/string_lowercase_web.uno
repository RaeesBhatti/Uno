import "uno:string" as string

export function lowercase(of: String): String {
  return string.toLowerCase(of: of)
}

export function main(): Int {
  return if (lowercase(of: "ABC ΟΣ İ") == "abc ος i\u{307}") { produce 0 } else { produce 1 }
}
