import "file:../../src/lexer.uno" as lexer
import "uno:list" as list

export function main(): Int {
  let result = lexer.lex(source: "let value = 42\n")
  return list.length(of: result.tokens) == 6 ? 0 : 1
}
