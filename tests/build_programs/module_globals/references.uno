import "uno:int" as int

extern "./references_host.h" for posix {
  function "uno_test_magnitude" as hostAbs(of: Int): Int
}
extern "rt:compiler/int" {
  function add as hostAdd(left: Int, right: Int): Result<Int, ArithError>
}

let foreign = hostAbs
let intrinsic = hostAdd
let declared = int.toString

function foreignTail(of: Int): Int { return foreign(of) }
function intrinsicTail(left: Int, right: Int): Result<Int, ArithError> {
  return intrinsic(left, right)
}
function declaredTail(of: Int): String { return declared(of) }

export function main(): Int {
  let borrowed = foreign(of: -42)
  let owned = foreignTail(of: -42)
  let added = intrinsicTail(left: 40, right: 2)
  let rendered = declaredTail(of: 42)
  return if (borrowed == 42 && owned == 42 && added == Ok(42) && rendered == "42") {
    produce 0
  } else {
    produce 1
  }
}
