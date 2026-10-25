import "posix:io"
import "uno:int"

extern "rt:compiler/module_check" {
  function availableProcessors as compilerProcessors(unused: Int): Result<Int, Int>
}

export function main(): Int {
  return match compilerProcessors(unused: 0) {
    Ok(count) => {
      io.print(message: int.toString(of: count))
      produce 0
    },
    Err(code) => {
      io.eprint(message: "compiler CPU capacity failed: " + int.toString(of: code))
      produce 2
    },
  }
}
