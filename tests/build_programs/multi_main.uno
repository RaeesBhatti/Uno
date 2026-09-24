// Multi-file: helper.uno is imported via a path.
import "file:./helper.uno"
import "uno:log"

export function main(): Int {
  if (!match helper.double(of: 21) {
    Ok(n) => n == 42,
    Err(e) => {
      e
      produce false
    },
  }) {
    panic("assertion failed")
  }

  log.info(message: "multi ok")
  return 0
}
