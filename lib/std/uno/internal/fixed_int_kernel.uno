// Shared checked arithmetic for the fixed-width integer modules.
//
// Values cross this module as Ints only after their nominal module has
// established its range. Every operation checks its result before computing
// it, so an overflowing fixed-width operation never relies on wider host
// arithmetic or invokes overflowing Int arithmetic.

import { Overflow, DivisionByZero } from "uno:core"

/// Format any valid Int carrier without negating its minimum value. Fixed-width
/// modules reuse this after widening their nominal value, so decimal formatting
/// has no native-runtime route.
export function decimalString(of: Int): String {
  if (of == 0) {
    return "0"
  }

  let negative = of < 0
  let value = if (negative) {
    produce of
  } else {
    produce match 0 - of {
      Ok(result) => result,
      Err(_) => panic("Int decimal formatting invariant"),
    }
  }
  let digits = decimalDigits(value: value, suffix: "")
  return if (negative) { produce "-" + digits } else { produce digits }
}

function decimalDigits(value: Int, suffix: String): String {
  let divided = match value / 10 {
    Ok(result) => result,
    Err(_) => panic("Int decimal divisor invariant"),
  }
  let remainder = match value % 10 {
    Ok(result) => result,
    Err(_) => panic("Int decimal remainder invariant"),
  }
  let digit = digitString(of: match 0 - remainder {
    Ok(result) => result,
    Err(_) => panic("Int decimal digit invariant"),
  })
  let next = digit + suffix
  return if (divided == 0) {
    produce next
  } else {
    produce decimalDigits(value: divided, suffix: next)
  }
}

function digitString(of: Int): String {
  return if (of == 0) {
    produce "0"
  } else if (of == 1) {
    produce "1"
  } else if (of == 2) {
    produce "2"
  } else if (of == 3) {
    produce "3"
  } else if (of == 4) {
    produce "4"
  } else if (of == 5) {
    produce "5"
  } else if (of == 6) {
    produce "6"
  } else if (of == 7) {
    produce "7"
  } else if (of == 8) {
    produce "8"
  } else if (of == 9) {
    produce "9"
  } else {
    produce panic("Int decimal digit out of range")
  }
}

export function unsignedAdd(
  left: Int,
  right: Int,
  maximum: Int,
): Result<Int, ArithError> {
  let remaining = try maximum - right
  if (left > remaining) {
    return Err(Overflow)
  }

  return left + right
}

export function unsignedSub(left: Int, right: Int): Result<Int, ArithError> {
  if (left < right) {
    return Err(Overflow)
  }

  return left - right
}

export function unsignedMul(
  left: Int,
  right: Int,
  maximum: Int,
): Result<Int, ArithError> {
  if (left == 0 || right == 0) {
    return Ok(0)
  }

  let quotient = try maximum / right
  if (left > quotient) {
    return Err(Overflow)
  }

  return left * right
}

export function unsignedDiv(left: Int, right: Int): Result<Int, ArithError> {
  if (right == 0) {
    return Err(DivisionByZero)
  }

  return left / right
}

export function unsignedRem(left: Int, right: Int): Result<Int, ArithError> {
  if (right == 0) {
    return Err(DivisionByZero)
  }

  return left % right
}

export function unsignedNeg(of: Int): Result<Int, ArithError> {
  if (of == 0) {
    return Ok(0)
  }

  return Err(Overflow)
}

export function i32Add(left: Int, right: Int): Result<Int, ArithError> {
  if (right > 0) {
    let limit = try 2147483647 - right
    if (left > limit) {
      return Err(Overflow)
    }
  } else if (right < 0) {
    let limit = try -2147483648 - right
    if (left < limit) {
      return Err(Overflow)
    }
  }

  return left + right
}

export function i32Sub(left: Int, right: Int): Result<Int, ArithError> {
  if (right > 0) {
    let limit = try -2147483648 + right
    if (left < limit) {
      return Err(Overflow)
    }
  } else if (right < 0) {
    let limit = try 2147483647 + right
    if (left > limit) {
      return Err(Overflow)
    }
  }

  return left - right
}

export function i32Mul(left: Int, right: Int): Result<Int, ArithError> {
  if (left == 0 || right == 0) {
    return Ok(0)
  }

  if (left == -1) {
    if (right == -2147483648) {
      return Err(Overflow)
    }
    return 0 - right
  }

  if (right == -1) {
    if (left == -2147483648) {
      return Err(Overflow)
    }
    return 0 - left
  }

  if (left > 0) {
    if (right > 0) {
      let limit = try 2147483647 / right
      if (left > limit) {
        return Err(Overflow)
      }
    } else {
      let limit = try -2147483648 / left
      if (right < limit) {
        return Err(Overflow)
      }
    }
  } else if (right > 0) {
    let limit = try -2147483648 / right
    if (left < limit) {
      return Err(Overflow)
    }
  } else {
    let limit = try 2147483647 / right
    if (left < limit) {
      return Err(Overflow)
    }
  }

  return left * right
}

export function i32Div(left: Int, right: Int): Result<Int, ArithError> {
  if (right == 0) {
    return Err(DivisionByZero)
  }

  if (left == -2147483648 && right == -1) {
    return Err(Overflow)
  }

  return left / right
}

export function i32Rem(left: Int, right: Int): Result<Int, ArithError> {
  if (right == 0) {
    return Err(DivisionByZero)
  }

  // MIN % -1 is mathematically zero. Guard it because native signed
  // remainder shares the hardware division overflow edge.
  if (left == -2147483648 && right == -1) {
    return Ok(0)
  }

  return left % right
}

export function i32Neg(of: Int): Result<Int, ArithError> {
  if (of == -2147483648) {
    return Err(Overflow)
  }

  return 0 - of
}
