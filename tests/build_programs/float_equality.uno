// `-0.0 == 0.0` on every target, alone and inside other values.
import "uno:list"

type Level = Level(value: Float)

type Same = | Same | Different

function scalar(a: Float, b: Float): Same {
  return a == b ? Same : Different
}

function nested(a: Float, b: Float): Same {
  return [Some(Level(value: a))] == [Some(Level(value: b))] ? Same : Different
}

function found(a: Float, b: Float): Same {
  return match list.find(in: [a], item: b) { Some(_) => Same, None => Different }
}

export function main(): Int {
  if (scalar(a: 0.0, b: -0.0) != Same) { return 1 }
  if (nested(a: 0.0, b: -0.0) != Same) { return 2 }
  if (found(a: 0.0, b: -0.0) != Same) { return 3 }
  if (scalar(a: 0.0, b: 1.0) != Different) { return 4 }
  if (nested(a: 0.0, b: 1.0) != Different) { return 5 }
  return found(a: 0.0, b: 1.0) == Different ? 0 : 6
}
