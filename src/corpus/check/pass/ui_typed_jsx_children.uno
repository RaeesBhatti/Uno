import "file:../../../../packages/web/browser/ui.uno"
import { type VNode } from "file:../../../../packages/web/browser/ui.uno"

export function view(value: String): VNode {
  return <p>${ui.text(of: value)}</p>
}
