function dollar(name: String): String { return `cost: \${missing}; ${name}` }
function tick(name: String): String { return `a\`b ${name}` }
function slash(name: String): String { return `a\\nb ${name}` }

export function main(): Int {
  if (dollar(name: "VALUE") != "cost: ${missing}; VALUE") { return 1 }
  if (tick(name: "VALUE") != "a`b VALUE") { return 2 }
  if (slash(name: "VALUE") != "a\\nb VALUE") { return 3 }
  return 0
}
