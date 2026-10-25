// Empty parameter lists, declared generics and explicit void are complete types.
extern "./complete-host.mjs" {
  function clock(): Int
  function identity<T>(value: T): T
  function notify(value: Int): void
}
