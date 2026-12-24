// POSIX runtime names resolve by extern provenance, not local spelling.
import "posix:io"

// These names used to be selected as runtime primitives without provenance.
function print(message: String): Int {
  if (message == "local") { return 42 } else { return 1 }
}

function write(message: String): Int {
  if (message == "local") { return 0 } else { return 1 }
}

export function main(): Int {
  let localPrint = print(message: "local")
  let localWrite = write(message: "local")
  return match io.write(message: "") {
    Ok(_) => localPrint == 42 && localWrite == 0 ? 0 : 2,
    Err(_) => 3,
  }
}
