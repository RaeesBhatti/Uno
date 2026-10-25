import "uno:url" as url
import { JsonString } from "uno:json_value"
import { JsonInt } from "uno:json_value"
import "file:./text.uno" as textLib
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:json" as json
import "uno:codec" as codec
import { type Codec } from "uno:codec"
import { type DecodeError, type EncodeError } from "uno:core"
import "uno:string" as string
import "uno:int" as int
import "uno:list" as list
import "uno:form" as form
import "uno:dict" as dict
import { type Dict, Entry } from "uno:dict"

export type Status = | Pending | Paid
let statusSchema: Schema<Status> = schema.transform(
  from: schema.string,
  decode: (value: String) => match value {
    "pending" => Ok(Pending), "paid" => Ok(Paid),
    _ => Err(schema.decodeError(path: "", message: "select pending or paid")),
  },
  encode: (value: Status) => statusText(value: value),
)
export function statusText(value: Status): String {
  return match value | Pending => "pending" | Paid => "paid"
}
export type InvoiceDraft = InvoiceDraft(customerId: String, amount: Int, status: Status)
let identifier: Schema<String> = schema.transform(
  from: schema.string,
  decode: (value: String) => if (string.length(of: value) > 0 && string.length(of: value) <= 64) {
    produce Ok(value)
  } else { produce Err(schema.decodeError(path: "", message: "identifier must contain 1 to 64 characters")) },
  encode: (value: String) => value,
)
let amount: Schema<Int> = schema.transform(
  from: schema.int,
  decode: (value: Int) => if (value > 0 && value <= 2147483647) { produce Ok(value) } else { produce Err(schema.decodeError(path: "", message: "amount must be positive integer cents, at most 2147483647")) },
  encode: (value: Int) => value,
)
let invoiceInputSchema: Schema<InvoiceDraft> = schema.shape({
  customerId: schema.required(values: identifier),
  amount: schema.required(values: amount),
  status: schema.required(values: statusSchema),
})
export let invoiceInputCodec: Codec<String, InvoiceDraft> = json.codec(using: invoiceInputSchema)
export type Login = Login(email: String, password: String)
let loginSchema: Schema<Login> = schema.shape({
  email: schema.required(values: schema.string), password: schema.required(values: schema.string),
})
export let loginCodec: Codec<String, Login> = json.codec(using: loginSchema)
export type Identity = Identity(id: String)
let identitySchema: Schema<Identity> = schema.shape({id: schema.required(values: identifier)})
export let identityCodec: Codec<String, Identity> = json.codec(using: identitySchema)
export type ApiError = ApiError(field: String, message: String)
let errorSchema: Schema<ApiError> = schema.shape({
  field: schema.required(values: schema.string), message: schema.required(values: schema.string),
})
export let errorCodec: Codec<String, ApiError> = json.codec(using: errorSchema)
export type Invoice = Invoice(id: String, customerId: String, name: String, email: String, image: String, amount: Int, status: Status, date: String)
let invoiceSchema: Schema<Invoice> = schema.shape({
  id: schema.required(values: identifier), customerId: schema.required(values: identifier),
  name: schema.required(values: schema.string), email: schema.required(values: schema.string), image: schema.required(values: schema.string),
  amount: schema.required(values: amount), status: schema.required(values: statusSchema), date: schema.required(values: schema.string),
})
export let invoiceCodec: Codec<String, Invoice> = json.codec(using: invoiceSchema)
export type Invoices = Invoices(items: List<Invoice>, total: Int)
let invoicesSchema: Schema<Invoices> = schema.shape({
  items: schema.required(values: schema.list(of: invoiceSchema)), total: schema.required(values: schema.int),
})
export let invoicesCodec: Codec<String, Invoices> = json.codec(using: invoicesSchema)
export type Customer = Customer(id: String, name: String, email: String, image: String, invoices: Int, paid: Int, pending: Int)
let customerSchema: Schema<Customer> = schema.shape({
  id: schema.required(values: identifier), name: schema.required(values: schema.string), email: schema.required(values: schema.string), image: schema.required(values: schema.string),
  invoices: schema.required(values: schema.int), paid: schema.required(values: schema.int), pending: schema.required(values: schema.int),
})
export let customersCodec: Codec<String, List<Customer>> = json.codec(using: schema.list(of: customerSchema))
export type Revenue = Revenue(month: String, revenue: Int)
let revenueSchema: Schema<Revenue> = schema.shape({month: schema.required(values: schema.string), revenue: schema.required(values: schema.int)})
export type Overview = Overview(paid: Int, pending: Int, invoices: Int, customers: Int, revenue: List<Revenue>, latest: List<Invoice>)
let overviewSchema: Schema<Overview> = schema.shape({
  paid: schema.required(values: schema.int), pending: schema.required(values: schema.int), invoices: schema.required(values: schema.int), customers: schema.required(values: schema.int),
  revenue: schema.required(values: schema.list(of: revenueSchema)), latest: schema.required(values: schema.list(of: invoiceSchema)),
})
export let overviewCodec: Codec<String, Overview> = json.codec(using: overviewSchema)

