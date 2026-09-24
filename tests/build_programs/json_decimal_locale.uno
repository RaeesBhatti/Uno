import "uno:json_value" as json
import { JsonFloat } from "uno:json_value"

function setCommaNumericLocale(unused: Int): Int {
  return unused
}

extern "./json_decimal_locale.h" for posix implements {
  "uno_test_set_comma_numeric_locale" as setCommaNumericLocale
}

export function main(): Int {
  // Minimal containers may not install any comma-decimal locale. In that
  // environment this platform regression is inapplicable rather than failed.
  if (setCommaNumericLocale(unused: 0) == 0) {
    return 42
  }
  let dot = match json.parse(source: "1.5") {
    Ok(JsonFloat(value)) => if (value == 1.5) { produce 1 } else { produce 0 },
    _ => 0,
  }
  let commaRejected = match json.parse(source: "1,5") {
    Err(_) => 1,
    Ok(_) => 0,
  }
  return if (dot == 1 && commaRejected == 1) { produce 42 } else { produce 1 }
}
