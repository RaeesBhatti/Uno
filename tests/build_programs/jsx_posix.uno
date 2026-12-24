import "uno:html" as ui
import { type Node, Prop } from "uno:html"

function greeting(name: String): Node {
  return <p class="hello" data-name={name}>Hello ${ui.text(of: name)}</p>
}

export function main(): Int {
  let tree = <main id="app">${greeting(name: "<&")}</main>
  return if (
    ui.render(node: tree)
      == Ok("<main id=\"app\"><p class=\"hello\" data-name=\"&lt;&amp;\">Hello &lt;&amp;</p></main>")
  ) {
    produce 0
  } else {
    produce 1
  }
}
