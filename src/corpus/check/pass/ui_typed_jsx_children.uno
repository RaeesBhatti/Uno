import "pkg:web/browser/ui"
import { type VNode } from "pkg:web/browser/ui"

export function view(value: String): VNode {
  return <p>${ui.text(of: value)}</p>
}
