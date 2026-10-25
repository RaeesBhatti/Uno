// Native/web parity for named arguments through function composition.
function arrange(first: String, second: String, third: String, fourth: String, fifth: String): String {
  return first + second + third + fourth + fifth
}

function returned() {
  let captured = "prefix:"
  return (first: String, second: String, third: String, fourth: String, fifth: String) => captured + first + second + third + fourth + fifth
}

export function main(): Int {
  let reference = arrange
  let referenced = reference(fifth: "e", fourth: "d", third: "c", second: "b", first: "a")
  if (referenced != "abcde") { return 1 }
  let captured = "prefix:"
  let closure = (first: String, second: String, third: String, fourth: String, fifth: String) => captured + first + second + third + fourth + fifth
  let closed = closure(fifth: "e", fourth: "d", third: "c", second: "b", first: "a")
  if (closed != "prefix:abcde") { return 2 }
  let composed = returned()(fifth: "e", fourth: "d", third: "c", second: "b", first: "a")
  if (composed != "prefix:abcde") { return 3 }
  let holder = { run: closure }
  return if (holder.run(fifth: "e", fourth: "d", third: "c", second: "b", first: "a") == "prefix:abcde") { produce 0 } else { produce 4 }
}
