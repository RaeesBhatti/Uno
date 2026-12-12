type Fail =
  | Boom
  | Bust

type Pair =
  | Pair(left: Bool, right: Bool)

type Method =
  | Get
  | Post
  | Head
  | Delete

type Safe = { Get, Head } of Method

function result(value: Result<Option<Bool>, Fail>): Int {
  return match value {
    Ok(Some(true)) => 1,
    Ok(Some(false)) => 2,
    Ok(None) => 3,
    Err(Boom) => 4,
    Err(Bust) => 5,
  }
}

function pair(value: Pair): Int {
  return match value {
    Pair(left: true, right: _) => 1,
    Pair(left: false, right: true) => 2,
    Pair(left: false, right: false) => 3,
  }
}

function items(values: List<Bool>): Int {
  return match values | [] => 0 | [true, ..._] => 1 | [false] => 2 | [false, _, ..._] => 3
}

function safe(method: Safe): Int {
  return match method | Head => 2 | Get => 1
}

export function main(): Int {
  let a = result(value: Ok(None))
  let b = pair(value: Pair(left: false, right: false))
  let c = items(values: [false])
  let d = safe(method: Get)

  return a == 3 && b == 3 && c == 2 && d == 1 ? 0 : 1
}
