let count = 0;
export function tick(label) {
  count += 1;
  console.log(`tick ${label} ${count}`);
  return count;
}
export function calls(unused) { return count; }
