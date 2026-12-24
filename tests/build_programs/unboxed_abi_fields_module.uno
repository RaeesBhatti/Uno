// The other half of `unboxed_abi_fields.uno`. `Pair` and `Tagged` repeat names
// that the importing module declares with different layouts.
import "uno:string" as string

export type Size = Size(width: Int, height: Int)
export type PanelState =
  | Open
  | Shut

export type Panel = PanelOf(title: String, size: Size, state: PanelState, scale: Float)
export type Pair = Pair(second: String, first: Int)
export type Tagged =
  | Tagged(note: String, weight: Int)
  | Untagged

export function panel(title: String, width: Int): Panel {
  return PanelOf(title: title + "!", size: Size(width: width, height: 7), state: width > 3 ? Open : Shut, scale: 0.5)
}

export function pair(first: Int): Pair {
  return Pair(second: "s" + inspect(first), first: first)
}

export function tagged(weight: Int): Tagged {
  return Tagged(note: "n" + inspect(weight), weight: weight)
}

export function untagged(): Tagged {
  return Untagged
}

/// Every word kind in one signature, with enough operands to reach the stack.
export function mixed(a: Int, label: String, b: PanelState, c: Float, d: Int, e: Int, f: Int, g: Int, h: Int, tail: String, i: PanelState, j: Float): String {
  return inspect([a, d, e, f, g, h]) + label + inspect([b, i]) + inspect([c, j]) + tail
}

export function clamp(value: Int, low: Int, high: Int): Int {
  return value < low ? low : (value > high ? high : value)
}

export function has(text: String, atLeast: Int): Bool {
  return string.length(of: text) >= atLeast
}

export function pick(state: PanelState, left: Float, right: Float): Float {
  return state == Open ? left : right
}
