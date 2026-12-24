// Runner closes inherited stdout before releasing the stdin gate.
import "posix:io" as io
import "uno:int" as int
import "uno:log"

type TestFailure = TestFailure(message: String)

extern "<errno.h>" for posix {
  constant "EPIPE" as brokenPipeCode: Int
}

function checks(): Result<Int, TestFailure> {
  match io.readStdin(maximumBytes: 1) {
    Ok(gate) => if (gate == "x") { produce void } else { produce try Err(TestFailure(message: "invalid stdio gate")) },
    Err(error) => try Err(TestFailure(message: "stdio gate failed: " + error.message)),
  }
  return Ok(match io.write(message: "x") {
    Ok(_) => 1,
    Err(error) => if (error.message == "write failed with errno " + int.toString(of: brokenPipeCode)) {
      produce 0
    } else {
      produce try Err(TestFailure(message: "stdout did not report EPIPE: " + error.message))
    },
  })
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
