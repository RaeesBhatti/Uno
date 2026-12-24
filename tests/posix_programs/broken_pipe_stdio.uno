// Runner closes inherited stdout before releasing the stdin gate.
import "posix:io" as io
import "uno:int" as int

extern "<errno.h>" for posix {
  constant "EPIPE" as brokenPipeCode: Int
}

export function main(): Int {
  match io.readStdin(maximumBytes: 1) {
    Ok(gate) => if (gate == "x") { produce void } else { produce panic("invalid stdio gate") },
    Err(error) => panic("stdio gate failed: " + error.message),
  }
  return match io.write(message: "x") {
    Ok(_) => 1,
    Err(error) => if (error.message == "write failed with errno " + int.toString(of: brokenPipeCode)) {
      produce 0
    } else {
      produce panic("stdout did not report EPIPE: " + error.message)
    },
  }
}
