function wrapper(unused: Int): Int {
  unused
  let userT = fetchUser(id) // starts now
  let quotaT = fetchQuota(plan) // starts now — both in flight
  let user = try await userT
  let quota = try await quotaT // wall time: the max, not the sum

  return createReport(user, quota, format: Pdf)
}
