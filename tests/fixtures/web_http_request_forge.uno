import { Header, GetRequest } from "web:net/http_client"

export function main(): Int {
  let forged = GetRequest(url: "http://example.test/", headers: [Header(name: "x-secret", value: "wire-only")])
  forged
  return 0
}
