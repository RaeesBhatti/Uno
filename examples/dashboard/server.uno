import { type Path } from "posix:path"
import { NotFound, InvalidInput } from "posix:system"
import { type DecodeError } from "uno:core"
import "uno:list" as list
import { type HttpError } from "uno:http"
import { type DatabaseError } from "file:./database.uno"
import "file:./text.uno" as textLib
import "pkg:web/server" as web
import { type Error, Error, RequestContext, Transition, Opened, WaitForRequests } from "pkg:web/server"
import "uno:http" as http
import { type Request, type Response, type Header, Get, Head, Post, Put, Delete } from "uno:http"
import "uno:codec" as codec
import { type Codec } from "uno:codec"
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:json" as json
import "uno:crypto" as crypto
import { Different } from "uno:crypto"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:string" as string
import "uno:int" as int
import "uno:time/date" as date
import "uno:dict" as dict
import { type Dict } from "uno:dict"
import { TextParameter } from "pkg:postgres/wire"
import "posix:net" as net
import "pkg:postgres/client" as pg
import { type Config } from "pkg:postgres/client"
import "posix:env" as env
import "posix:io" as io
import "posix:fs" as fs
import "posix:path" as path
import "posix:clock" as clock
import "file:./database.uno" as db
import "file:./pages.uno" as pages
import "file:./contracts.uno" as contract
import { Boot, Identity, ApiError, type Login, type Page, LoginScreen, LandingScreen, OverviewScreen, InvoicesScreen, CustomersScreen, CreateScreen, EditScreen } from "file:./contracts.uno"

type Settings = Settings(database: Config, origin: String, assetRoot: Path, email: String, salt: Bytes, passwordHash: Bytes, iterations: Int, sessionSeconds: Int)
type Auth = Auth(csrf: String, email: String, tokenHash: String)
let authSchema: Schema<Auth> = schema.shape({csrf: schema.required(values: schema.string), email: schema.required(values: schema.string), tokenHash: schema.required(values: schema.string)})
let authCodec = json.codec(using: authSchema)

