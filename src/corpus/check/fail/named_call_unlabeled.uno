// E0711: a supplied unlabeled value is distinct from an omitted argument.
function identity(value: Int): Int { return value }
export function main(): Int { return identity(42) }
