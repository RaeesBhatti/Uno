// Pressure fixture: the input is supplied through stdin so generation cost is
// not attributed to the parser. It intentionally keeps the decoded tree and
// encoded result live together until `main` returns.
import "uno:json_value" as json
import "posix:io" as io

export function main(): Int {
  return match io.readStdin(maximumBytes: 67108864) {
    Err(_) => 2,
    Ok(source) => match json.parse(source: source) {
      Err(_) => 3,
      Ok(value) => match json.stringify(value: value) {
        Err(_) => 4,
        Ok(_) => 0,
      },
    },
  }
}
