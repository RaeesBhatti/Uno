import "uno:list"
import "uno:result"

type PipelineError =
  | PipelineError(message: String)

function source(unused: Int): Result<Option<String>, ArithError> {
  return unused == 0 ? Ok(Some("ready")) : Ok(None)
}

function describe(error: ArithError): PipelineError {
  return PipelineError(
    message: match error | Overflow => "overflow" | DivisionByZero => "division by zero",
  )
}

export function transform(values: List<Int>): Result<List<Int>, PipelineError> {
  let doubled: List<Int> = values |> list.map(transform: (value) => match value * 2 | Ok(product) => product | Err(_) => 0)
  let present: Option<String> = try source(unused: 0) |> result.mapErr(to: describe)
  if (present) {
    return Ok(doubled)
  }

  return Ok([])
}
