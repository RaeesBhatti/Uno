function wrapper(unused: Int): Int {
  unused
  let resp = try await http.get(url: "/api/users")
  let resp = try await http.get(url: "/api/users") |> result.mapErr(to: tag)
  let t2 = http.get(url: "/api/users") |> task.mapErr(to: tag) // transform the PENDING task

  return 0
}
