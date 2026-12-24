// Two `..._` rests in one pattern (one nested in a constructor) bind nothing;
// the web emitter once declared the same `const` twice (toolchain request R1).
import "uno:log"

type TestFailure = TestFailure(message: String)

type Item = | Group(members: List<Int>) | Leaf(value: Int)

function describe(items: List<Item>): Result<Int, TestFailure> {
  return Ok(match items {
    [] => 0,
    [Group([_, ..._]), ..._] => 1,
    [Group([]), ..._] => 2,
    [_, ...rest] => match (try describe(items: rest)) + 3 { Ok(value) => value, Err(_) => try Err(TestFailure(message: "count overflow")) },
  })
}

function checks(): Result<Int, TestFailure> {
  if ((try describe(items: [Group(members: [1, 2]), Leaf(value: 3)])) != 1) { return Ok(1) }
  if ((try describe(items: [Group(members: []), Leaf(value: 3)])) != 2) { return Ok(2) }
  if ((try describe(items: [Leaf(value: 3), Group(members: [4])])) != 4) { return Ok(3) }
  return Ok(0)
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
