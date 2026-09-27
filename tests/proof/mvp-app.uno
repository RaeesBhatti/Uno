export type Switch = On | Off

export function toggle(value: Switch): Switch {
  return match value {
    On => Off,
    Off => On,
  }
}

export type Chain = End | Link(rest: Chain)

export function drain(value: Chain): Chain {
  return match value {
    End => End,
    Link(rest) => drain(value: rest),
  }
}

export type Flips = Done | Flip(rest: Flips)

export function replay(state: Switch, flips: Flips): Switch {
  return match flips {
    Done => state,
    Flip(rest) => replay(state: toggle(value: state), flips: rest),
  }
}

export function main(): Int {
  return 0
}
