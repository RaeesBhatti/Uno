// R-CALL-LABELS: function values are called with labels in any written order;
// arguments reach the callee in the type's declaration order on every target.
type Circle = Circle(radius: Int, scale: Int)

function apply(run: (left: Int, right: Int) => Int): Int {
  return run(right: 2, left: 44)
}

export function main(): Int {
  let subtract = (left: Int, right: Int) => match left - right {
    Ok(v) => v,
    Err(_) => 0,
  }
  let make = Circle
  let Circle(radius, scale) = make(scale: 2, radius: 40)
  let sum = match radius + scale {
    Ok(v) => v,
    Err(_) => 0,
  }
  return if (apply(run: subtract) == 42 && subtract(right: 2, left: 44) == 42) {
    produce sum
  } else {
    produce 0
  }
}
