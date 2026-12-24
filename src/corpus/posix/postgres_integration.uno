import "uno:bytes"
import {
  TextParameter,
  NullParameter,
} from "pkg:postgres/wire"
import "pkg:postgres/client" as postgres
import "posix:io"
import {
  type PostgresError,
  type Config,
  type =Client,
  type =QueryStep,
  type =BatchQueryStep,
  BatchQuery,
  Protocol,
  Server,
  QuerySucceeded,
  QueryRejected,
  QueryInvalid,
  QueryConnectionLost,
  BatchSucceeded,
  BatchRejected,
  BatchInvalid,
  BatchConnectionLost,
  QueryResult,
  Row,
} from "pkg:postgres/client"

/// The failed step is the result; closing its session cannot improve on it.
function abandon(client: =Client): void {
  return match postgres.close(client: client) {
    Ok(_) => void,
    Err(_) => void,
  }
}

function testConfiguration(unused: Int): Result<Config, PostgresError> {
  if (unused != 0) {
    return Err(Protocol(message: "testConfiguration expects sentinel 0"))
  }
  return match postgres.config(
    host: "127.0.0.1",
    port: 55449,
    user: "uno",
    password: "uno-secret",
    database: "uno_test",
    timeoutMilliseconds: 5000,
  ) {
    Ok(value) => Ok(value),
    Err(_) => Err(Protocol(message: "invalid integration configuration")),
  }
}

function failed(step: =QueryStep): Result<=Client, PostgresError> {
  return match step {
    QuerySucceeded(=client, _) => Ok(client),
    QueryRejected(=client, fields) => {
      abandon(client: client)
      produce Err(Server(fields: fields))
    },
    QueryInvalid(=client, error) => {
      abandon(client: client)
      produce Err(error)
    },
    QueryConnectionLost(error) => Err(error),
  }
}

function failBatch(step: =BatchQueryStep, message: String): Result<=Client, PostgresError> {
  return match step {
    BatchSucceeded(=client, _) => {
      abandon(client: client)
      produce Err(Protocol(message: message))
    },
    BatchRejected(=client, _, fields) => {
      abandon(client: client)
      produce Err(Server(fields: fields))
    },
    BatchInvalid(=client, error) => {
      abandon(client: client)
      produce Err(error)
    },
    BatchConnectionLost(error) => Err(error),
  }
}

function verifyBatch(client: =Client): Result<=Client, PostgresError> {
  return match postgres.queryBatch(client: client, queries: []) {
    BatchSucceeded(=afterEmpty, []) => match postgres.queryBatch(
      client: afterEmpty,
      queries: [
        BatchQuery(
          sql: "INSERT INTO uno_values (id, value) VALUES ($1::integer, $2::text)",
          parameters: [TextParameter(value: "3"), TextParameter(value: "pipelined")],
        ),
        BatchQuery(
          sql: "SELECT value FROM uno_values WHERE id = $1::integer",
          parameters: [TextParameter(value: "3")],
        ),
      ],
    ) {
      BatchSucceeded(
        =afterMixed,
        [
          QueryResult(fields: [], rows: [], commandTag: "INSERT 0 1", transactionStatus: _),
          QueryResult(
            fields: [_],
            rows: [Row(cells: [Some(found)])],
            commandTag: "SELECT 1",
            transactionStatus: _,
          ),
        ],
      ) => if (bytes.toUtf8(of: found) != Some("pipelined")) {
        abandon(client: afterMixed)
        produce Err(Protocol(message: "queryBatch returned unexpected row value"))
      } else {
        produce match postgres.queryBatch(
          client: afterMixed,
          queries: [
            BatchQuery(sql: "SELECT 1", parameters: []),
            BatchQuery(sql: "SELECT 1 / 0", parameters: []),
            BatchQuery(sql: "SELECT 2", parameters: []),
          ],
        ) {
          BatchRejected(=afterMidError, Some(1), _) => match failed(step: postgres.query(
            client: afterMidError,
            sql: "CREATE TEMP TABLE uno_deferred (k integer UNIQUE DEFERRABLE INITIALLY DEFERRED)",
            parameters: [],
          )) {
            Err(error) => Err(error),
            Ok(=afterDeferredTable) => match postgres.queryBatch(
              client: afterDeferredTable,
              queries: [
                BatchQuery(sql: "INSERT INTO uno_deferred (k) VALUES (1)", parameters: []),
                BatchQuery(sql: "INSERT INTO uno_deferred (k) VALUES (1)", parameters: []),
              ],
            ) {
              BatchRejected(=afterDeferredError, None, _) => failed(step: postgres.query(
                client: afterDeferredError,
                sql: "SELECT 1",
                parameters: [],
              )),
              =other => failBatch(
                step: other,
                message: "deferred constraint must report index None",
              ),
            },
          },
          =other => failBatch(step: other, message: "mid-batch rejection index mismatch"),
        }
      },
      =other => failBatch(step: other, message: "mixed queryBatch failed"),
    },
    =other => failBatch(step: other, message: "empty queryBatch failed"),
  }
}

async function run(unused: Int): AsyncResult<Int, PostgresError> {
  if (unused != 0) {
    return Ok(99)
  }
  let configuration = try testConfiguration(unused: 0)
  let =client = try await postgres.connect(configuration: configuration)
  let =afterCreate = try failed(step: postgres.query(
    client: client,
    sql: "CREATE TEMP TABLE uno_values (id integer, value text)",
    parameters: [],
  ))
  let =afterInsert = try failed(step: postgres.query(
    client: afterCreate,
    sql: "INSERT INTO uno_values (id, value) VALUES ($1::integer, $2::text), ($3::integer, $4::text)",
    parameters: [
      TextParameter(value: "1"),
      TextParameter(value: "x'; DROP TABLE uno_values; --"),
      TextParameter(value: "2"),
      NullParameter,
    ],
  ))
  return match postgres.query(
    client: afterInsert,
    sql: "SELECT value FROM uno_values ORDER BY id",
    parameters: [],
  ) {
    QuerySucceeded(
      client: =done,
      result: QueryResult(
        fields: [_],
        rows: [
          Row(cells: [Some(first)]),
          Row(cells: [None]),
        ],
        commandTag: "SELECT 2",
        transactionStatus: _,
      ),
    ) => {
      let =afterBatch = try verifyBatch(client: done)
      let closed = postgres.close(client: afterBatch)
      produce match closed {
        Err(error) => Err(error),
        Ok(_) => if (bytes.toUtf8(of: first) == Some("x'; DROP TABLE uno_values; --")) {
          produce Ok(0)
        } else {
          produce Ok(2)
        },
      }
    },
    QuerySucceeded(client: =done, result: _) => {
      abandon(client: done)
      produce Ok(3)
    },
    QueryRejected(client: =done, fields) => {
      abandon(client: done)
      produce Err(Server(fields: fields))
    },
    QueryInvalid(client: =done, error) => {
      abandon(client: done)
      produce Err(error)
    },
    QueryConnectionLost(error) => Err(error),
  }
}

export async function main(): AsyncResult<Int, PostgresError> {
  let result = await run(unused: 0)
  return match result {
    Ok(code) => Ok(code),
    Err(error) => {
      io.eprint(message: inspect(error))
      produce Ok(90)
    },
  }
}
