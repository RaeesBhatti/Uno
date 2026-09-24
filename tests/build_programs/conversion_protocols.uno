export type Flag = Flag(on: Bool)

export function toBool(of: Flag): Bool {
  return of.on
}

export type User = User(name: String)

export function toString(of: User): String {
  return of.name
}

export function main(): Int {
  let yes = Flag(on: true)
  let no = Flag(on: false)
  let greeting = `hello ${User(name: "Uno")}`
  if (yes && !no && greeting == "hello Uno") {
    return 0
  } else {
    return 1
  }
}
