import "file:./$uno$protocol$fixture.uno" as dependency
export function main(): Int { return dependency.value(input: 3) }
