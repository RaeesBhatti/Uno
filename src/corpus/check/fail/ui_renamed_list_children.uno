import "file:../../../../packages/web/browser/ui.uno" as renderer
import { type VNode } from "file:../../../../packages/web/browser/ui.uno"

export function view(values: List<VNode>): VNode {
  return renderer.node(of: values)
}
