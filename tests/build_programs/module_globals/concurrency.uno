import "uno:identity" as identity
import { type Identity, SameIdentity, DifferentIdentity } from "uno:identity"
import "posix:process"
import "posix:io"

/// Report a failed expectation and end the test program with status 1.
function fail(message: String): Never {
  io.eprint(message: message)
  return process.exit(code: 1)
}

extern "./counter.h" for posix {
  function "uno_probe_tick" as tick(label: Int): Int
  function "uno_probe_calls" as calls(unused: Int): Int
}
extern "rt:compiler/module_check" {
  function run(
    jobs: List<Int>,
    operation: (job: Int) => Int,
    lanes: Int,
  ): Result<List<Int>, Int>
}

type Token = Token(identity: Identity, text: String)

function createToken(): Token {
  if (tick(label: 40) < 0) {
    return fail(message: "module initializer probe failed")
  }
  return Token(identity: identity.fresh(), text: "shared process root")
}

let token = createToken()

function read(job: Int): Int {
  let Token(first, text) = token
  let Token(second, sameText) = token
  return match identity.compare(left: first, right: second) {
    SameIdentity => if (text == "shared process root" && sameText == text && job > 0) { produce 1 } else { produce 0 },
    DifferentIdentity => 0,
  }
}

export function main(): Int {
  let outcomes = run(jobs: [1, 2, 3, 4, 5, 6, 7, 8], operation: read, lanes: 4)
  return match outcomes {
    Ok(values) => if (values == [1, 1, 1, 1, 1, 1, 1, 1] && calls(unused: 0) == 1) { produce 0 } else { produce 1 },
    Err(code) => code,
  }
}
