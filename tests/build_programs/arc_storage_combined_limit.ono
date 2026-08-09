// The storage allocation and ARC graph are individually below 130 bytes, but
// together exceed it. A shared compiler-owned budget must reject the ARC
// parent allocation while the storage remains live.
extern "<stdint.h>" for posix {
  type "uint32_t" as HostWord(value: Int)

  storage "uint32_t" array as =WordSchedule {
    zeroed as allocateWords(capacity: Int): =WordSchedule
    get index as readWord(of: *WordSchedule, index: Int): HostWord
    set index as writeWord(
      of: *WordSchedule,
      index: Int,
      value: HostWord,
    ): void
    end as releaseWords(of: =WordSchedule): void
  }
}

extern "rt:compiler/arc" {
  function probe as rawProbe(unused: Int): Int
}

export function main(): Int {
  let =words = allocateWords(capacity: 8)
  let result = rawProbe(unused: 0)
  releaseWords(of: words)
  return result
}
