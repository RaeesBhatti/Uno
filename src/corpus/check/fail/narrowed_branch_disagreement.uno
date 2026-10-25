// E0401: in a `Some(now)` arm, `candidate` is its narrowed payload, not the
// source Option. An unannotated binding gives the branches no expected type,
// so they must agree; mixing the payload with `best` was once accepted and
// lowered into a runtime non-exhaustive match.
type Bounds = Bounds(start: Int, end: Int)

function choose(candidate: Option<Bounds>, best: Option<Bounds>): Option<Bounds> {
  let next = match candidate {
    None => best,
    Some(now) => match best {
      None => candidate,
      Some(old) => if (now.start >= old.start) { produce candidate } else { produce best },
    },
  }
  return next
}

export function main(): Int {
  return match choose(candidate: Some(Bounds(start: 1, end: 9)), best: None) {
    Some(found) => found.end,
    None => 0,
  }
}
