let coalesceLeft = (a ?? b) ?? c
let coalesceRight = a ?? (b ?? c)
let equalityRight = a == (b < c)
let orderingRight = a < (b == c)
let nestedCondition = (a ? b : c) ? d : e
let unaryField = (!a).field
let tryField = (try a).field
let pipeThen = a ? b |> f : c
let returnOperand = (return a) + b
let produceOperand = (produce a) + b
