// () => Int is a complete function type; its empty parameter list is valid.
export function main(): Int {
  let answer: () => Int = () => 7
  return answer()
}
