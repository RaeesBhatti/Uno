// An adopted byte owner must remain alive through every aggregate shape that
// will participate in the public ARC activation, then return all accounting
// when the outer closure is released.
extern "rt:compiler/arc" {
  function aggregateRetentionProbe as rawAggregateRetentionProbe(
    unused: Int,
  ): Int
}

export function main(): Int {
  return rawAggregateRetentionProbe(unused: 0)
}
