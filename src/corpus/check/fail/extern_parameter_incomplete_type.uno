// E0011: empty type syntax is invalid in an extern parameter annotation.
extern "./incomplete-host.mjs" {
  function answer(values: List<Option<()>>): Int
}
