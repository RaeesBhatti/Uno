export function main(): Int {
  let name = "VALUE"
  let actual = `\\n \` \${literal} ${name} \\t \` \${tail}`
  if (actual != "\\n ` ${literal} VALUE \\t ` ${tail}") { return 1 }
  return 0
}
