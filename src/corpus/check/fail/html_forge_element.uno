import { El, Prop } from "uno:html"

export function main(): Int {
  let forged = El(
    name: "button",
    props: [Prop(name: "x=\"\" onclick", value: "alert(1)")],
    children: [],
  )
  return inspect(forged) == "" ? 1 : 0
}
