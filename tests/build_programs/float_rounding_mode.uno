// A host library may leave the thread rounding upward. Decimal text and values
// are still those of round-to-nearest, and the host's mode survives the call.

import "uno:float" as float
import "uno:json_value" as json
import { JsonFloat } from "uno:json_value"
import "uno:log"

extern "<fenv.h>" for posix {
  type "int" as Mode(value: Int)
  constant "FE_TONEAREST" as nearest: Mode
  constant "FE_UPWARD" as upward: Mode
  constant "FE_DOWNWARD" as downward: Mode
  constant "FE_TOWARDZERO" as towardZero: Mode
  function "fegetround" as selected(): Mode
  function "fesetround" as select(mode: Mode): Mode
}

type Outcome =
  | Nearest
  | FollowedHost

function textAndValues(): Outcome {
  let negated = match json.stringify(value: JsonFloat(-2.5e-7)) { Ok("-2.5e-7") => true, _ => false }
  let written = match json.stringify(value: JsonFloat(0.1)) { Ok("0.1") => true, _ => false }
  // The first two decimals are one division; the last goes through the C library.
  let shortDecimal = match json.parse(source: "0.1") { Ok(JsonFloat(value)) => value == 0.1, _ => false }
  let scaled = match json.parse(source: "-12345.6789") { Ok(JsonFloat(value)) => value == -12345.6789, _ => false }
  let longDecimal = match json.parse(source: "0.30000000000000004441") { Ok(JsonFloat(value)) => value == 0.30000000000000004, _ => false }
  let parsed = match float.parseFiniteDecimal(source: "0.1", from: 0, to: 3) { Some(value) => value == 0.1, None => false }
  let exact = float.toString(of: 0.1) == "0.1"
    && float.toString(of: -0.1) == "-0.1"
    && float.toString(of: 1.2345678901234567) == "1.2345678901234567"
    && float.toString(of: 1.7976931348623157e308) == "1.7976931348623157e+308"
    && float.toString(of: 5e-324) == "5e-324"
    && written && negated && shortDecimal && scaled && longDecimal && parsed
  return exact ? Nearest : FollowedHost
}

function under(modes: List<Mode>): Outcome {
  return match modes {
    [] => Nearest,
    [mode, ...rest] => {
      let refused = select(mode: mode).value != 0
      let exact = textAndValues() == Nearest
      let kept = selected().value == mode.value
      let restored = select(mode: nearest).value == 0
      produce !refused && exact && kept && restored ? under(modes: rest) : FollowedHost
    },
  }
}

export function main(): Int {
  if (under(modes: [nearest, upward, downward, towardZero]) == Nearest) {
    return 0
  } else {
    log.error(message: "decimal conversion followed the host rounding mode")
    return 1
  }
}
