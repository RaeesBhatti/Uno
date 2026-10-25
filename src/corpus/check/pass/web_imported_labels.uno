import "file:../../../../packages/web/browser/app.uno"
import { type VNode } from "file:../../../../packages/web/browser/ui.uno"

export function bootScript(entryModule: String): VNode {
  return app.ssrBoot(entryModule, root: "#app")
}
