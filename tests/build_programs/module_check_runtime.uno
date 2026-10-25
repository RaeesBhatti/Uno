// The compiler-private batch executor must run managed Uno code safely on
// pthreads, preserve input order, and return only after every result exists.
type WorkResult = WorkResult(index: Int, label: String)

extern "rt:compiler/module_check" {
  function run(
    jobs: List<Int>,
    operation: (job: Int) => WorkResult,
    lanes: Int,
  ): Result<List<WorkResult>, Int>
}

function perform(index: Int): WorkResult {
  return WorkResult(index: index, label: "job-" + inspect(index))
}

export function main(): Int {
  return match run(
    jobs: [0, 1, 2, 3, 4, 5, 6, 7],
    operation: perform,
    lanes: 4,
  ) {
    Ok([
      WorkResult(0, "job-0"),
      WorkResult(1, "job-1"),
      WorkResult(2, "job-2"),
      WorkResult(3, "job-3"),
      WorkResult(4, "job-4"),
      WorkResult(5, "job-5"),
      WorkResult(6, "job-6"),
      WorkResult(7, "job-7"),
    ]) => 42,
    Ok(_) => 1,
    Err(_) => 2,
  }
}
