// R-LINEAR: destructuring match/let consumes the outer linear value;
// payload fields carry their own linearity.
type =File = File(fd: Int)
type =Pair = Pair(left: =File, right: Int)

function close(file: =File, seed: Int): Int {
  let File(fd) = file
  return if (fd < 0) {
    produce seed
  } else {
    produce seed
  }
}

function split(p: =Pair, seed: Int): Int {
  let Pair(=left, right) = p
  let n = close(file: left, seed: seed)
  return if (right == 0) {
    produce n
  } else {
    produce n
  }
}
