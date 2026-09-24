// Float text and JSON numbers are wire values, so the POSIX and web targets
// must use the same shortest finite representation and exponent thresholds.

import "uno:float" as float
import "uno:json_value" as json
import { JsonFloat } from "uno:json_value"

export function main(): Int {
  let exact = float.toString(of: 0.1) == "0.1"
    && float.toString(of: -0.0) == "0"
    && float.toString(of: 1e-6) == "0.000001"
    && float.toString(of: 1e-7) == "1e-7"
    && float.toString(of: 1e20) == "100000000000000000000"
    && float.toString(of: 1e21) == "1e+21"
    && float.toString(of: 1.2345678901234567) == "1.2345678901234567"
    && match json.stringify(value: JsonFloat(0.1)) { Ok("0.1") => true, _ => false }
  if (exact) { return 0 } else { return 1 }
}
