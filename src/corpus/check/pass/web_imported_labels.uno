import "web:app"
import { type VNode } from "web:ui"

export function bootScript(entryModule: String): VNode {
  return app.ssrBoot(entryModule, root: "#app")
}
