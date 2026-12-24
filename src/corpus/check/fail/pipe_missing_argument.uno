// E0712: the pipe fills exactly the first declared slot.
function choose(first: Int, second: Int): Int { return first == second ? first : second }
export function main(): Int { return 1 |> choose }
