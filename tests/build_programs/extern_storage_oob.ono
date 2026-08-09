extern "<stdint.h>" for posix {
  type "uint32_t" as Word(value: Int)
  storage "uint32_t" array as =Words {
    zeroed as make(capacity: Int): =Words
    get index as get(of: *Words, index: Int): Word
    set index as set(of: *Words, index: Int, value: Word): void
    end as finish(of: =Words): void
  }
}

function main(): Int {
  let =words = make(capacity: 1)
  let answer = get(of: *words, index: 1).value
  finish(of: words)

  return answer
}
