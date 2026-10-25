import "file:./protocol_provider.uno"

export function main(): Int {
  let protocol_provider = protocol_provider.level(value: 42)
  return if (protocol_provider) { produce 0 } else { produce 1 }
}
