import "pkg:web/browser/app"
import { type VNode } from "pkg:web/browser/ui"

export function bootScript(entryModule: String): VNode {
  return app.ssrBoot(entryModule, root: "#app")
}
