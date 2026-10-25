// E0713: extra constructor payloads cannot be discarded during lowering.
export function main(): Int { return match Some(1, 2) { None => 0, Some(value) => value } }
