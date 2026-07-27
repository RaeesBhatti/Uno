export function get(name) {
  const v = process.env[String(name)];
  if (v === undefined || v === null) {
    return { tag: "None" };
  }
  return { tag: "Some", value: String(v) };
}
