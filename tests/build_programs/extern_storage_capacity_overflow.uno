extern "<stdint.h>" for posix {
  storage "char[4096]" array as =Words {
    zeroed as make(capacity: Int): =Words
    end as finish(of: =Words): void
  }
}

function main(): Int {
  let =words = make(capacity: 9007199254740991)
  finish(of: words)

  return 0
}
