// Browser adapter for the canonical portable HTML tree. Application views
// can render on a native server and in the browser without a second template.
import "uno:html" as html
import { type Node, type HtmlError } from "uno:html"
import "file:./ui.uno" as ui
import { type VNode } from "file:./ui.uno"

/// Only the portable renderer's escaped output crosses the trusted-HTML seam.
/// Browser bindings can wrap this node in keyed or independently updated
/// regions using browser UI; transport, state and routing remain outside it.
export function node(of: Node): Result<VNode, HtmlError> {
  let rendered = try html.render(node: of)
  return Ok(ui.raw(trustedHtml: rendered))
}
