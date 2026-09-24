// §2.4: a line ending before a continuation token joins with the next —
// the wrapped pipeline and the trailing-operator forms must lex to a
// single logical construct (Newline runs suppressed).
let names = users |> list.filter(isActive) |> list.map(getName) |> list.sort

let total = first + second + third

let label = emp?.manager?.name ?? "no manager"
