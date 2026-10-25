import "file:./protocol_provider.uno" as provider
import { type Level } from "file:./protocol_provider.uno"

function active(value: Level): Int { return if (value) { produce 42 } else { produce 0 } }
export function main(): Int {
  let value = provider.level(value: 42)
  return if (active(value: value) == 42) { produce 0 } else { produce 1 }
}
