// E0311: an explicit private module annotation must retain its element type.
let answers: List = [7]
export function wrong(seed: Int): List<String> {
  seed
  return answers
}
