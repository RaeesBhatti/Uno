function pick(a: Bool, b: Bool, c: Bool, d: Bool, e: Bool): Int { return ((a ? b : c) ? d : e) ? 1 : 0 }
export function main(): Int { return pick(a: true, b: true, c: false, d: false, e: true) }
