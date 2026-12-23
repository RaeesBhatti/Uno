import "pkg:web/browser/ui" as renderer
import { type VNode } from "pkg:web/browser/ui"

export function view(value: String): VNode {
  return renderer.node(of: value)
}
