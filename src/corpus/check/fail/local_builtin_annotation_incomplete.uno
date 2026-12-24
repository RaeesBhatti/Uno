// E0311: a bare builtin List annotation converts to List<THole>.
export function wrong(): List<String> {
  let answers: List = [7]
  return answers
}
