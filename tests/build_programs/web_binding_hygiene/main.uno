import "file:./provider.uno" as provider
import "uno:log"

type TestFailure = TestFailure(message: String)

type Pair = Pair(value: Int, marker: Int)
type Special = Special(constructor: String, value: Int)

function cents(value: Int): Int { return value }
function select(first: Int, second: Int): Int {
  return second == 0 ? first : second
}
function parameter(value: Int): Int {
  let nested = if (value > 0) {
    let value = value
    let capture = () => value
    produce capture()
  } else { produce 0 }
  return nested
}
function pattern(): Int {
  let Pair(value: cents, marker: marker) = Pair(value: cents(value: 42), marker: 0)
  return marker == 0 ? cents : marker
}
function imported(): Int {
  let provided = provider.value()
  return provided
}
function recursion(remaining: Int, sum: Int): Int {
  return if (remaining > 0) {
    produce recursion(sum: match sum + 1 { Ok(value) => value, Err(_) => 0 },
      remaining: match remaining - 1 { Ok(value) => value, Err(_) => 0 })
  } else { produce sum }
}
function shadowSelf(recursion: (value: Int) => Int): Int { return recursion(value: 42) }

function checks(): Result<Int, TestFailure> {
  let cents = cents(value: 42)
  let value = parameter(value: cents)
  let capture = (value: Int) => if (value > 0) {
    let value = value
    produce value
  } else { produce 0 }
  let special = Special(constructor: "payload", value: value)
  let reversed = provider.class(secondary: 0, class: value)
  let first = provider.delete(value: reversed)
  let punned = select(second: 0, first)
  let second = first
  let selfShadow = shadowSelf(recursion: (value: Int) => value)
  if (second == 42 && punned == 42 && provider.default == 42 && imported() == 42
    && pattern() == 42 && capture(value: 42) == 42 && special.constructor == "payload" && special.value == 42
    && recursion(remaining: 10000, sum: 0) == 10000 && selfShadow == 42) {
    return Ok(0)
  }
  return Err(TestFailure(message: "web lexical binding identities or payload fields were not preserved"))
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
