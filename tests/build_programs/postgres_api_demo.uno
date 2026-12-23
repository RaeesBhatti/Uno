import "pkg:postgres/client" as postgres

export function main(): Int {
  let invalidRejected = match postgres.config(
    host: "",
    port: 5432,
    user: "uno",
    password: "secret",
    database: "uno",
    timeoutMilliseconds: 5000,
  ) {
    Err(_) => true,
    Ok(_) => false,
  }
  if (!invalidRejected) {
    return 1
  }

  return match postgres.config(
    host: "127.0.0.1",
    port: 5432,
    user: "uno",
    password: "secret",
    database: "uno",
    timeoutMilliseconds: 5000,
  ) {
    Ok(_) => 0,
    Err(_) => 2,
  }
}
