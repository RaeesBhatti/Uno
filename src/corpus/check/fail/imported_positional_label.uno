import "file:../../../../packages/web/browser/reactive.uno"

export function invalidStore(model: Int): void {
  let state = reactive.store(model)
  inspect(state)

  return void
}
