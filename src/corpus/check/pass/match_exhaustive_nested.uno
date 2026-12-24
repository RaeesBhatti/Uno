type Fail =
  | Boom
  | Bust

type Side =
  | Raised
  | Lowered

type Pair =
  | Pair(left: Side, right: Side)

type Method =
  | Get
  | Post
  | Head
  | Delete

type Safe = { Get, Head } of Method

function parse(count: Int): Result<Option<Bool>, Fail> {
  return count == 0 ? Ok(None) : count == 1 ? Err(Boom) : Ok(Some(count > 2))
}

function result(count: Int): Int {
  return match parse(count) {
    Ok(Some(true)) => 1,
    Ok(Some(false)) => 2,
    Ok(None) => 3,
    Err(Boom) => 4,
    Err(Bust) => 5,
  }
}

function pair(value: Pair): Int {
  return match value {
    Pair(left: Raised, right: _) => 1,
    Pair(left: Lowered, right: Raised) => 2,
    Pair(left: Lowered, right: Lowered) => 3,
  }
}

function items(count: Int): Int {
  return match [count > 0] | [] => 0 | [true, ..._] => 1 | [false] => 2 | [false, _, ..._] => 3
}

function safe(method: Safe): Int {
  return match method | Head => 2 | Get => 1
}

export function main(): Int {
  let a = result(count: 0)
  let b = pair(value: Pair(left: Lowered, right: Lowered))
  let c = items(count: 0)
  let d = safe(method: Get)

  return a == 3 && b == 3 && c == 2 && d == 1 ? 0 : 1
}
