export function store(f: () => Int): List<() => Int> {
  return [f]
}
