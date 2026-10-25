// E0011: empty type syntax is invalid in an extern return annotation.
extern "./incomplete-host.mjs" {
  function answer(seed: Int): Option<()>
}
