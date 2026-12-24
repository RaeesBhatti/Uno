export type Flag = Flag(state: Switch)

type Switch =
  | On
  | Off

export function toBool(of: Flag): Bool {
  return of.state == On
}

export type User = User(name: String)

export function toString(of: User): String {
  return of.name
}

export function main(): Int {
  let yes = Flag(state: On)
  let no = Flag(state: Off)
  let greeting = `hello ${User(name: "Uno")}`
  if (yes && !no && greeting == "hello Uno") {
    return 0
  } else {
    return 1
  }
}
