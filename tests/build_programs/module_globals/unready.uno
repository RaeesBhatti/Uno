function observeLater(): Int { return later }
let first = observeLater()
let later = 42

export function main(): Int { return first }
