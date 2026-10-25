// E0712: positional constructor payloads still have fixed arity.
export function main(): Int { return match Some() { None => 0, Some(value) => value } }
