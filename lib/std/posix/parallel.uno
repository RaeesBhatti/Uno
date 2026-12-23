// posix:parallel — synchronous, ordered batches over immutable Uno values.
//
// `map` starts threads for one batch. A `ThreadPool` keeps them for many.

import "uno:list" as list
import "posix:system" as system
import { type SystemError } from "posix:system"

extern "<errno.h>" for posix {
  constant "EINVAL" as invalidArgument: Int
}

extern "rt:compiler/module_check" {
  function availableProcessors as processorCount(unused: Int): Result<Int, Int>
  function run as runBatch<A, B>(
    jobs: List<A>,
    operation: (item: A) => B,
    lanes: Int,
  ): Result<List<B>, Int>
}

type PoolRepresentation = PoolRepresentation
type PoolState = { PoolRepresentation } of PoolRepresentation

extern "rt:posix/concurrency" {
  function poolOpen(workers: Int): Result<PoolState, Int>
  function poolMap<A, B>(
    pool: PoolState,
    items: List<A>,
    run: (item: A) => B,
  ): Result<List<B>, Int>
  function poolClose(pool: PoolState): Result<void, Int>
}

/// Number of processors available to this thread (Linux affinity mask, or
/// online CPUs on other hosts). This does not account for CPU time quotas.
export function availableProcessors(): Result<Int, SystemError> {
  return match processorCount(unused: 0) {
    Ok(count) => Ok(count),
    Err(code) => Err(system.fromHostErrno(
      operation: "parallel.availableProcessors",
      subject: None,
      code: code,
      message: "Could not determine the available processor count",
    )),
  }
}

/// Apply `run` in parallel on at most `maxWorkers` threads, including the
/// caller. The limit must be positive, even for empty input (`Ok([])`).
/// All started threads join before return; results follow input order, not
/// completion order. Immutable inputs, captures and results use atomic ARC
/// across threads. Closures cannot capture linear `=` capabilities.
export function map<A, B>(
  items: List<A>,
  maxWorkers: Int,
  run: (item: A) => B,
): Result<List<B>, SystemError> {
  if (maxWorkers < 1) {
    return Err(invalidCount(operation: "parallel.map", argument: "maxWorkers"))
  }
  return batch(items: items, workers: maxWorkers, run: run, operation: "parallel.map")
}

/// Run one job per ID from zero through `count - 1` on up to `count` threads,
/// returning results in ID order after joining. The count must be positive.
/// Open and close linear resources inside each job. `UNO_STACK_SIZE` applies
/// per new thread; `UNO_MAX_HEAP_BYTES` is shared by the whole process.
/// Jobs share a queue: IDs are not thread identities, and jobs must not wait
/// for all peers to start (thread creation can reduce parallelism).
export function runWorkers<T>(
  count: Int,
  run: (workerId: Int) => T,
): Result<List<T>, SystemError> {
  if (count < 1) {
    return Err(invalidCount(operation: "parallel.runWorkers", argument: "count"))
  }
  return batch(
    items: workerIds(remaining: count, ids: []),
    workers: count,
    run: (id) => run(workerId: id),
    operation: "parallel.runWorkers",
  )
}

/// Threads that wait between batches. It is linear, so every pool is closed.
export type =ThreadPool = ThreadPool(private state: PoolState)

export type PoolClosed = | PoolClosed

export type =PoolMapStep<B> =
  | PoolMapped(pool: =ThreadPool, values: List<B>)
  | PoolMapFailed(pool: =ThreadPool, error: SystemError)

/// Start exactly `workers` threads, which must be at least one. If any of them
/// cannot start, the others are joined and the pool is not opened.
/// `UNO_STACK_SIZE` applies per thread.
export function openPool(workers: Int): Result<=ThreadPool, SystemError> {
  if (workers < 1) {
    return Err(invalidCount(operation: "parallel.openPool", argument: "workers"))
  }
  return match poolOpen(workers: workers) {
    Ok(state) => Ok(ThreadPool(state: state)),
    Err(code) => Err(poolFailure(
      operation: "parallel.openPool",
      code: code,
      message: "Could not start " + inspect(workers) + " pool threads",
    )),
  }
}

/// Apply `run` to every item on the pool's threads and wait for the results,
/// which follow input order. Unlike `map`, the calling thread runs no jobs, so
/// at most as many jobs run at once as the pool has threads.
export function mapOn<A, B>(
  pool: =ThreadPool,
  items: List<A>,
  run: (item: A) => B,
): =PoolMapStep<B> {
  let ThreadPool(state) = pool
  return match poolMap(pool: state, items: items, run: run) {
    Ok(values) => PoolMapped(pool: ThreadPool(state: state), values: values),
    Err(code) => PoolMapFailed(
      pool: ThreadPool(state: state),
      error: poolFailure(
        operation: "parallel.mapOn",
        code: code,
        message: "Could not run pool batch",
      ),
    ),
  }
}

/// Stop and join every thread of the pool.
export function closePool(pool: =ThreadPool): Result<PoolClosed, SystemError> {
  let ThreadPool(state) = pool
  return match poolClose(pool: state) {
    Ok(_) => Ok(PoolClosed),
    Err(code) => Err(poolFailure(
      operation: "parallel.closePool",
      code: code,
      message: "Could not join pool threads",
    )),
  }
}

function poolFailure(operation: String, code: Int, message: String): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: None,
    code: code,
    message: message,
  )
}

function workerIds(remaining: Int, ids: List<Int>): List<Int> {
  if (remaining == 0) {
    return ids
  }
  let id = match remaining - 1 | Ok(value) => value | Err(_) => panic("worker ID underflow")
  return workerIds(remaining: id, ids: list.prepend(item: id, onto: ids))
}

function invalidCount(operation: String, argument: String): SystemError {
  return system.fromHostErrno(
    operation: operation,
    subject: Some(argument),
    code: invalidArgument,
    message: argument + " must be at least one",
  )
}

function batch<A, B>(
  items: List<A>,
  workers: Int,
  run: (item: A) => B,
  operation: String,
): Result<List<B>, SystemError> {
  return match runBatch(jobs: items, operation: run, lanes: workers) {
    Ok(values) => Ok(values),
    Err(code) => Err(system.fromHostErrno(
      operation: operation,
      subject: None,
      code: code,
      message: "Could not run parallel batch",
    )),
  }
}
