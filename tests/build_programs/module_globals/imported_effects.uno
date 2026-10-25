import "file:./effects.uno" as effects

export function main(): Int {
  return if (effects.calls(unused: 0) == 3) { produce 0 } else { produce 1 }
}
