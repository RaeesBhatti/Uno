type Failure =
  | Failure(message: String)

async function load(retry: Bool): AsyncResult<Int, Failure> {
  return retry ? Ok(1) : Err(Failure(message: "once"))
}

export async function main(): AsyncResult<Int, Failure> {
  return await load(retry: true)
}
