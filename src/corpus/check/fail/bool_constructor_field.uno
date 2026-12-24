type Door =
  | Wall
  | Door(open: Bool)

function code(door: Door): Int {
  return match door | Wall => 0 | Door(open: _) => 1
}

export function main(): Int {
  return code(door: Wall)
}
