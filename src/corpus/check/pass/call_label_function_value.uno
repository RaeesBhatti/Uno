// R-CALL-LABELS: function values are called with labels. A labeled function
// type names them; a lambda passed where one is expected may name its own
// parameters differently; an unlabeled annotation takes the lambda's labels.
function apply(step: (value: Int) => Int, start: Int): Int {
  return step(value: start)
}

type Handlers = Handlers(double: (amount: Int) => Int)

export function main(): Int {
  let identity: (Int) => Int = (value) => value
  let viaLambda = apply(step: (n: Int) => match n + 1 { Ok(v) => v, Err(_) => 0 }, start: identity(value: 1))
  let handlers = Handlers(double: (x: Int) => match x * 2 { Ok(v) => v, Err(_) => 0 })
  let doubled = handlers.double(amount: viaLambda)
  let named = apply(step: identity, start: doubled)
  return if (named == 4) { produce 0 } else { produce 1 }
}
