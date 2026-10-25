function f(a: Bool, b: Int, c: Int): Int { return if (a == (b < c)) { produce 0 } else { produce 1 } }
export function main(): Int { return f(a: true, b: 1, c: 2) }
