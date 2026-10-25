import "file:./protocol_provider.uno" as provider

export function main(): Int {
  // §4.1: a binder never reuses an imported module alias.
  let level = provider.level(value: 42)
  return if (level) { produce 0 } else { produce 1 }
}
