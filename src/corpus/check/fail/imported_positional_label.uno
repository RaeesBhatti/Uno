import "pkg:web/browser/reactive"

export function invalidStore(model: Int): void {
  let state = reactive.store(model)
  return match inspect(state) | "" => void | _ => void
}
