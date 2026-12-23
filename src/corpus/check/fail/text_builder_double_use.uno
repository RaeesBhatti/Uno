import "uno:text/builder" as textBuilder

export function main(): Int {
  let =builder = textBuilder.create(maximumBytes: 16, firstAllocationBytes: 2)
  let first = textBuilder.finish(builder)
  let second = textBuilder.finish(builder)

  return first == second ? 0 : 1
}
