// R-STD-UNO: polymorphic extern members for portable stdlib shims.
extern "m" {
  function id<T>(x: T): T
  function map<T, U>(of: List<T>, transform: (T) => U): List<U>
}
