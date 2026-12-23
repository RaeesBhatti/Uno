import "pkg:web/browser/ui" as renderer
import { type VNode } from "pkg:web/browser/ui"

export function view(values: List<VNode>): VNode {
  return renderer.node(of: values)
}
