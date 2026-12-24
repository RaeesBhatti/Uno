export function clear(storage, count) {
  storage.bytes.fill(0, 0, count);
  return storage;
}
