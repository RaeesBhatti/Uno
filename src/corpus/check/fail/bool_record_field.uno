type User =
  | User(name: String, verified: Bool)

export function main(): Int {
  let user = User(name: "a", verified: true)
  return user.verified && user.name == "a" ? 0 : 1
}
