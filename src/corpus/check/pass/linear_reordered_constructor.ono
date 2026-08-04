// Shape-constructor fields may be supplied in label order without losing ownership types.
type =File = File(fd: Int)
type =Held = Held(file: =File, seed: Int)

function main(): Int {
  let =file = File(fd: 1)
  let =held = Held(seed: 41, file: file)
  let Held(=inner, seed) = held
  let File(fd) = inner
  return if (fd == seed) {
    produce seed
  } else {
    produce seed
  }
}