/// Strict URL-form boundary: duplicate fields and malformed UTF-8/escapes fail.
export function fields(encoded: String): Result<Dict<String, String>, DecodeError> {
  return readFields(rest: textLib.split(of: encoded, separator: "&"), into: dict.from(entries: []))
}
function readFields(rest: List<String>, into: Dict<String, String>): Result<Dict<String, String>, DecodeError> {
  return match rest {
    [] => Ok(into),
    ["", ...tail] => readFields(rest: tail, into: into),
    [entry, ...tail] => match textLib.split(of: entry, separator: "=") {
      [name, value] => match form.decodeComponentStrict(s: name) {
        Err(error) => Err(schema.decodeError(path: "form", message: error.message)),
        Ok(key) => match form.decodeComponentStrict(s: value) {
          Err(error) => Err(schema.decodeError(path: key, message: error.message)),
          Ok(text) => if (dict.has(dict: into, key: key)) {
            produce Err(schema.decodeError(path: key, message: "duplicate field"))
          } else { produce readFields(rest: tail, into: dict.insert(dict: into, key: key, value: text)) },
        },
      },
      _ => Err(schema.decodeError(path: "form", message: "expected name=value")),
    },
  }
}
export function field(values: Dict<String, String>, name: String): Result<String, DecodeError> {
  return match dict.get(dict: values, key: name) {
    Some(value) => Ok(value), None => Err(schema.decodeError(path: name, message: "missing field")),
  }
}
export function invoiceForm(encoded: String): Result<InvoiceDraft, DecodeError> {
  let values = try fields(encoded: encoded)
  let customer = try field(values: values, name: "customerId")
  let text = try field(values: values, name: "amount")
  let status = try field(values: values, name: "status")
  let cents = try cents(text: text)
  let state = try schema.decodeValue(value: JsonString(status), using: statusSchema)
  let input = InvoiceDraft(customerId: customer, amount: cents, status: state)
  let wire = match codec.encode(value: input, using: invoiceInputCodec) {
    Err(error) => Err(schema.decodeError(path: error.path, message: error.message)), Ok(value) => Ok(value),
  }
  return codec.decode(input: try wire, using: invoiceInputCodec)
}
/// Money is parsed exactly, never via a floating point number.
function cents(text: String): Result<Int, DecodeError> {
  return match textLib.split(of: text, separator: ".") {
    [whole] => money(whole: whole, fraction: "00"),
    [whole, fraction] => if (string.length(of: fraction) == 1) { produce money(whole: whole, fraction: fraction + "0") } else if (string.length(of: fraction) == 2) { produce money(whole: whole, fraction: fraction) } else { produce Err(schema.decodeError(path: "amount", message: "use at most two decimal places")) },
    _ => Err(schema.decodeError(path: "amount", message: "enter a dollar amount")),
  }
}
function money(whole: String, fraction: String): Result<Int, DecodeError> {
  let major = match int.fromString(of: whole) | Ok(value) => Ok(value) | Err(_) => Err(schema.decodeError(path: "amount", message: "invalid dollar amount"))
  let minor = match int.fromString(of: fraction) | Ok(value) => Ok(value) | Err(_) => Err(schema.decodeError(path: "amount", message: "invalid cents"))
  let m = try major
  let n = try minor
  if (m < 0 || n < 0 || n > 99 || string.contains(of: whole, substring: "-") || string.contains(of: whole, substring: "+") || string.contains(of: fraction, substring: "+") || string.contains(of: fraction, substring: "-")) {
    return Err(schema.decodeError(path: "amount", message: "enter a positive amount"))
  }
  return match m * 100 {
    Err(_) => Err(schema.decodeError(path: "amount", message: "amount overflow")),
    Ok(base) => match base + n {
      Err(_) => Err(schema.decodeError(path: "amount", message: "amount overflow")),
      Ok(value) => schema.decodeValue(value: JsonInt(value), using: amount),
    },
  }
}
export function currency(cents: Int): String {
  let dollars = match cents / 100 | Ok(value) => value | Err(_) => panic("currency division invariant")
  let rest = match cents % 100 | Ok(value) => value | Err(_) => panic("currency modulo invariant")
  return "$" + int.toString(of: dollars) + "." + ((rest < 10) ? "0" : "") + int.toString(of: rest)
}

