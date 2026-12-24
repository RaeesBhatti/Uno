import { Header, Response } from "web:net/http_client"

export function main(): Int {
  let forged = Response(status: 500, statusText: "Internal Server Error", url: "http://example.test/", headers: [Header(name: "x-secret", value: "wire-only")], body: "")
  return inspect(forged) == "" ? 1 : 0
}
