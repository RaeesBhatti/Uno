export function main(): Int {
  return match None ?? 42 | 42 => 0 | _ => 1
}
