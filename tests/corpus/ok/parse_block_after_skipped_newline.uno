// R-M2-37 / §1.5: block `{` after a skipped newline in Skip contexts
// (call args, match-arm bodies). `{` is consumed in ambient mode so the
// pending Newline does not surface under Keep.
let x = f({ 0 })
let y = match v {
  _ => { 0 },
}
