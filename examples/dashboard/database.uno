import "pkg:postgres/client" as pg
import { type Config, QuerySucceeded, QueryRejected, QueryInvalid, QueryConnectionLost, QueryResult, Row } from "pkg:postgres/client"
import { type Parameter, TextParameter } from "pkg:postgres/wire"
import "uno:bytes" as bytes
import "uno:codec" as codec
import { type Codec } from "uno:codec"
import "posix:io" as io
import "uno:int" as int
import "file:./contracts.uno" as contract
import { type InvoiceDraft, type Invoice, type Invoices, type Customer, type Overview } from "file:./contracts.uno"

export type DatabaseError = DatabaseError(operation: String, message: String)
/// Each operation owns one connection through close. PostgreSQL owns all durable state.
export async function query(configuration: Config, operation: String, sql: String, parameters: List<Parameter>): AsyncResult<Option<String>, DatabaseError> {
  return match await pg.connect(configuration: configuration) {
    Err(error) => failure(operation: operation, message: inspect(error)),
    Ok(=client) => match pg.query(client: client, sql: sql, parameters: parameters) {
    QuerySucceeded(=done, QueryResult(_, rows, _, _)) => {
      let closed = pg.close(client: done)
      produce match closed {
        Err(error) => failure(operation: operation + ".close", message: inspect(error)),
        Ok(_) => match rows {
          [] => Ok(None),
          [Row([Some(value)])] => match bytes.toUtf8(of: value) {
            None => failure(operation: operation, message: "database returned invalid UTF-8"), Some(text) => Ok(Some(text)),
          },
          _ => failure(operation: operation, message: "expected zero or one non-null JSON column"),
        },
      }
    },
    QueryRejected(=done, fields) => {
      let closed = pg.close(client: done)
      produce failure(operation: operation, message: inspect(fields) + " close=" + inspect(closed))
    },
    QueryInvalid(=done, error) => {
      let closed = pg.close(client: done)
      produce failure(operation: operation, message: inspect(error) + " close=" + inspect(closed))
    },
    QueryConnectionLost(error) => failure(operation: operation, message: inspect(error)),
    },
  }
}
function failure<T>(operation: String, message: String): Result<T, DatabaseError> {
  let error = DatabaseError(operation: operation, message: message)
  io.eprint(message: inspect(error))
  return Err(error)
}
async function read<T>(configuration: Config, operation: String, sql: String, parameters: List<Parameter>, using: Codec<String, T>): AsyncResult<T, DatabaseError> {
  let result = try await query(configuration: configuration, operation: operation, sql: sql, parameters: parameters)
  return match result {
    None => failure(operation: operation, message: "required database projection is absent"),
    Some(text) => match codec.decode(input: text, using: using) {
      Err(error) => failure(operation: operation, message: "database schema mismatch at " + error.path + ": " + error.message), Ok(value) => Ok(value),
    },
  }
}
let invoiceProjection = "json_build_object('id', i.id::text, 'customerId', c.id::text, 'name', c.name, 'email', c.email, 'image', c.image_url, 'amount', i.amount, 'status', i.status, 'date', i.date::text)"
let invoiceFilter = " FROM invoices i JOIN customers c ON c.id=i.customer_id WHERE c.name ILIKE $1 OR c.email ILIKE $1 OR i.amount::text ILIKE $1 OR i.date::text ILIKE $1 OR i.status ILIKE $1 "
export async function overview(configuration: Config): AsyncResult<Overview, DatabaseError> {
  return await read(configuration: configuration, operation: "overview", parameters: [], using: contract.overviewCodec,
    sql: "SELECT json_build_object('paid', (SELECT COALESCE(SUM(amount),0) FROM invoices WHERE status='paid'), 'pending', (SELECT COALESCE(SUM(amount),0) FROM invoices WHERE status='pending'), 'invoices', (SELECT COUNT(*) FROM invoices), 'customers', (SELECT COUNT(*) FROM customers), 'revenue', (SELECT COALESCE(json_agg(json_build_object('month',month,'revenue',revenue) ORDER BY position),'[]'::json) FROM revenue), 'latest', (SELECT COALESCE(json_agg(item),'[]'::json) FROM (SELECT " + invoiceProjection + " AS item FROM invoices i JOIN customers c ON c.id=i.customer_id ORDER BY i.date DESC,i.id DESC LIMIT 5) recent))",
  )
}
export async function invoices(configuration: Config, query: String, offset: Int): AsyncResult<Invoices, DatabaseError> {
  return await read(configuration: configuration, operation: "invoices.search", parameters: [TextParameter(value: "%" + query + "%"), TextParameter(value: int.toString(of: offset))], using: contract.invoicesCodec,
    sql: "SELECT json_build_object('items',(SELECT COALESCE(json_agg(item),'[]'::json) FROM (SELECT " + invoiceProjection + " AS item" + invoiceFilter + "ORDER BY i.date DESC,i.id DESC LIMIT 6 OFFSET $2::integer) page),'total',(SELECT COUNT(*)" + invoiceFilter + "))",
  )
}
export async function customers(configuration: Config, query: String): AsyncResult<List<Customer>, DatabaseError> {
  return await read(configuration: configuration, operation: "customers.search", parameters: [TextParameter(value: "%" + query + "%")], using: contract.customersCodec,
    sql: "SELECT COALESCE(json_agg(item),'[]'::json) FROM (SELECT json_build_object('id',c.id::text,'name',c.name,'email',c.email,'image',c.image_url,'invoices',COUNT(i.id),'paid',COALESCE(SUM(CASE WHEN i.status='paid' THEN i.amount ELSE 0 END),0),'pending',COALESCE(SUM(CASE WHEN i.status='pending' THEN i.amount ELSE 0 END),0)) AS item FROM customers c LEFT JOIN invoices i ON i.customer_id=c.id WHERE c.name ILIKE $1 OR c.email ILIKE $1 GROUP BY c.id ORDER BY c.name LIMIT 100) customers",
  )
}
export async function invoice(configuration: Config, id: String): AsyncResult<Option<Invoice>, DatabaseError> {
  let result = try await query(configuration: configuration, operation: "invoice.read", sql: "SELECT " + invoiceProjection + " FROM invoices i JOIN customers c ON c.id=i.customer_id WHERE i.id::text=$1", parameters: [TextParameter(value: id)])
  return match result {
    None => Ok(None), Some(text) => match codec.decode(input: text, using: contract.invoiceCodec) {
      Err(error) => failure(operation: "invoice.read", message: inspect(error)), Ok(value) => Ok(Some(value)),
    },
  }
}
/// Conditional FK lookup and RETURNING make unknown customer and invoice explicit.
export async function create(configuration: Config, input: InvoiceDraft, id: String): AsyncResult<Option<String>, DatabaseError> {
  return await query(configuration: configuration, operation: "invoice.create",
    sql: "INSERT INTO invoices(id,customer_id,amount,status,date) SELECT $1,c.id,$3::integer,$4,CURRENT_DATE FROM customers c WHERE c.id::text=$2 RETURNING json_build_object('id',id)",
    parameters: [TextParameter(value: id), TextParameter(value: input.customerId), TextParameter(value: int.toString(of: input.amount)), TextParameter(value: contract.statusText(value: input.status))],
  )
}
export async function edit(configuration: Config, id: String, input: InvoiceDraft): AsyncResult<Option<String>, DatabaseError> {
  return await query(configuration: configuration, operation: "invoice.edit",
    sql: "UPDATE invoices SET customer_id=c.id,amount=$3::integer,status=$4 FROM customers c WHERE invoices.id::text=$1 AND c.id::text=$2 RETURNING json_build_object('id',invoices.id)",
    parameters: [TextParameter(value: id), TextParameter(value: input.customerId), TextParameter(value: int.toString(of: input.amount)), TextParameter(value: contract.statusText(value: input.status))],
  )
}
export async function remove(configuration: Config, id: String): AsyncResult<Option<String>, DatabaseError> {
  return await query(configuration: configuration, operation: "invoice.delete", sql: "DELETE FROM invoices WHERE id::text=$1 RETURNING json_build_object('id',id)", parameters: [TextParameter(value: id)])
}