function failure<T>(operation: String, message: String): Result<T, Error> {
  let error = Error(operation: operation,context: "dashboard",message: message)
  io.eprint(message: inspect(error))
  return Err(error)
}
function fromDb<T>(result: Result<T, DatabaseError>): Result<T, Error> {
  return match result | Ok(value) => Ok(value) | Err(error) => failure(operation: error.operation,message: error.message)
}
function requireDb<T>(result: Result<T, DatabaseError>): Result<void, Error> {
  return match fromDb(result: result) | Ok(_) => Ok(void) | Err(error) => Err(error)
}
function required(name: String): Result<String, Error> {
  return match env.get(name: name) {
    Err(error) => failure(operation: "configuration",message: error.message),
    Ok(None) => failure(operation: "configuration",message: "required environment variable " + name + " is absent"),
    Ok(Some(value)) => if (string.length(of: value) == 0) { produce failure(operation: "configuration",message: name + " must not be empty") } else { produce Ok(value) },
  }
}
function integer(name: String): Result<Int, Error> {
  let text = try required(name: name)
  return match int.fromString(of: text) | Ok(value) => Ok(value) | Err(_) => failure(operation: "configuration",message: name + " must be an integer")
}
function httpResult(result: Result<Response, HttpError>): Result<Response, Error> {
  return match result | Ok(response) => Ok(response) | Err(error) => failure(operation: "http.response",message: error.message)
}
function header(name: String,value: String): Result<Header, Error> {
  return match http.header(name: name,value: value) | Ok(header) => Ok(header) | Err(error) => failure(operation: "http.header",message: error.message)
}
function response(status: Int,reason: String,contentType: String,body: String,headers: List<Header>): Result<Response, Error> {
  let content = try header(name: "content-type",value: contentType)
  let cache = try header(name: "cache-control",value: "no-store")
  let nosniff = try header(name: "x-content-type-options",value: "nosniff")
  return httpResult(result: http.response(status: status,reason: reason,headers: list.prepend(item: content,onto: list.prepend(item: cache,onto: list.prepend(item: nosniff,onto: headers))),body: bytes.fromUtf8(of: body)))
}
function jsonResponse<T>(value: T,using: Codec<String,T>): Result<Response, Error> {
  let body = try match codec.encode(value: value,using: using) | Ok(value) => Ok(value) | Err(error) => failure(operation: "json.encode",message: inspect(error))
  return response(status: 200,reason: "OK",contentType: "application/json",body: body,headers: [])
}
function rejected(status: Int,field: String,message: String): Result<Response, Error> {
  io.eprint(message: "dashboard.reject status=" + int.toString(of: status) + " field=" + field + " message=" + message)
  let encoded = try match codec.encode(value: ApiError(field: field,message: message),using: contract.errorCodec) | Ok(value) => Ok(value) | Err(error) => failure(operation: "error.encode",message: inspect(error))
  return response(status: status,reason: "Request Rejected",contentType: "application/json",body: encoded,headers: [])
}
function redirect(location: String,headers: List<Header>): Result<Response, Error> {
  let target = try header(name: "location",value: location)
  return response(status: 303,reason: "See Other",contentType: "text/plain; charset=utf-8",body: "See " + location + "\n",headers: list.prepend(item: target,onto: headers))
}
function page(settings: Settings,csrf: String,value: Page): Result<Response, Error> {
  let document = try match pages.document(model: Boot(origin: settings.origin,csrf: csrf,page: value)) | Ok(value) => Ok(value) | Err(error) => failure(operation: "page.render",message: inspect(error))
  return response(status: 200,reason: "OK",contentType: "text/html; charset=utf-8",body: document,headers: [])
}
function body(request: Request): Result<String, Error> {
  return match bytes.toUtf8(of: request.body) | Some(value) => Ok(value) | None => failure(operation: "request.body",message: "request body must be UTF-8")
}
function tokenHash(token: String): Result<String, Error> {
  return match crypto.sha256Sync(of: bytes.fromUtf8(of: token)) | Ok(value) => Ok(crypto.encodeHex(of: value)) | Err(error) => failure(operation: "session.hash",message: error.message)
}
function cookie(request: Request): Result<Option<String>, Error> {
  return match http.getSingleHeader(headers: request.headers,name: "cookie") {
    Err(error) => failure(operation: "session.cookie",message: error.message),
    Ok(None) => Ok(None),
    Ok(Some(value)) => sessionCookie(rest: textLib.split(of: value,separator: ";"),found: None),
  }
}
function sessionCookie(rest: List<String>,found: Option<String>): Result<Option<String>, Error> {
  return match rest {
    [] => Ok(found),
    [piece,...tail] => if ((textLib.prefix(of: piece,prefix: " ") != None)) { produce sessionCookie(rest: list.prepend(item: string.slice(of: piece,from: 1,to: string.length(of: piece)),onto: tail),found: found) } else { produce match textLib.split(of: piece,separator: "=") {
      ["uno_session",value] => match found {
        Some(_) => failure(operation: "session.cookie",message: "duplicate session cookie"),
        None => if (string.length(of: value) != 64) { produce Ok(None) } else { produce sessionCookie(rest: tail,found: Some(value)) },
      },
      _ => sessionCookie(rest: tail,found: found),
    } },
  }
}
async function authenticate(settings: Settings,request: Request): AsyncResult<Option<Auth>, Error> {
  let value = try cookie(request: request)
  return match value {
    None => Ok(None), Some(token) => {
      let hash = try tokenHash(token: token)
      let result = try fromDb(result: await db.query(configuration: settings.database,operation: "session.read",sql: "SELECT json_build_object('csrf',csrf,'email',email,'tokenHash',token_hash) FROM sessions WHERE token_hash=$1 AND expires_at>CURRENT_TIMESTAMP",parameters: [TextParameter(value: hash)]))
      produce match result {
        None => Ok(None), Some(text) => match codec.decode(input: text,using: authCodec) {
          Err(error) => failure(operation: "session.decode",message: inspect(error)), Ok(auth) => Ok(Some(auth)),
        },
      }
    },
  }
}
async function login(settings: Settings,request: Request): AsyncResult<Response, Error> {
  let text = try body(request: request)
  let input: Login = try decodeRequest(result: codec.decode(input: text,using: contract.loginCodec))
  if (string.length(of: input.password) < 1 || string.length(of: input.password) > 1024 || string.length(of: input.email) > 320) {
    return rejected(status: 400,field: "credentials",message: "credential length outside accepted bounds")
  }
  let digest = try match await crypto.pbkdf2Sha256(password: bytes.fromUtf8(of: input.password),salt: settings.salt,iterations: settings.iterations,keyLength: 32) {
    Err(error) => failure(operation: "password.verify",message: error.message), Ok(value) => Ok(value),
  }
  let passwordMatches = crypto.secureCompare(left: digest,right: settings.passwordHash)
  if (passwordMatches == Different || input.email != settings.email) {
    return rejected(status: 401,field: "credentials",message: "Invalid credentials.")
  }
  let token = try match crypto.randomHex(byteCount: 32) | Ok(value) => Ok(value) | Err(error) => failure(operation: "session.random",message: error.message)
  let csrf = try match crypto.randomHex(byteCount: 32) | Ok(value) => Ok(value) | Err(error) => failure(operation: "csrf.random",message: error.message)
  let hash = try tokenHash(token: token)
  let result = try fromDb(result: await db.query(configuration: settings.database,operation: "session.create",sql: "INSERT INTO sessions(token_hash,csrf,email,expires_at) VALUES($1,$2,$3,CURRENT_TIMESTAMP + $4::integer * INTERVAL '1 second') RETURNING json_build_object('id',token_hash)",parameters: [TextParameter(value: hash),TextParameter(value: csrf),TextParameter(value: settings.email),TextParameter(value: int.toString(of: settings.sessionSeconds))]))
  try match result | None => failure(operation: "session.create",message: "INSERT did not return a session") | Some(_) => Ok(void)
  let encoded = try match codec.encode(value: Identity(id: hash),using: contract.identityCodec) | Ok(value) => Ok(value) | Err(error) => failure(operation: "session.encode",message: inspect(error))
  let session = try header(name: "set-cookie",value: "uno_session=" + token + "; Path=/; HttpOnly; SameSite=Lax; Max-Age=" + int.toString(of: settings.sessionSeconds))
  return response(status: 200,reason: "OK",contentType: "application/json",body: encoded,headers: [session])
}
async function protectedRoute(settings: Settings,request: Request,auth: Auth,values: Dict<String,String>): AsyncResult<Response, Error> {
  let allowed = match request.method {
    Get | Head => request.path != "/api/logout",
    Post => request.path == "/api/invoices" || request.path == "/api/logout",
    Put | Delete => request.path == "/api/invoice",
    _ => false,
  }
  if (!allowed) { return rejected(status: 405,field: "method",message: "Method not allowed.") }
  if (request.method != Get && request.method != Head) {
    let csrf = try requestHeader(request: request,name: "x-csrf-token")
    if (csrf != Some(auth.csrf)) { return rejected(status: 403,field: "csrf",message: "A current session CSRF token is required.") }
  }
  return match request.path {
    "/dashboard" => page(settings: settings,csrf: auth.csrf,value: OverviewScreen(data: try fromDb(result: await db.overview(configuration: settings.database)))),
    "/api/overview" => jsonResponse(value: try fromDb(result: await db.overview(configuration: settings.database)),using: contract.overviewCodec),
    "/dashboard/customers" | "/api/customers" => {
      let query = try decodeRequest(result: contract.field(values: values,name: "query"))
      let data = try fromDb(result: await db.customers(configuration: settings.database,query: query))
      produce (request.path == "/api/customers") ? jsonResponse(value: data,using: contract.customersCodec) : page(settings: settings,csrf: auth.csrf,value: CustomersScreen(data: data,query: query))
    },
    "/dashboard/invoices/create" => page(settings: settings,csrf: auth.csrf,value: CreateScreen(customers: try fromDb(result: await db.customers(configuration: settings.database,query: "")))),
    "/dashboard/invoices/edit" => {
      let id = try decodeRequest(result: contract.field(values: values,name: "id"))
      produce match try fromDb(result: await db.invoice(configuration: settings.database,id: id)) {
        None => rejected(status: 404,field: "id",message: "Invoice does not exist."),
        Some(invoice) => page(settings: settings,csrf: auth.csrf,value: EditScreen(customers: try fromDb(result: await db.customers(configuration: settings.database,query: "")),invoice: invoice)),
      }
    },
    "/dashboard/invoices" | "/api/invoices" => if (request.method == Post && request.path == "/api/invoices") {
      let input = try decodeRequest(result: codec.decode(input: try body(request: request),using: contract.invoiceInputCodec))
      let id = try match crypto.randomHex(byteCount: 16) | Ok(value) => Ok(value) | Err(error) => failure(operation: "invoice.id",message: error.message)
      produce mutation(result: try fromDb(result: await db.create(configuration: settings.database,input: input,id: id)),missing: "Customer does not exist.")
    } else {
      let query = try decodeRequest(result: contract.field(values: values,name: "query"))
      let pageText = try decodeRequest(result: contract.field(values: values,name: "page"))
      let current = try pageNumber(value: pageText)
      let offset = match (match current - 1 | Ok(value) => value | Err(_) => current) * 6 | Ok(value) => value | Err(_) => 0
      let data = try fromDb(result: await db.invoices(configuration: settings.database,query: query,offset: offset))
      produce (request.path == "/api/invoices") ? jsonResponse(value: data,using: contract.invoicesCodec) : page(settings: settings,csrf: auth.csrf,value: InvoicesScreen(data: data,query: query,page: current))
    },
    "/api/invoice" => {
      let id = try decodeRequest(result: contract.field(values: values,name: "id"))
      produce match request.method {
        Get | Head => match try fromDb(result: await db.invoice(configuration: settings.database,id: id)) | None => rejected(status: 404,field: "id",message: "Invoice does not exist.") | Some(value) => jsonResponse(value: value,using: contract.invoiceCodec),
        Delete => mutation(result: try fromDb(result: await db.remove(configuration: settings.database,id: id)),missing: "Invoice does not exist."),
        Put => {
          let input = try decodeRequest(result: codec.decode(input: try body(request: request),using: contract.invoiceInputCodec))
          produce mutation(result: try fromDb(result: await db.edit(configuration: settings.database,id: id,input: input)),missing: "Invoice or customer does not exist.")
        },
        _ => rejected(status: 405,field: "method",message: "Method not allowed."),
      }
    },
    "/api/logout" => {
      let result = try fromDb(result: await db.query(configuration: settings.database,operation: "session.delete",sql: "DELETE FROM sessions WHERE token_hash=$1 RETURNING json_build_object('id',token_hash)",parameters: [TextParameter(value: auth.tokenHash)]))
      let expired = try header(name: "set-cookie",value: "uno_session=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0")
      produce match result {
        None => rejected(status: 401,field: "session",message: "Session does not exist."),
        Some(encoded) => response(status: 200,reason: "OK",contentType: "application/json",body: encoded,headers: [expired]),
      }
    },
    _ => rejected(status: 404,field: "path",message: "Page does not exist."),
  }
}
function mutation(result: Option<String>,missing: String): Result<Response, Error> {
  return match result {
    None => rejected(status: 404,field: "id",message: missing),
    Some(text) => match codec.decode(input: text,using: contract.identityCodec) {
      Err(error) => failure(operation: "mutation.decode",message: inspect(error)), Ok(value) => jsonResponse(value: value,using: contract.identityCodec),
    },
  }
}
async function route(settings: Settings,request: Request): AsyncResult<Response, Error> {
  if (request.method != Get && request.method != Head) {
    if ((try requestHeader(request: request,name: "origin")) != Some(settings.origin)) { return rejected(status: 403,field: "origin",message: "Same-origin request required.") }
    if (bytes.toUtf8(of: request.body) == None) { return rejected(status: 400,field: "body",message: "Body must be valid UTF-8.") }
    if (request.method != Delete && (try requestHeader(request: request,name: "content-type")) != Some("application/json")) { return rejected(status: 415,field: "content-type",message: "application/json required.") }
  }
  if (string.length(of: request.query) > 1024) { return rejected(status: 400,field: "query",message: "Query exceeds 1024 characters.") }
  let values = try decodeRequest(result: contract.fields(encoded: request.query))
  return match request.path {
    "/" => if (request.method == Get || request.method == Head) { produce page(settings: settings,csrf: "",value: LandingScreen) } else { produce rejected(status: 405,field: "method",message: "Method not allowed.") },
    "/login" => if (request.method == Get || request.method == Head) { produce page(settings: settings,csrf: "",value: LoginScreen) } else { produce rejected(status: 405,field: "method",message: "Method not allowed.") },
    "/api/login" => if (request.method == Post) { produce await login(settings: settings,request: request) } else { produce rejected(status: 405,field: "method",message: "POST required.") },
    _ => if ((textLib.prefix(of: request.path,prefix: "/dist/") != None) || (textLib.prefix(of: request.path,prefix: "/assets/") != None) || (textLib.prefix(of: request.path,prefix: "/customers/") != None)) {
      produce asset(settings: settings,request: request)
    } else {
      let auth = try await authenticate(settings: settings,request: request)
      produce match auth {
        None => if ((textLib.prefix(of: request.path,prefix: "/api/") != None)) { produce rejected(status: 401,field: "session",message: "Authentication required.") } else { produce redirect(location: "/login",headers: []) },
        Some(value) => await protectedRoute(settings: settings,request: request,auth: value,values: values),
      }
    },
  }
}
function asset(settings: Settings,request: Request): Result<Response, Error> {
  if (request.method != Get && request.method != Head) { return rejected(status: 405,field: "method",message: "GET required.") }
  if (!(textLib.suffix(of: request.path,suffix: ".mjs") != None) && !(textLib.suffix(of: request.path,suffix: ".css") != None) && !(textLib.suffix(of: request.path,suffix: ".png") != None)) { return rejected(status: 415,field: "path",message: "Unsupported asset type.") }
  // Route dispatch admits only slash-prefixed asset namespaces. The filesystem
  // owner resolves every remaining component relative to the root descriptor.
  let relative = try match path.fromString(value: string.slice(of: request.path,from: 1,to: string.length(of: request.path))) {
    Err(error) => Err(Error(operation: "request.invalid",context: "path",message: error.message)), Ok(value) => Ok(value),
  }
  return match fs.readBytesBeneath(root: settings.assetRoot,relative: relative,maximumBytes: 8388608) {
    Err(error) => match error.kind {
      NotFound => rejected(status: 404,field: "path",message: "Asset does not exist."),
      InvalidInput => rejected(status: 400,field: "path",message: error.message),
      _ => failure(operation: "asset.read",message: inspect(error)),
    },
    Ok(contents) => {
      let kind = if ((textLib.suffix(of: request.path,suffix: ".mjs") != None)) { produce "text/javascript" } else if ((textLib.suffix(of: request.path,suffix: ".css") != None)) { produce "text/css" } else { produce "image/png" }
      produce httpResult(result: http.response(status: 200,reason: "OK",headers: [try header(name: "content-type",value: kind),try header(name: "x-content-type-options",value: "nosniff")],body: contents))
    },
  }
}
async function handle(input: RequestContext<Settings>): AsyncResult<Transition<Settings>, Error> {
  let response = match await route(settings: input.state,request: input.request) {
    Ok(value) => value,
    Err(error) => {
      io.eprint(message: "dashboard.request failed path=" + input.request.path + " error=" + inspect(error))
      produce if (error.operation == "request.invalid") { produce try rejected(status: 400,field: error.context,message: error.message) } else { produce try rejected(status: 500,field: "server",message: "Unable to complete request. Consult the server log.") }
    },
  }
  return Ok(Transition(state: input.state,response: response))
}
function timestamp(unit: void): Result<String, Error> {
  unit
  let milliseconds = try match clock.unixMilliseconds(unused: 0) | Ok(value) => Ok(value) | Err(error) => failure(operation: "clock",message: inspect(error))
  return match date.fromTime(ms: milliseconds) {
    Ok(now) => Ok(date.toUTCString(date: now)),
    Err(_) => failure(operation: "clock",message: "the wall clock is outside the calendar range"),
  }
}
export async function main(): AsyncResult<Int, Error> {
  let transport = try required(name: "DASHBOARD_DATABASE_TRANSPORT")
  if (transport != "local-plaintext") { return failure(operation: "configuration",message: "DASHBOARD_DATABASE_TRANSPORT must explicitly be local-plaintext; managed TLS databases are unsupported") }
  let host = try required(name: "DASHBOARD_PG_HOST")
  if (host != "127.0.0.1" && host != "localhost" && host != "::1") { return failure(operation: "configuration",message: "local-plaintext PostgreSQL must use a loopback host") }
  let configuration = try match pg.config(host: host,port: try integer(name: "DASHBOARD_PG_PORT"),user: try required(name: "DASHBOARD_PG_USER"),password: try required(name: "DASHBOARD_PG_PASSWORD"),database: try required(name: "DASHBOARD_PG_DATABASE"),timeoutMilliseconds: try integer(name: "DASHBOARD_PG_TIMEOUT_MS")) | Err(error) => failure(operation: "configuration",message: error.message) | Ok(value) => Ok(value)
  let salt = try match crypto.decodeBase64(of: try required(name: "DASHBOARD_PASSWORD_SALT_BASE64")) | Err(error) => failure(operation: "configuration",message: error.message) | Ok(value) => Ok(value)
  let passwordHash = try match crypto.decodeBase64(of: try required(name: "DASHBOARD_PASSWORD_HASH_BASE64")) | Err(error) => failure(operation: "configuration",message: error.message) | Ok(value) => Ok(value)
  let iterations = try integer(name: "DASHBOARD_PASSWORD_ITERATIONS")
  let sessionSeconds = try integer(name: "DASHBOARD_SESSION_SECONDS")
  if (bytes.length(of: salt) < 16 || bytes.length(of: passwordHash) != 32 || iterations < 100000 || iterations > 1000000 || sessionSeconds < 60 || sessionSeconds > 86400) { return failure(operation: "configuration",message: "salt needs >=16 bytes, hash exactly 32, PBKDF2 iterations 100000..1000000, session 60..86400 seconds") }
  let port = try integer(name: "DASHBOARD_PORT")
  if (port < 1 || port > 65535) { return failure(operation: "configuration",message: "DASHBOARD_PORT must be 1..65535") }
  let origin = try required(name: "DASHBOARD_ORIGIN")
  if (origin != "http://127.0.0.1:" + int.toString(of: port)) { return failure(operation: "configuration",message: "origin must explicitly match the local HTTP listener http://127.0.0.1:<port>") }
  let assetRoot = try match path.fromString(value: try required(name: "DASHBOARD_ASSET_ROOT")) {
    Err(error) => failure(operation: "configuration",message: inspect(error)), Ok(value) => Ok(value),
  }
  let settings = Settings(database: configuration,origin: origin,assetRoot: assetRoot,email: try required(name: "DASHBOARD_ADMIN_EMAIL"),salt: salt,passwordHash: passwordHash,iterations: iterations,sessionSeconds: sessionSeconds)
  // Fail startup on unavailable/mismatched schema, never expose fake dashboard data.
  try requireDb(result: await db.overview(configuration: configuration))
  try requireDb(result: await db.query(configuration: configuration,operation: "sessions.schema",sql: "SELECT json_build_object('count',COUNT(*)) FROM sessions",parameters: []))
  let address = try match net.bindAddress(host: "127.0.0.1",port: port) | Err(error) => failure(operation: "configuration",message: inspect(error)) | Ok(value) => Ok(value)
  let capacity = try match net.capacity(maximumRegistrations: try integer(name: "DASHBOARD_CONNECTION_CAPACITY")) | Err(error) => failure(operation: "configuration",message: inspect(error)) | Ok(value) => Ok(value)
  let backlog = try match net.backlog(maximumPending: try integer(name: "DASHBOARD_BACKLOG")) | Err(error) => failure(operation: "configuration",message: inspect(error)) | Ok(value) => Ok(value)
  let timeout = try match net.waitTimeout(milliseconds: try integer(name: "DASHBOARD_WAIT_MS")) | Err(error) => failure(operation: "configuration",message: inspect(error)) | Ok(value) => Ok(value)
  let webConfig = try web.config(address: address,capacity: capacity,backlog: backlog,waitTimeout: timeout,idle: WaitForRequests,maximumResponseBytes: try integer(name: "DASHBOARD_MAX_RESPONSE_BYTES"))
  let Opened(=running,actualPort) = try web.open(config: webConfig)
  io.print(message: "LISTEN " + int.toString(of: actualPort))
  return match await web.serve(running: running,state: settings,handle: handle,date: timestamp) {
    Err(error) => Err(error), Ok(_) => Ok(0),
  }
}

function decodeRequest<T>(result: Result<T,DecodeError>): Result<T,Error> {
  return match result {
    Ok(value) => Ok(value), Err(error) => Err(Error(operation: "request.invalid",context: error.path,message: error.message)),
  }
}
function pageNumber(value: String): Result<Int,Error> {
  return match int.fromString(of: value) {
    Err(_) => Err(Error(operation: "request.invalid",context: "page",message: "Page must be an integer.")),
    Ok(page) => if (page >= 1 && page <= 1000000) { produce Ok(page) } else { produce Err(Error(operation: "request.invalid",context: "page",message: "Page must be between 1 and 1000000.")) },
  }
}

function requestHeader(request: Request,name: String): Result<Option<String>,Error> {
  return match http.getSingleHeader(headers: request.headers,name: name) {
    Ok(value) => Ok(value), Err(error) => Err(Error(operation: "request.invalid",context: name,message: error.message)),
  }
}
