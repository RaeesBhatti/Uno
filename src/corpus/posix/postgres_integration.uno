import "uno:bytes"
import {
  TextParameter,
  NullParameter,
} from "uno:postgres_wire"
import "posix:postgres"
import "posix:io"
import {
  type PostgresError,
  type Config,
  type =Client,
  type =QueryStep,
  Protocol,
  Server,
  QuerySucceeded,
  QueryRejected,
  QueryInvalid,
  QueryConnectionLost,
  QueryResult,
  Row,
} from "posix:postgres"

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
      let _ = postgres.close(client: client)
      produce Err(Server(fields: fields))
    },
    QueryInvalid(=client, error) => {
      let _ = postgres.close(client: client)
      produce Err(error)
    },
    QueryConnectionLost(error) => Err(error),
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
      let closed = postgres.close(client: done)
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
      let _ = postgres.close(client: done)
      produce Ok(3)
    },
    QueryRejected(client: =done, fields) => {
      let _ = postgres.close(client: done)
      produce Err(Server(fields: fields))
    },
    QueryInvalid(client: =done, error) => {
      let _ = postgres.close(client: done)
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