export type Page =
  | LoginScreen
  | LandingScreen
  | OverviewScreen(data: Overview)
  | InvoicesScreen(data: Invoices, query: String, page: Int)
  | CustomersScreen(data: List<Customer>, query: String)
  | CreateScreen(customers: List<Customer>)
  | EditScreen(customers: List<Customer>, invoice: Invoice)
// The transport carrier may express invalid combinations
// transform rejects them
// before the internal closed Page union is constructed.
type PageWire = PageWire(kind: String, query: String, currentPage: Int, overview: Option<Overview>, invoices: Option<Invoices>, customers: List<Customer>, invoice: Option<Invoice>)
let pageWireSchema: Schema<PageWire> = schema.shape({
  kind: schema.required(values: schema.string), query: schema.required(values: schema.string), currentPage: schema.required(values: schema.int),
  overview: schema.required(values: schema.nullable(values: overviewSchema)), invoices: schema.required(values: schema.nullable(values: invoicesSchema)),
  customers: schema.required(values: schema.list(of: customerSchema)), invoice: schema.required(values: schema.nullable(values: invoiceSchema)),
})
let pageSchema: Schema<Page> = schema.transform(from: pageWireSchema, decode: decodePage, encode: encodePage)
function decodePage(value: PageWire): Result<Page, DecodeError> {
  return match value {
    PageWire("login", "", 1, None, None, [], None) => Ok(LoginScreen),
    PageWire("landing", "", 1, None, None, [], None) => Ok(LandingScreen),
    PageWire("overview", "", 1, Some(data), None, [], None) => Ok(OverviewScreen(data: data)),
    PageWire("invoices", query, page, None, Some(data), [], None) => if (page >= 1 && page <= 1000000) { produce Ok(InvoicesScreen(data: data, query: query, page: page)) } else { produce Err(schema.decodeError(path: "currentPage", message: "page must be between 1 and 1000000")) },
    PageWire("customers", query, 1, None, None, customers, None) => Ok(CustomersScreen(data: customers, query: query)),
    PageWire("create", "", 1, None, None, customers, None) => Ok(CreateScreen(customers: customers)),
    PageWire("edit", "", 1, None, None, customers, Some(invoice)) => Ok(EditScreen(customers: customers, invoice: invoice)),
    PageWire(_, _, _, _, _, _, _) => Err(schema.decodeError(path: "", message: "invalid page payload combination")),
  }
}
function encodePage(value: Page): PageWire {
  return match value {
    LoginScreen => PageWire(kind: "login", query: "", currentPage: 1, overview: None, invoices: None, customers: [], invoice: None),
    LandingScreen => PageWire(kind: "landing", query: "", currentPage: 1, overview: None, invoices: None, customers: [], invoice: None),
    OverviewScreen(data) => PageWire(kind: "overview", query: "", currentPage: 1, overview: Some(data), invoices: None, customers: [], invoice: None),
    InvoicesScreen(data, query, page) => PageWire(kind: "invoices", query: query, currentPage: page, overview: None, invoices: Some(data), customers: [], invoice: None),
    CustomersScreen(data, query) => PageWire(kind: "customers", query: query, currentPage: 1, overview: None, invoices: None, customers: data, invoice: None),
    CreateScreen(customers) => PageWire(kind: "create", query: "", currentPage: 1, overview: None, invoices: None, customers: customers, invoice: None),
    EditScreen(customers, invoice) => PageWire(kind: "edit", query: "", currentPage: 1, overview: None, invoices: None, customers: customers, invoice: Some(invoice)),
  }
}
export type Boot = Boot(origin: String, csrf: String, page: Page)
let originSchema: Schema<String> = schema.transform(
  from: schema.string,
  decode: (value: String) => match url.parseAbsolute(input: value) {
    Err(error) => Err(schema.decodeError(path: "", message: inspect(error))),
    Ok(_) => if ((textLib.prefix(of: value, prefix: "http://127.0.0.1:") != None)) { produce Ok(value) } else { produce Err(schema.decodeError(path: "", message: "expected the explicitly local dashboard origin")) },
  },
  encode: (value: String) => value,
)
let bootSchema: Schema<Boot> = schema.shape({origin: schema.required(values: originSchema), csrf: schema.required(values: schema.string), page: schema.required(values: pageSchema)})
export let bootCodec: Codec<String, Boot> = json.codec(using: bootSchema)
