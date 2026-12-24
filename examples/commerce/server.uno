// The native storefront server. It validates its configuration, the catalog
// fixture and the build's assets before listening, then serves every route
// of the reference app (see README.md for the route table and deviations).
import "pkg:web/server" as web
import { type Config, type Error, Error, Opened, type RequestContext, type Transition, Transition, WaitForRequests } from "pkg:web/server"
import "uno:http" as http
import { type Request, type Response, type Header, type HttpError, type Method, Get, Head, Post, Put, Delete, Patch, Options } from "uno:http"
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:string" as string
import "uno:list" as list
import "uno:int" as int
import "uno:u8" as u8
import "uno:time/date" as date
import { type Date } from "uno:time/date"
import "uno:codec" as codec
import { type Codec } from "uno:codec"
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:json" as json
import "uno:json_value" as jsonValue
import { JsonObject, JsonString } from "uno:json_value"
import "uno:crypto" as crypto
import { type CryptoError } from "uno:crypto"
import "pkg:web/script_state" as scriptState
import "uno:html" as ui
import { type Node, type HtmlError } from "uno:html"
import { Keep, Drop } from "uno:core"
import "posix:net" as net
import "posix:env" as env
import "posix:fs" as fs
import "posix:path" as path
import { type Path } from "posix:path"
import "posix:clock" as clock
import "posix:io" as io
import "posix:crypto/random" as random
import { type SystemError, NotFound } from "posix:system"
import "file:./catalog.uno" as catalog
import { type Catalog, type Collection, type Page, type MenuItem, PngSize, FileProblem } from "file:./catalog.uno"
import "file:./product.uno" as product
import { type Product, type Image, Available, Listed } from "file:./product.uno"
import "file:./money.uno" as money
import "file:./cart.uno" as cart
import { type Cart, type ActionResult, ActionResult } from "file:./cart.uno"
import "file:./cart_store.uno" as store
import { type Store, type Uuid, type Outcome, Outcome } from "file:./cart_store.uno"
import "file:./sorting.uno" as sorting
import "file:./urlencoded.uno" as urlencoded
import { type Pair, Pair, type PathError } from "file:./urlencoded.uno"
import "file:./text.uno" as text
import { HasPrefix, NoPrefix } from "file:./text.uno"
import "file:./views.uno" as views
import { type Link, Link, Location, Shell, type FontPreload, PreloadFont, NoFontPreload, ServerRendered, ClientRendered } from "file:./views.uno"
import "file:./boot.uno" as boot
import { type PageState, PageState, type PageKind, HomePage, SearchPage, ProductPage, ContentPage, NotFoundPage, ErrorPage } from "file:./boot.uno"
import "file:./image_variants.uno" as variants
import { type Variants, type ImageEntry } from "file:./image_variants.uno"

// SHA-256 of the `catalog.schema.json` this port's decoder implements. A
// different schema file means the fixture format moved on: refuse to start
// (fixture README rule 12, as the reference does for a stale schema).
let schemaDigest: String = "a0d9b6b28dac80701bb76e8a87a7a78f01eadf7e803aa9d08277e2ed305c46ff"
// Bounds: the largest response is a fixture PNG (< 2 MiB); fixture files are
// read with this ceiling; the catalog itself is far smaller.
let maximumResponseBytes: Int = 16777216
let maximumFileBytes: Int = 8388608
let maximumCatalogBytes: Int = 4194304
let pageCacheControl: String = "private, no-cache, no-store, max-age=0, must-revalidate"
let fontLink: String = "</_next/static/media/Geist_Variable-s.p.70416cc0.woff2>; rel=preload; as=\"font\"; crossorigin=\"\"; type=\"font/woff2\""
let revalidateMessage: String = "Revalidation is not supported by the local catalog provider. The catalog is immutable for the lifetime of the server process; rebuild and restart to apply fixture changes."

type Settings = Settings(
  host: String,
  port: Int,
  catalogDirectory: Path,
  assetDirectory: Path,
  baseUrl: String,
  siteName: String,
  companyName: String,
  connectionCapacity: Int,
  backlog: Int,
)

/// The build's asset manifest (`assets.json`, written by build.mjs).
type AssetManifest = AssetManifest(
  format: String,
  openGraphSiteName: String,
  clientScript: String,
  clientScriptGzip: String,
)

let assetManifestSchema: Schema<AssetManifest> = schema.shape({
  format: schema.required(values: schema.string),
  openGraphSiteName: schema.required(values: schema.string),
  clientScript: schema.required(values: schema.string),
  clientScriptGzip: schema.required(values: schema.string),
})

/// Everything immutable after startup.
type App = App(
  settings: Settings,
  catalog: Catalog,
  shell: Shell,
  assets: AssetManifest,
  images: Variants,
  imageTags: List<ImageTag>,
  startedAt: String,
  year: Int,
  prerendered: Prerendered,
)

/// Markup of the immutable catalog rendered once at startup (the analog of
/// upstream's build-time prerender): the whole homepage body, every search
/// result tile, every related-products row and the footer variants.
type Prerendered = Prerendered(
  homeMain: String,
  resultItems: List<Rendered>,
  relatedSections: List<Rendered>,
  footers: List<Rendered>,
  otherFooter: String,
  /// The framed page state of every page kind, products by handle.
  pageStates: List<Rendered>,
)

/// Markup rendered for a key (a product handle or a pathname).
type Rendered = Rendered(key: String, html: String)

/// The weak ETag of one fixture image (`W/"<size hex>-<digest>"`).
type ImageTag = ImageTag(file: String, etag: String)

type State = State(app: App, carts: Store)

export async function main(): AsyncResult<Int, Error> {
  let settings = try readSettings(prefix: "UNO_COMMERCE_")
  let app = try startup(settings: settings)
  let config = try serverConfig(settings: settings)
  let Opened(=running, port) = try web.open(config: config)
  io.print(message: "LISTEN " + int.toString(of: port))
  io.print(message: "[local-catalog] loaded " + int.toString(of: countOf(items: catalog.products(of: app.catalog))) + " products from " + path.display(path: settings.catalogDirectory))
  let served = await web.serve(running: running, state: State(app: app, carts: store.emptyStore), handle: handle, date: httpDate)
  return match served {
    Err(error) => {
      io.eprint(message: inspect(error))
      produce Ok(1)
    },
    Ok(_) => Ok(0),
  }
}

// ---------------------------------------------------------------- startup

/// Every setting is required; nothing defaults (README "Configuration").
function readSettings(prefix: String): Result<Settings, Error> {
  let host = try required(name: prefix + "HOST")
  let port = try requiredInt(name: prefix + "PORT", minimum: 0, maximum: 65535)
  let catalogDirectory = try requiredPath(name: prefix + "CATALOG_DIR")
  let assetDirectory = try requiredPath(name: prefix + "ASSET_DIR")
  let baseUrl = try requiredOrigin(name: prefix + "BASE_URL")
  let siteName = try required(name: prefix + "SITE_NAME")
  let companyName = try required(name: prefix + "COMPANY_NAME")
  let connectionCapacity = try requiredInt(name: prefix + "CONNECTION_CAPACITY", minimum: 2, maximum: 4096)
  let backlog = try requiredInt(name: prefix + "BACKLOG", minimum: 1, maximum: 4096)
  return Ok(Settings(host: host, port: port, catalogDirectory: catalogDirectory, assetDirectory: assetDirectory, baseUrl: baseUrl, siteName: siteName, companyName: companyName, connectionCapacity: connectionCapacity, backlog: backlog))
}

function required(name: String): Result<String, Error> {
  return match env.get(name: name) {
    Err(error) => failure(operation: "commerce.config", context: name, message: error.message),
    Ok(None) => failure(operation: "commerce.config", context: name, message: "required environment variable is missing"),
    Ok(Some(value)) => value == "" ? failure(operation: "commerce.config", context: name, message: "required environment variable is empty") : Ok(value),
  }
}

function requiredInt(name: String, minimum: Int, maximum: Int): Result<Int, Error> {
  let raw = try required(name: name)
  return match int.fromString(of: raw) {
    Err(_) => failure(operation: "commerce.config", context: name, message: "must be an integer, got '" + raw + "'"),
    Ok(value) => value < minimum || value > maximum ? failure(operation: "commerce.config", context: name, message: "must be from " + int.toString(of: minimum) + " to " + int.toString(of: maximum)) : Ok(value),
  }
}

function requiredPath(name: String): Result<Path, Error> {
  let raw = try required(name: name)
  return match text.stripPrefix(of: raw, prefix: "/") {
    HasPrefix(_) => systemResult(value: path.fromString(value: raw), operation: "commerce.config", context: name),
    NoPrefix => failure(operation: "commerce.config", context: name, message: "must be an absolute path"),
  }
}

/// The origin upstream uses for metadata, robots and sitemap URLs.
function requiredOrigin(name: String): Result<String, Error> {
  let raw = try required(name: name)
  let rest = match text.stripPrefix(of: raw, prefix: "http://") | HasPrefix(after) => Some(after) | NoPrefix => match text.stripPrefix(of: raw, prefix: "https://") | HasPrefix(after) => Some(after) | NoPrefix => None
  let host = match rest | Some(after) => after | None => ""
  if (host == "" || string.contains(of: host, substring: "/")) {
    return failure(operation: "commerce.config", context: name, message: "must be an absolute http(s) origin without a trailing slash, such as http://localhost:3000")
  }
  return Ok(raw)
}

function serverConfig(settings: Settings): Result<Config, Error> {
  let address = try systemResult(value: net.bindAddress(host: settings.host, port: settings.port), operation: "commerce.config", context: "UNO_COMMERCE_HOST/UNO_COMMERCE_PORT")
  let capacity = try systemResult(value: net.capacity(maximumRegistrations: settings.connectionCapacity), operation: "commerce.config", context: "UNO_COMMERCE_CONNECTION_CAPACITY")
  let backlog = try systemResult(value: net.backlog(maximumPending: settings.backlog), operation: "commerce.config", context: "UNO_COMMERCE_BACKLOG")
  let timeout = try systemResult(value: net.waitTimeout(milliseconds: 1000), operation: "commerce.config", context: "reactor wait")
  return web.config(address: address, capacity: capacity, backlog: backlog, waitTimeout: timeout, idle: WaitForRequests, maximumResponseBytes: maximumResponseBytes)
}

function startup(settings: Settings): Result<App, Error> {
  let schemaText = try readFile(root: settings.catalogDirectory, relative: catalog.schemaFileName, maximum: maximumCatalogBytes)
  let digest = crypto.encodeHex(of: try cryptoResult(value: crypto.sha256Sync(of: schemaText), context: "schema digest"))
  if (digest != schemaDigest) {
    return failure(operation: "commerce.catalog", context: path.display(path: settings.catalogDirectory) + "/" + catalog.schemaFileName, message: "catalog.schema.json is out of date with the schema this port implements (sha256 " + digest + ", expected " + schemaDigest + "); update the port's decoder for the new fixture format")
  }
  let catalogBytes = try readFile(root: settings.catalogDirectory, relative: catalog.catalogFileName, maximum: maximumCatalogBytes)
  let source = try match bytes.toUtf8(of: catalogBytes) {
    None => failure(operation: "commerce.catalog", context: catalog.catalogFileName, message: "catalog.json is not valid UTF-8"),
    Some(value) => Ok(value),
  }
  let imagesDirectory = try systemResult(value: path.join(base: settings.catalogDirectory, child: try systemResult(value: path.fromString(value: "images"), operation: "commerce.catalog", context: "images")), operation: "commerce.catalog", context: "images")
  let loaded = try match catalog.load(source: source, pngSize: (file: String) => pngSize(directory: imagesDirectory, file: file)) {
    Err(error) => failure(operation: "commerce.catalog", context: "refusing to start: invalid fixture in " + path.display(path: settings.catalogDirectory), message: "\n  " + joinLines(items: error.problems)),
    Ok(value) => Ok(value),
  }
  let manifestBytes = try readFile(root: settings.assetDirectory, relative: "assets.json", maximum: 65536)
  let assets = try decodeText(source: manifestBytes, using: json.codec(using: assetManifestSchema), context: "assets.json")
  if (clientScriptName(name: assets.clientScript) == Invalid || assets.clientScriptGzip != assets.clientScript + ".gz") {
    return failure(operation: "commerce.assets", context: "assets.json", message: "clientScript must be client-<16 lowercase hex>.mjs and clientScriptGzip its .gz, got '" + assets.clientScript + "'")
  }
  if (assets.format != "uno-commerce-assets-v1") {
    return failure(operation: "commerce.assets", context: "assets.json", message: "unsupported asset manifest format '" + assets.format + "'")
  }
  // The pre-rendered Open Graph card shows the site name it was rendered for.
  if (assets.openGraphSiteName != settings.siteName) {
    return failure(operation: "commerce.assets", context: "assets.json openGraphSiteName", message: "the Open Graph image was rendered for '" + assets.openGraphSiteName + "' but UNO_COMMERCE_SITE_NAME is '" + settings.siteName + "'")
  }
  let stylesheet = try readText(root: settings.assetDirectory, relative: "upstream-tailwind.css")
  let toastStylesheet = try readText(root: settings.assetDirectory, relative: "sonner.css")
  let variantBytes = try readFile(root: settings.assetDirectory, relative: "image-variants/manifest.json", maximum: maximumFileBytes)
  let images = try decodeText(source: variantBytes, using: variants.manifestCodec, context: "image-variants/manifest.json")
  let missing = list.filter(over: catalogFiles(data: loaded), where: (file: String) => variants.lookup(manifest: images, file: file, width: 640) == None ? Keep : Drop)
  if (missing != []) {
    return failure(operation: "commerce.assets", context: "image-variants/manifest.json", message: "no pre-generated variants for " + inspect(missing) + "; rerun the build")
  }
  // Every served static file must exist before listening.
  let staticBytes = try requireFiles(root: settings.assetDirectory, files: ["favicon.ico", "opengraph-image.png", "Geist_Variable-s.p.70416cc0.woff2", assets.clientScript, assets.clientScriptGzip])
  io.print(message: "[assets] static files " + int.toString(of: staticBytes) + " bytes, client " + assets.clientScript)
  let imageTags = try fixtureImageTags(directory: imagesDirectory, files: catalogFiles(data: loaded), images: images)
  let now = try systemResult(value: clock.unixMilliseconds(unused: 0), operation: "commerce.startup", context: "wall clock")
  let started = try calendarDate(milliseconds: now, operation: "commerce.startup")
  let year = date.getUTCFullYear(date: started)
  return Ok(App(
    settings: settings,
    catalog: loaded,
    shell: Shell(stylesheet: stylesheet, toastStylesheet: toastStylesheet, clientScript: "/_uno/" + assets.clientScript),
    assets: assets,
    images: images,
    imageTags: imageTags,
    startedAt: date.toISOString(date: started),
    year: year,
    prerendered: try prerender(settings: settings, data: loaded, year: year),
  ))
}

function prerender(settings: Settings, data: Catalog, year: Int): Result<Prerendered, Error> {
  let footerMenu = menuLinks(items: catalog.footerMenu(of: data))
  let featured = catalog.featured(of: data)
  let homeFooter = views.footer(siteName: settings.siteName, companyName: settings.companyName, menu: footerMenu, pathname: "/", year: year)
  let homeNodes = list.append(item: homeFooter, onto: views.home(featured: featured, carousel: catalog.carousel(of: data)))
  let kinds = list.append(item: ErrorPage, onto: list.append(item: NotFoundPage, onto: list.append(item: ContentPage, onto: list.append(item: SearchPage, onto: list.prepend(item: HomePage, onto: list.map(over: catalog.products(of: data), transform: (item: Product) => ProductPage(product: item)))))))
  let pageStates = try framePageStates(kinds: kinds, data: data)
  let homeMain = try rendered(html: ui.render(node: ui.frag(children: homeNodes)), context: "home")
  let resultItems = try renderEach(fragments: list.map(over: catalog.products(of: data), transform: (item: Product) => Fragment(key: item.handle, node: views.resultItem(item: item))), reversed: [])
  let relatedSections = try renderEach(fragments: list.map(over: catalog.products(of: data), transform: (item: Product) => Fragment(key: item.handle, node: views.relatedProducts(related: catalog.recommendations(catalog: data, handle: item.handle)))), reversed: [])
  let footers = try renderEach(fragments: list.map(over: footerMenu, transform: (item: Link) => Fragment(key: item.path, node: views.footer(siteName: settings.siteName, companyName: settings.companyName, menu: footerMenu, pathname: item.path, year: year))), reversed: [])
  let otherFooter = try renderFooter(settings: settings, menu: footerMenu, pathname: "", year: year)
  return Ok(Prerendered(
    homeMain: homeMain,
    resultItems: resultItems,
    relatedSections: relatedSections,
    footers: footers,
    otherFooter: otherFooter,
    pageStates: pageStates,
  ))
}

function framePageStates(kinds: List<PageKind>, data: Catalog): Result<List<Rendered>, Error> {
  return match kinds {
    [] => Ok([]),
    [kind, ...rest] => {
      let state = PageState(
        page: kind,
        currencyCode: money.currencyCode(of: catalog.currency(of: data)),
        headerMenu: menuLinks(items: catalog.headerMenu(of: data)),
        collections: sidebarOf(data: data),
      )
      let encoded = try match codec.encode(value: state, using: boot.pageStateCodec) {
        Err(error) => failure(operation: "commerce.prerender", context: pageKey(kind: kind), message: "page state: " + error.path + " " + error.message),
        Ok(value) => Ok(value),
      }
      let framed = try frame(state: encoded, context: pageKey(kind: kind))
      let others = try framePageStates(kinds: rest, data: data)
      produce Ok(list.prepend(item: Rendered(key: pageKey(kind: kind), html: framed), onto: others))
    },
  }
}

function pageKey(kind: PageKind): String {
  return match kind {
    HomePage => "home",
    SearchPage => "search",
    ContentPage => "content",
    NotFoundPage => "not-found",
    ErrorPage => "error",
    ProductPage(item) => "product:" + item.handle,
  }
}

function frame(state: String, context: String): Result<String, Error> {
  return match scriptState.encode(of: state) {
    Err(error) => failure(operation: "commerce.render", context: context, message: "script state framing: " + error.message),
    Ok(value) => Ok(value),
  }
}

function renderFooter(settings: Settings, menu: List<Link>, pathname: String, year: Int): Result<String, Error> {
  return rendered(html: ui.render(node: views.footer(siteName: settings.siteName, companyName: settings.companyName, menu: menu, pathname: pathname, year: year)), context: "footer")
}

function rendered(html: Result<String, HtmlError>, context: String): Result<String, Error> {
  return match html {
    Ok(value) => Ok(value),
    Err(error) => failure(operation: "commerce.render", context: context, message: error.message),
  }
}

type Fragment = Fragment(key: String, node: Node)

function renderEach(fragments: List<Fragment>, reversed: List<Rendered>): Result<List<Rendered>, Error> {
  return match fragments {
    [] => Ok(list.reverse(of: reversed)),
    [fragment, ...rest] => {
      let html = try rendered(html: ui.render(node: fragment.node), context: fragment.key)
      produce renderEach(fragments: rest, reversed: list.prepend(item: Rendered(key: fragment.key, html: html), onto: reversed))
    },
  }
}

function renderedFor(items: List<Rendered>, key: String): Option<String> {
  return match list.head(of: list.filter(over: items, where: (item: Rendered) => item.key == key ? Keep : Drop)) {
    None => None,
    Some(found) => Some(found.html),
  }
}

/// The tiles of these products, in order: prerendered, since every catalog
/// product has one.
function resultNodes(app: App, items: List<Product>): List<Node> {
  return list.map(over: items, transform: (item: Product) => match renderedFor(items: app.prerendered.resultItems, key: item.handle) {
    Some(html) => ui.raw(trustedHtml: html),
    None => views.resultItem(item: item),
  })
}

type Validity = | Valid | Invalid

// `client-[0-9a-f]{16}.mjs`
function clientScriptName(name: String): Validity {
  return match text.stripPrefix(of: name, prefix: "client-") {
    NoPrefix => Invalid,
    HasPrefix(rest) => string.length(of: rest) == 20 && string.slice(of: rest, from: 16, to: 20) == ".mjs" && hexOnly(value: string.slice(of: rest, from: 0, to: 16), at: 0) == Valid ? Valid : Invalid,
  }
}

function hexOnly(value: String, at: Int): Validity {
  if (at >= string.length(of: value)) {
    return Valid
  }
  let next = plus(left: at, right: 1)
  return string.contains(of: "0123456789abcdef", substring: string.slice(of: value, from: at, to: next)) ? hexOnly(value: value, at: next) : Invalid
}

function catalogFiles(data: Catalog): List<String> {
  return list.fold(over: catalog.products(of: data), from: [], with: (done: List<String>, item: Product) => list.fold(over: product.images(of: item.gallery), from: done, with: (inner: List<String>, image: Image) => list.append(item: image.file, onto: inner)))
}

function pngSize(directory: Path, file: String): Result<PngSize, FileProblem> {
  let relative = try match path.fromString(value: file) | Ok(value) => Ok(value) | Err(error) => Err(FileProblem(message: file + ": " + error.message))
  return match fs.readBytesRangeBeneath(root: directory, relative: relative, offset: 0, maximumBytes: 24) {
    Err(error) => Err(FileProblem(message: file + ": " + inspect(error.kind) + " " + error.message)),
    Ok(header) => bytes.length(of: header) < 24 || bytes.toIntList(of: bytes.slice(of: header, from: 0, to: 8)) != [137, 80, 78, 71, 13, 10, 26, 10] || bytes.toUtf8(of: bytes.slice(of: header, from: 12, to: 16)) != Some("IHDR")
      ? Err(FileProblem(message: file + " is not a PNG file"))
      : Ok(PngSize(width: readU32(of: header, at: 16), height: readU32(of: header, at: 20))),
  }
}

function readU32(of: Bytes, at: Int): Int {
  return list.fold(over: bytes.toIntList(of: bytes.slice(of: of, from: at, to: plus(left: at, right: 4))), from: 0, with: (value: Int, byte: Int) => plus(left: times(left: value, right: 256), right: byte))
}

// The weak ETag of a fixture image derives from the source digest the
// image build recorded; the file's byte length must still match it, so a
// fixture image changed after the build refuses to start (stale variants).
function fixtureImageTags(directory: Path, files: List<String>, images: Variants): Result<List<ImageTag>, Error> {
  return match files {
    [] => Ok([]),
    [file, ...rest] => {
      let contents = try readFile(root: directory, relative: file, maximum: maximumFileBytes)
      let recorded: ImageEntry = try match variants.entry(manifest: images, file: file) {
        None => failure(operation: "commerce.assets", context: file, message: "no image variants were generated for this fixture image; rerun the build"),
        Some(found) => Ok(found),
      }
      if (recorded.sourceBytes != bytes.length(of: contents)) {
        produce failure(operation: "commerce.assets", context: file, message: "the fixture image changed after its variants were generated; rerun the build")
      }
      let tag = ImageTag(file: file, etag: "W/\"" + hex(value: recorded.sourceBytes) + "-" + string.slice(of: recorded.sourceSha256, from: 0, to: 12) + "\"")
      let others = try fixtureImageTags(directory: directory, files: rest, images: images)
      produce Ok(list.prepend(item: tag, onto: others))
    },
  }
}

/// Total bytes of the files, all of which must be readable.
function requireFiles(root: Path, files: List<String>): Result<Int, Error> {
  return match files {
    [] => Ok(0),
    [file, ...rest] => {
      let contents = try readFile(root: root, relative: file, maximum: maximumFileBytes)
      let others = try requireFiles(root: root, files: rest)
      produce Ok(plus(left: bytes.length(of: contents), right: others))
    },
  }
}

// ---------------------------------------------------------------- requests

async function handle(input: RequestContext<State>): AsyncResult<Transition<State>, Error> {
  let outcome = try route(state: input.state, request: input.request)
  return Ok(Transition(state: State(app: input.state.app, carts: outcome.carts), response: outcome.response))
}

type Routed = Routed(response: Response, carts: Store)

function route(state: State, request: Request): Result<Routed, Error> {
  // Next.js normalizes `//x` and trailing slashes with a permanent redirect.
  return match redirectTarget(pathname: request.path) {
    Some(target) => Ok(routed(response: try redirect(location: request.query == "" ? target : target + "?" + request.query), carts: state.carts)),
    None => match text.stripPrefix(of: request.path, prefix: "/api/cart") {
      HasPrefix(action) => cartAction(state: state, request: request, action: action),
      NoPrefix => Ok(routed(response: try routeRead(app: state.app, carts: state.carts, request: request), carts: state.carts)),
    },
  }
}

function routed(response: Response, carts: Store): Routed {
  return Routed(response: response, carts: carts)
}

/// Every route that does not change the cart store.
function routeRead(app: App, carts: Store, request: Request): Result<Response, Error> {
  if (request.path == "/api/revalidate") {
    return revalidate(request: request)
  }
  if (request.path == "/_next/image") {
    return optimizedImage(app: app, request: request)
  }
  return match pathSegments(pathname: request.path) {
    Err(problem) => internalError(request: request, message: problem.message),
    Ok(segments) => routePath(app: app, carts: carts, request: request, segments: segments),
  }
}

function routePath(app: App, carts: Store, request: Request, segments: List<String>): Result<Response, Error> {
  let params = urlencoded.parse(query: request.query)
  let cookie = cookieValue(cookies: parseCookies(request: request), name: "cartId")
  let cartId = store.find(store: carts, cookie: cookie)
  warnUnknownCart(cookie: cookie, found: cartId)
  let visitor = Visitor(cart: match cartId | None => None | Some(id) => Some(store.view(store: carts, id: id, data: app.catalog)))
  let kind = routeKind(segments: segments, clientScript: app.assets.clientScript)
  return match methodPolicy(kind: kind, method: request.method) {
    Serve => serveRoute(app: app, request: request, segments: segments, params: params, visitor: visitor),
    Refuse => refuseMethod(kind: kind, request: request),
  }
}

/// How the reference's routes answer methods other than GET/HEAD (observed
/// on Next.js 15.6.0-canary.60): prerendered pages and metadata files 405,
/// dynamic pages render for any method but OPTIONS (400), the dynamic
/// sitemap handler answers OPTIONS with 204, public files 500, and unmatched
/// paths 404 for every method.
type RouteKind = | StaticRoute | DynamicPage | SitemapRoute | PublicFile | ImageRoute | OtherRoute
type MethodPolicy = | Serve | Refuse

function routeKind(segments: List<String>, clientScript: String): RouteKind {
  return match segments {
    [] | ["search"] | ["robots.txt"] | ["favicon.ico"] | ["opengraph-image"] => StaticRoute,
    ["sitemap.xml"] => SitemapRoute,
    [_, "opengraph-image"] | ["search", _, "opengraph-image"] => ImageRoute,
    ["_next", "static", "media", _] | ["catalog", "images", _] => PublicFile,
    ["_uno", script] => script == clientScript ? PublicFile : OtherRoute,
    ["search", _] | ["product", _] | [_] => DynamicPage,
    _ => OtherRoute,
  }
}

function methodPolicy(kind: RouteKind, method: Method): MethodPolicy {
  return match method {
    Get | Head => Serve,
    Post | Put | Delete | Patch => match kind | DynamicPage | OtherRoute | ImageRoute => Serve | _ => Refuse,
    _ => match kind | OtherRoute | ImageRoute => Serve | _ => Refuse,
  }
}

function refuseMethod(kind: RouteKind, request: Request): Result<Response, Error> {
  let allow = try headerList(pairs: [["allow", "GET"], ["allow", "HEAD"]])
  return match kind {
    StaticRoute => httpResult(value: http.response(status: 405, reason: "Method Not Allowed", headers: allow, body: bytes.fromUtf8(of: "Method Not Allowed")), context: request.path),
    SitemapRoute => request.method == Options
      ? httpResult(value: http.response(status: 204, reason: "No Content", headers: try headerList(pairs: [["allow", "GET, HEAD, OPTIONS"]]), body: bytes.empty), context: request.path)
      : emptyResponse(status: 405, reason: "Method Not Allowed", headers: []),
    PublicFile => httpResult(value: http.response(status: 500, reason: "Internal Server Error", headers: concatHeaders(left: allow, right: try headerList(pairs: [["content-type", "text/plain"]])), body: bytes.fromUtf8(of: "Internal Server Error")), context: request.path),
    DynamicPage => emptyResponse(status: 400, reason: "Bad Request", headers: []),
    ImageRoute | OtherRoute => emptyResponse(status: 405, reason: "Method Not Allowed", headers: allow),
  }
}

function serveRoute(app: App, request: Request, segments: List<String>, params: List<Pair>, visitor: Visitor): Result<Response, Error> {
  return match segments {
    [] => page(app: app, visitor: visitor, request: request, model: homeModel(app: app)),
    ["search"] => page(app: app, visitor: visitor, request: request, model: searchModel(app: app, location: Location(pathname: "/search", params: params))),
    ["search", handle] => page(app: app, visitor: visitor, request: request, model: collectionModel(app: app, handle: handle, location: Location(pathname: request.path, params: params))),
    ["product", handle] => page(app: app, visitor: visitor, request: request, model: try productModel(app: app, handle: handle, params: params)),
    ["sitemap.xml"] => sitemap(app: app),
    ["robots.txt"] => textResponse(status: 200, reason: "OK", contentType: "text/plain", cacheControl: "public, max-age=0, must-revalidate", body: "User-Agent: *\n\nHost: " + app.settings.baseUrl + "\nSitemap: " + app.settings.baseUrl + "/sitemap.xml\n"),
    ["favicon.ico"] => staticFile(app: app, request: request, file: "favicon.ico", contentType: "image/x-icon", cacheControl: "public, max-age=0, must-revalidate"),
    ["opengraph-image"] => staticFile(app: app, request: request, file: "opengraph-image.png", contentType: "image/png", cacheControl: "public, max-age=0, must-revalidate"),
    // Upstream defect kept: these image routes read `params` without awaiting it.
    [_, "opengraph-image"] | ["search", _, "opengraph-image"] => emptyResponse(status: 500, reason: "Internal Server Error", headers: []),
    ["_next", "static", "media", "Geist_Variable-s.p.70416cc0.woff2"] => staticFile(app: app, request: request, file: "Geist_Variable-s.p.70416cc0.woff2", contentType: "font/woff2", cacheControl: "public, max-age=31536000, immutable"),
    ["_uno", script] => script == app.assets.clientScript ? clientScript(app: app, request: request) : notFoundPage(app: app, visitor: visitor, request: request),
    ["catalog", "images", file] => fixtureImage(app: app, request: request, file: file, visitor: visitor),
    [handle] => page(app: app, visitor: visitor, request: request, model: contentModel(app: app, handle: handle)),
    _ => notFoundPage(app: app, visitor: visitor, request: request),
  }
}

/// Upstream logs a cookie naming no cart of this process and treats the
/// visitor as cartless; the browser then creates a new cart.
function warnUnknownCart(cookie: Option<String>, found: Option<Uuid>): void {
  return match cookie {
    None => void,
    Some(value) => found == None ? io.eprint(message: "[local-catalog] cartId cookie '" + value + "' names no cart in this process; treating the visitor as cartless") : void,
  }
}

/// `//x` collapses, and a trailing slash is removed (both permanently).
function redirectTarget(pathname: String): Option<String> {
  if (pathname == "/") {
    return None
  }
  let length = string.length(of: pathname)
  let trailing = string.slice(of: pathname, from: minus(left: length, right: 1), to: length) == "/"
  let doubled = string.contains(of: pathname, substring: "//")
  if (!trailing && !doubled) {
    return None
  }
  let segments = list.filter(over: text.split(of: pathname, separator: "/"), where: (segment: String) => segment == "" ? Drop : Keep)
  return Some("/" + joinWith(items: segments, separator: "/"))
}

/// Percent-decoded path segments; a malformed escape is a 500 upstream.
function pathSegments(pathname: String): Result<List<String>, PathError> {
  return decodeAll(segments: list.filter(over: text.split(of: pathname, separator: "/"), where: (segment: String) => segment == "" ? Drop : Keep))
}

function decodeAll(segments: List<String>): Result<List<String>, PathError> {
  return match segments {
    [] => Ok([]),
    [first, ...rest] => {
      let decoded = try urlencoded.decodePathSegment(segment: first)
      let others = try decodeAll(segments: rest)
      produce Ok(list.prepend(item: decoded, onto: others))
    },
  }
}

/// Cookie header pairs as Next.js parses them (split on `; *`, first `=`).
function parseCookies(request: Request): List<Pair> {
  return match http.getHeader(headers: request.headers, name: "cookie") {
    None => [],
    Some(header) => list.map(over: list.filter(over: text.split(of: header, separator: ";"), where: (part: String) => text.trim(of: part) == "" ? Drop : Keep), transform: (part: String) => {
      let pair = text.trim(of: part)
      produce match text.split(of: pair, separator: "=") {
        [name] => Pair(name: name, value: "true"),
        [name, ...rest] => Pair(name: name, value: decodeCookie(value: joinWith(items: rest, separator: "="))),
        [] => Pair(name: "", value: ""),
      }
    }),
  }
}

function decodeCookie(value: String): String {
  return match urlencoded.decodePathSegment(segment: value) | Ok(decoded) => decoded | Err(_) => value
}

/// The last value wins, as in the cookie map upstream builds.
function cookieValue(cookies: List<Pair>, name: String): Option<String> {
  return list.fold(over: cookies, from: None, with: (found: Option<String>, pair: Pair) => pair.name == name ? Some(pair.value) : found)
}

// ---------------------------------------------------------------- pages

/// The visitor's server cart for this request.
type Visitor = Visitor(cart: Option<Cart>)

type Status = | Found | NotFoundStatus

/// One rendered page: metadata, head preloads, the `<main>` content, the
/// navbar's search text, the boot page and the HTTP status.
type PageModel = PageModel(
  metadata: List<Node>,
  preloads: List<Node>,
  main: List<Node>,
  query: String,
  boot: PageKind,
  status: Status,
  /// Whether the head preloads the Geist font (the reference omits it on
  /// the not-found UI of product and CMS routes only).
  font: FontPreload,
)

function homeModel(app: App): PageModel {
  let featured = catalog.featured(of: app.catalog)
  return PageModel(
    metadata: metadata(app: app, title: app.settings.siteName, description: Some("High-performance ecommerce store built with Next.js, Vercel, and Shopify."), image: OgRoute(route: "/opengraph-image?7c11154896597f01"), extra: [views.metaProperty(property: "og:type", content: "website")], robots: Indexable),
    preloads: views.homePreloads(featured: featured),
    main: [ui.raw(trustedHtml: app.prerendered.homeMain)],
    query: "",
    boot: HomePage,
    status: Found,
    font: PreloadFont,
  )
}

function searchModel(app: App, location: Location): PageModel {
  let queries = urlencoded.allValues(pairs: location.params, name: "q")
  let sort = sorting.fromSlug(slug: singleValue(pairs: location.params, name: "sort"))
  let searchMetadata = metadata(app: app, title: "Search | " + app.settings.siteName, description: Some("Search for products in the store."), image: OgRoute(route: "/opengraph-image?7c11154896597f01"), extra: [], robots: Indexable)
  return match queries {
    // A repeated `q` reaches the provider as an array and is rejected:
    // the root error boundary replaces the page (upstream behaviour).
    [_, _, ..._] => {
      io.eprint(message: "[local-catalog] getProducts failed: TypeError: query must be a string, got " + joinWith(items: queries, separator: ","))
      produce PageModel(metadata: searchMetadata, preloads: [], main: [views.errorCard], query: queryText(params: location.params), boot: ErrorPage, status: Found, font: PreloadFont)
    },
    _ => {
      let query = match queries | [only] => only | _ => ""
      produce PageModel(
        metadata: searchMetadata,
        preloads: [],
        main: views.searchLayout(collections: sidebar(app: app), location: location, content: views.searchResults(query: query, items: resultNodes(app: app, items: catalog.search(catalog: app.catalog, query: query, sort: sort))), footerNode: footerNode(app: app, pathname: location.pathname)),
        query: query,
        boot: SearchPage,
        status: Found,
        font: PreloadFont,
      )
    },
  }
}

function collectionModel(app: App, handle: String, location: Location): PageModel {
  return match catalog.collectionByHandle(catalog: app.catalog, handle: handle) {
    None => notFoundModel(app: app, query: queryText(params: location.params), status: Found, font: PreloadFont),
    Some(found) => PageModel(
      metadata: metadata(app: app, title: found.seo.title + " | " + app.settings.siteName, description: Some(found.seo.description), image: OgRoute(route: "/search/" + handle + "/opengraph-image?4ba760636779f559"), extra: [], robots: Indexable),
      preloads: [],
      main: views.searchLayout(collections: sidebar(app: app), location: location, content: views.collectionResults(items: resultNodes(app: app, items: catalog.collectionProducts(catalog: app.catalog, handle: handle, sort: sorting.fromSlug(slug: singleValue(pairs: location.params, name: "sort"))))), footerNode: footerNode(app: app, pathname: location.pathname)),
      query: queryText(params: location.params),
      boot: SearchPage,
      status: Found,
      font: PreloadFont,
    ),
  }
}

function productModel(app: App, handle: String, params: List<Pair>): Result<PageModel, Error> {
  return match catalog.productByHandle(catalog: app.catalog, handle: handle) {
    None => Ok(notFoundModel(app: app, query: queryText(params: params), status: Found, font: NoFontPreload)),
    Some(item) => {
      let jsonLd = try productJsonLd(item: item)
      let related = match renderedFor(items: app.prerendered.relatedSections, key: handle) | Some(html) => ui.raw(trustedHtml: html) | None => views.relatedProducts(related: catalog.recommendations(catalog: app.catalog, handle: handle))
      let indexable = product.visibility(of: item) == Listed ? Indexable : NoIndex
      let featured = item.gallery.featured
      let imageUrl = app.settings.baseUrl + product.imageUrl(of: featured)
      produce Ok(PageModel(
        metadata: metadata(app: app, title: item.seo.title + " | " + app.settings.siteName, description: Some(item.seo.description), image: ProductImage(url: imageUrl, width: int.toString(of: featured.width), height: int.toString(of: featured.height), alt: featured.altText), extra: [], robots: indexable),
        preloads: views.productPreloads(item: item, params: params),
        main: views.productPage(item: item, params: params, jsonLd: jsonLd, relatedSection: related, footerNode: footerNode(app: app, pathname: "/product/" + handle)),
        query: queryText(params: params),
        boot: ProductPage(product: item),
        status: Found,
        font: PreloadFont,
      ))
    },
  }
}

function contentModel(app: App, handle: String): PageModel {
  return match catalog.pageByHandle(catalog: app.catalog, handle: handle) {
    None => notFoundModel(app: app, query: "", status: Found, font: NoFontPreload),
    Some(found) => PageModel(
      metadata: metadata(app: app, title: found.seo.title + " | " + app.settings.siteName, description: Some(found.seo.description), image: OgRoute(route: "/" + handle + "/opengraph-image?b7ce0e8db2d833d8"), extra: [
        views.metaProperty(property: "og:type", content: "article"),
        views.metaProperty(property: "article:published_time", content: found.createdAt),
        views.metaProperty(property: "article:modified_time", content: found.updatedAt),
      ], robots: Indexable),
      preloads: [],
      main: views.cmsPage(title: found.title, body: found.body, updated: views.longDate(timestamp: found.updatedAt), footerNode: footerNode(app: app, pathname: "/" + handle)),
      query: "",
      boot: ContentPage,
      status: Found,
      font: PreloadFont,
    ),
  }
}

/// The not-found UI. Routes that exist but whose data is missing answer 200
/// with `noindex` (the reference streams its partially prerendered shell
/// first); paths matching no route answer a real 404.
function notFoundModel(app: App, query: String, status: Status, font: FontPreload): PageModel {
  let robots = match status | Found => [views.metaName(name: "robots", content: "noindex")] | NotFoundStatus => []
  return PageModel(
    // The reference's not-found document carries two titles whose order
    // depends on streaming timing; the settled page reads "Acme Store".
    metadata: concat(parts: [metadata(app: app, title: app.settings.siteName, description: None, image: OgRoute(route: "/opengraph-image?7c11154896597f01"), extra: [], robots: Indexable), [views.title(of: "404: This page could not be found.")], robots]),
    preloads: [],
    main: [views.notFound(source: match status | Found => ClientRendered | NotFoundStatus => ServerRendered)],
    query: query,
    boot: NotFoundPage,
    status: status,
    font: font,
  )
}

function notFoundPage(app: App, visitor: Visitor, request: Request): Result<Response, Error> {
  return page(app: app, visitor: visitor, request: request, model: notFoundModel(app: app, query: "", status: NotFoundStatus, font: PreloadFont))
}

type Robots = | Indexable | NoIndex
type OgImage = | OgRoute(route: String) | ProductImage(url: String, width: String, height: String, alt: String)

/// Next.js metadata: title, description, robots, Open Graph and Twitter.
function metadata(app: App, title: String, description: Option<String>, image: OgImage, extra: List<Node>, robots: Robots): List<Node> {
  let described = match description | Some(content) => [content] | None => []
  let robotsTags = match robots {
    Indexable => match image | ProductImage(url: _, width: _, height: _, alt: _) => [views.metaName(name: "robots", content: "index, follow"), views.metaName(name: "googlebot", content: "index, follow")] | OgRoute(_) => [views.metaName(name: "robots", content: "index, follow")],
    NoIndex => [views.metaName(name: "robots", content: "noindex, nofollow"), views.metaName(name: "googlebot", content: "noindex, nofollow")],
  }
  let ogImage = match image {
    OgRoute(route) => [views.metaProperty(property: "og:image:type", content: "image/png"), views.metaProperty(property: "og:image", content: app.settings.baseUrl + route)],
    ProductImage(url, width, height, alt) => [views.metaProperty(property: "og:image", content: url), views.metaProperty(property: "og:image:width", content: width), views.metaProperty(property: "og:image:height", content: height), views.metaProperty(property: "og:image:alt", content: alt)],
  }
  let twitterImage = match image {
    OgRoute(route) => [views.metaName(name: "twitter:image:type", content: "image/png"), views.metaName(name: "twitter:image", content: app.settings.baseUrl + route)],
    ProductImage(url, width, height, alt) => [views.metaName(name: "twitter:image", content: url), views.metaName(name: "twitter:image:width", content: width), views.metaName(name: "twitter:image:height", content: height), views.metaName(name: "twitter:image:alt", content: alt)],
  }
  return concat(parts: [
    [views.title(of: title)],
    list.map(over: described, transform: (content: String) => views.metaName(name: "description", content: content)),
    robotsTags,
    [views.metaProperty(property: "og:title", content: title)],
    list.map(over: described, transform: (content: String) => views.metaProperty(property: "og:description", content: content)),
    ogImage,
    extra,
    [views.metaName(name: "twitter:card", content: "summary_large_image"), views.metaName(name: "twitter:title", content: title)],
    list.map(over: described, transform: (content: String) => views.metaName(name: "twitter:description", content: content)),
    twitterImage,
  ])
}

/// The JSON-LD `Product` object, serialized like `JSON.stringify`.
function productJsonLd(item: Product): Result<String, Error> {
  let currency = money.currencyCode(of: product.minPrice(of: item).currency)
  let offers = JsonObject({
    "@type": JsonString("AggregateOffer"),
    "availability": JsonString(product.availability(of: item) == Available ? "https://schema.org/InStock" : "https://schema.org/OutOfStock"),
    "priceCurrency": JsonString(currency),
    "highPrice": JsonString(money.amount(of: product.maxPrice(of: item))),
    "lowPrice": JsonString(money.amount(of: product.minPrice(of: item))),
  })
  let value = JsonObject({
    "@context": JsonString("https://schema.org"),
    "@type": JsonString("Product"),
    "name": JsonString(item.title),
    "description": JsonString(item.description),
    "image": JsonString(product.imageUrl(of: item.gallery.featured)),
    "offers": offers,
  })
  return match jsonValue.stringify(value: value) {
    Ok(encoded) => Ok(encoded),
    Err(error) => failure(operation: "commerce.render", context: "JSON-LD of " + item.handle, message: error.message),
  }
}

/// The prerendered footer: the variant whose menu link is the pathname.
function footerNode(app: App, pathname: String): Node {
  return ui.raw(trustedHtml: match renderedFor(items: app.prerendered.footers, key: pathname) | Some(html) => html | None => app.prerendered.otherFooter)
}

function menuLinks(items: List<MenuItem>): List<Link> {
  return list.map(over: items, transform: (item: MenuItem) => Link(title: item.title, path: item.path))
}

/// The search sidebar: "All", then the listed collections.
function sidebar(app: App): List<Link> {
  return sidebarOf(data: app.catalog)
}

function sidebarOf(data: Catalog): List<Link> {
  return list.prepend(item: Link(title: "All", path: "/search"), onto: list.map(over: catalog.listedCollections(of: data), transform: (item: Collection) => Link(title: item.title, path: "/search/" + item.handle)))
}

/// The navbar search input shows `searchParams.get("q")`.
function queryText(params: List<Pair>): String {
  return match urlencoded.firstValue(pairs: params, name: "q") | Some(value) => value | None => ""
}

/// A parameter read as a string upstream: absent or repeated is `None`.
function singleValue(pairs: List<Pair>, name: String): Option<String> {
  return match urlencoded.allValues(pairs: pairs, name: name) | [only] => Some(only) | _ => None
}

function page(app: App, visitor: Visitor, request: Request, model: PageModel): Result<Response, Error> {
  let pageState = try match renderedFor(items: app.prerendered.pageStates, key: pageKey(kind: model.boot)) {
    Some(framed) => Ok(framed),
    None => failure(operation: "commerce.render", context: request.path, message: "no prerendered page state for " + pageKey(kind: model.boot)),
  }
  let cartWire = try match codec.encode(value: visitor.cart, using: boot.cartStateCodec) {
    Err(error) => failure(operation: "commerce.render", context: request.path, message: "cart state: " + error.path + " " + error.message),
    Ok(value) => Ok(value),
  }
  let cartState = try frame(state: cartWire, context: request.path)
  let quantity = match visitor.cart | Some(current) => cart.totalQuantity(of: current) | None => 0
  let nav = views.navbar(siteName: app.settings.siteName, menu: menuLinks(items: catalog.headerMenu(of: app.catalog)), query: model.query, cartQuantity: quantity)
  let html = try rendered(html: views.document(shell: app.shell, head: views.head(shell: app.shell, preloads: model.preloads, metadata: model.metadata, font: model.font), nav: nav, main: model.main, pageState: pageState, cartState: cartState), context: request.path)
  let status = match model.status | Found => 200 | NotFoundStatus => 404
  let headers = try headerList(pairs: [
    ["cache-control", pageCacheControl],
    ["content-type", "text/html; charset=utf-8"],
    ["link", fontLink],
  ])
  return httpResult(value: http.response(status: status, reason: status == 200 ? "OK" : "Not Found", headers: headers, body: bytes.fromUtf8(of: html)), context: request.path)
}

// ---------------------------------------------------------------- sitemap

function sitemap(app: App): Result<Response, Error> {
  let now = try systemResult(value: clock.unixMilliseconds(unused: 0), operation: "commerce.sitemap", context: "wall clock")
  let today = try calendarDate(milliseconds: now, operation: "commerce.sitemap")
  let entries = concat(parts: [
    [SitemapEntry(url: app.settings.baseUrl, modified: date.toISOString(date: today))],
    [SitemapEntry(url: app.settings.baseUrl + "/search", modified: app.startedAt)],
    list.map(over: catalog.listedCollections(of: app.catalog), transform: (item: Collection) => SitemapEntry(url: app.settings.baseUrl + "/search/" + item.handle, modified: item.updatedAt)),
    list.map(over: catalog.search(catalog: app.catalog, query: "", sort: sorting.relevance), transform: (item: Product) => SitemapEntry(url: app.settings.baseUrl + "/product/" + item.handle, modified: item.updatedAt)),
    list.map(over: catalog.pages(of: app.catalog), transform: (item: Page) => SitemapEntry(url: app.settings.baseUrl + "/" + item.handle, modified: item.updatedAt)),
  ])
  let body = list.fold(over: entries, from: "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n", with: (done: String, entry: SitemapEntry) => done + "<url>\n<loc>" + ui.escape(value: entry.url) + "</loc>\n<lastmod>" + entry.modified + "</lastmod>\n</url>\n") + "</urlset>\n"
  return textResponse(status: 200, reason: "OK", contentType: "application/xml", cacheControl: "public, max-age=0, must-revalidate", body: body)
}

type SitemapEntry = SitemapEntry(url: String, modified: String)

// ---------------------------------------------------------------- revalidate

function revalidate(request: Request): Result<Response, Error> {
  if (request.method != Post) {
    return emptyResponse(status: 405, reason: "Method Not Allowed", headers: [])
  }
  let topic = match http.getHeader(headers: request.headers, name: "x-shopify-topic") | Some(value) => value | None => "none"
  io.eprint(message: "[local-catalog] Rejected revalidation request (topic: " + topic + ", url: /api/revalidate); restart the server to load a changed fixture")
  let body = try errorBody(message: revalidateMessage)
  return textResponse(status: 501, reason: "Not Implemented", contentType: "application/json", cacheControl: "", body: body)
}

// ---------------------------------------------------------------- cart API

type CartRequest =
  | CreateCart
  | AddItem(variantId: Option<String>)
  | UpdateItem(variantId: String, quantity: Int)
  | RemoveItem(variantId: String)
  | Checkout

type AddBody = AddBody(merchandiseId: Option<String>)
type UpdateBody = UpdateBody(merchandiseId: String, quantity: Int)
type RemoveBody = RemoveBody(merchandiseId: String)

let addBody: Schema<AddBody> = schema.shape({ merchandiseId: schema.required(values: schema.nullable(values: schema.string)) })
let updateBody: Schema<UpdateBody> = schema.shape({ merchandiseId: schema.required(values: schema.string), quantity: schema.required(values: schema.int) })
let removeBody: Schema<RemoveBody> = schema.shape({ merchandiseId: schema.required(values: schema.string) })

/// The browser's replacement for upstream's server actions. Each answers the
/// action's status text and the server cart (`cart.actionResultCodec`).
function cartAction(state: State, request: Request, action: String): Result<Routed, Error> {
  if (request.method != Post) {
    return Ok(routed(response: try methodNotAllowed(request: request), carts: state.carts))
  }
  return match parseCartRequest(action: action, body: request.body) {
    Err(problem) => {
      io.eprint(message: "commerce.cart rejected " + request.path + ": " + problem.message)
      produce Ok(routed(response: try jsonError(status: 400, reason: "Bad Request", message: problem.message), carts: state.carts))
    },
    Ok(parsed) => performCart(state: state, request: request, parsed: parsed),
  }
}

function performCart(state: State, request: Request, parsed: CartRequest): Result<Routed, Error> {
  let cookie = cookieValue(cookies: parseCookies(request: request), name: "cartId")
  let app = state.app
  let freshId = try newUuid(purpose: request.path)
  return match parsed {
    CreateCart => {
      let next = store.create(store: state.carts, id: freshId)
      let body = try encodeResult(value: ActionResult(message: None, cart: Some(store.view(store: next, id: freshId, data: app.catalog))))
      let headers = try headerList(pairs: [["cache-control", pageCacheControl], ["content-type", "application/json"], ["set-cookie", "cartId=" + store.uuidText(of: freshId) + "; Path=/; SameSite=Lax"]])
      produce Ok(routed(response: try httpResult(value: http.response(status: 200, reason: "OK", headers: headers, body: bytes.fromUtf8(of: body)), context: request.path), carts: next))
    },
    AddItem(variantId) => actionResponse(app: app, request: request, outcome: store.addItem(store: state.carts, cookie: cookie, data: app.catalog, variantId: variantId, lineId: freshId), operation: "addToCart"),
    UpdateItem(variantId, quantity) => actionResponse(app: app, request: request, outcome: store.updateItemQuantity(store: state.carts, cookie: cookie, data: app.catalog, variantId: variantId, quantity: quantity, lineId: freshId), operation: "updateCart"),
    RemoveItem(variantId) => actionResponse(app: app, request: request, outcome: store.removeItem(store: state.carts, cookie: cookie, variantId: variantId), operation: "removeFromCart"),
    // `redirect(cart!.checkoutUrl)` throws when the visitor has no cart.
    Checkout => match store.find(store: state.carts, cookie: cookie) {
      None => Ok(routed(response: try jsonError(status: 500, reason: "Internal Server Error", message: "redirectToCheckout: the request names no cart"), carts: state.carts)),
      Some(_) => {
        let headers = try headerList(pairs: [["cache-control", pageCacheControl], ["content-type", "application/json"]])
        produce Ok(routed(response: try httpResult(value: http.response(status: 200, reason: "OK", headers: headers, body: bytes.fromUtf8(of: "{\"redirect\":\"/checkout\"}")), context: request.path), carts: state.carts))
      },
    },
  }
}

type BodyError = BodyError(message: String)

function parseCartRequest(action: String, body: Bytes): Result<CartRequest, BodyError> {
  let source = try match bytes.toUtf8(of: body) | Some(value) => Ok(value) | None => Err(BodyError(message: "body is not UTF-8"))
  return match action {
    "" => source == "" ? Ok(CreateCart) : Err(BodyError(message: "creating a cart takes no body")),
    "/checkout" => source == "" ? Ok(Checkout) : Err(BodyError(message: "checkout takes no body")),
    "/add" => match codec.decode(input: source, using: json.codec(using: addBody)) | Err(error) => Err(BodyError(message: error.path + ": " + error.message)) | Ok(value) => Ok(AddItem(variantId: value.merchandiseId)),
    "/update" => match codec.decode(input: source, using: json.codec(using: updateBody)) | Err(error) => Err(BodyError(message: error.path + ": " + error.message)) | Ok(value) => Ok(UpdateItem(variantId: value.merchandiseId, quantity: value.quantity)),
    "/remove" => match codec.decode(input: source, using: json.codec(using: removeBody)) | Err(error) => Err(BodyError(message: error.path + ": " + error.message)) | Ok(value) => Ok(RemoveItem(variantId: value.merchandiseId)),
    other => Err(BodyError(message: "unknown cart action '" + other + "'")),
  }
}

function actionResponse(app: App, request: Request, outcome: Outcome, operation: String): Result<Routed, Error> {
  logOutcome(outcome: outcome, operation: operation, request: request)
  let body = try encodeResult(value: store.result(outcome: outcome, data: app.catalog))
  let headers = try headerList(pairs: [["cache-control", pageCacheControl], ["content-type", "application/json"]])
  return Ok(Routed(response: try httpResult(value: http.response(status: 200, reason: "OK", headers: headers, body: bytes.fromUtf8(of: body)), context: request.path), carts: outcome.store))
}

function logOutcome(outcome: Outcome, operation: String, request: Request): void {
  return match outcome.message {
    Some(message) => io.eprint(message: "[local-catalog] " + operation + " failed: " + message + " (" + request.path + ")"),
    None => void,
  }
}

function encodeResult(value: ActionResult): Result<String, Error> {
  return match codec.encode(value: value, using: cart.actionResultCodec) {
    Err(error) => failure(operation: "commerce.cart", context: "encode", message: error.path + " " + error.message),
    Ok(encoded) => Ok(encoded),
  }
}

function newUuid(purpose: String): Result<Uuid, Error> {
  let randomBytes = try systemResult(value: random.bytes(count: 16), operation: "commerce.cart", context: "random UUID for " + purpose)
  return match store.uuid(random: randomBytes) {
    Err(error) => failure(operation: "commerce.cart", context: "random UUID", message: error.message),
    Ok(value) => Ok(value),
  }
}

function errorBody(message: String): Result<String, Error> {
  return match jsonValue.stringify(value: JsonObject({ "error": JsonString(message) })) {
    Ok(value) => Ok(value),
    Err(error) => failure(operation: "commerce.response", context: "error body", message: error.message),
  }
}

function jsonError(status: Int, reason: String, message: String): Result<Response, Error> {
  let body = try errorBody(message: message)
  return textResponse(status: status, reason: reason, contentType: "application/json", cacheControl: pageCacheControl, body: body)
}

// ---------------------------------------------------------------- images

/// `/_next/image`: Next.js's parameter validation, then the pre-generated
/// variant for the negotiated format (AVIF, WebP, else the source PNG type).
function optimizedImage(app: App, request: Request): Result<Response, Error> {
  let params = urlencoded.parse(query: request.query)
  return match variants.validate(params: params) {
    Err(problem) => badRequest(message: problem.message),
    Ok(wanted) => match variants.lookup(manifest: app.images, file: wanted.file, width: wanted.width) {
      None => badRequest(message: "The requested resource isn't a valid image."),
      Some(variant) => {
        let encoding = variants.negotiate(variant: variant, accept: http.getHeader(headers: request.headers, name: "accept"))
        let headers = try headerList(pairs: [
          ["vary", "Accept"],
          ["cache-control", "public, max-age=14400, must-revalidate"],
          ["etag", encoding.etag],
        ])
        produce if (http.getHeader(headers: request.headers, name: "if-none-match") == Some(encoding.etag)) {
          produce httpResult(value: http.response(status: 304, reason: "Not Modified", headers: headers, body: bytes.empty), context: request.path)
        } else {
          let contents = try readFile(root: app.settings.assetDirectory, relative: "image-variants/" + encoding.path, maximum: maximumFileBytes)
          let more = try headerList(pairs: [
            ["content-type", encoding.contentType],
            ["content-disposition", "attachment; filename=\"" + variants.downloadName(file: wanted.file, encoding: encoding) + "\""],
            ["content-security-policy", "script-src 'none'; frame-src 'none'; sandbox;"],
          ])
          produce httpResult(value: http.response(status: 200, reason: "OK", headers: concatHeaders(left: headers, right: more), body: contents), context: request.path)
        }
      },
    },
  }
}

function badRequest(message: String): Result<Response, Error> {
  return httpResult(value: http.response(status: 400, reason: "Bad Request", headers: [], body: bytes.fromUtf8(of: message)), context: "/_next/image")
}

/// `/catalog/images/<file>`: the fixture file, unchanged.
function fixtureImage(app: App, request: Request, file: String, visitor: Visitor): Result<Response, Error> {
  return match list.head(of: list.filter(over: app.imageTags, where: (tag: ImageTag) => tag.file == file ? Keep : Drop)) {
    None => notFoundPage(app: app, visitor: visitor, request: request),
    Some(tag) => {
      let headers = try headerList(pairs: [["cache-control", "public, max-age=0"], ["etag", tag.etag]])
      produce if (http.getHeader(headers: request.headers, name: "if-none-match") == Some(tag.etag)) {
        produce httpResult(value: http.response(status: 304, reason: "Not Modified", headers: headers, body: bytes.empty), context: request.path)
      } else {
        let directory = try systemResult(value: path.join(base: app.settings.catalogDirectory, child: try systemResult(value: path.fromString(value: "images"), operation: "commerce.image", context: "images")), operation: "commerce.image", context: "images")
        let contents = try readFile(root: directory, relative: file, maximum: maximumFileBytes)
        let more = try headerList(pairs: [["content-type", "image/png"], ["accept-ranges", "bytes"]])
        produce httpResult(value: http.response(status: 200, reason: "OK", headers: concatHeaders(left: headers, right: more), body: contents), context: request.path)
      }
    },
  }
}

function staticFile(app: App, request: Request, file: String, contentType: String, cacheControl: String): Result<Response, Error> {
  let contents = try readFile(root: app.settings.assetDirectory, relative: file, maximum: maximumFileBytes)
  let headers = try headerList(pairs: [["cache-control", cacheControl], ["content-type", contentType]])
  return httpResult(value: http.response(status: 200, reason: "OK", headers: headers, body: contents), context: request.path)
}

/// The browser bundle, gzip-encoded (pre-compressed at build time) when the
/// client accepts it.
function clientScript(app: App, request: Request): Result<Response, Error> {
  let accepted = match http.getHeader(headers: request.headers, name: "accept-encoding") | Some(value) => string.contains(of: value, substring: "gzip") | None => false
  let file = accepted ? app.assets.clientScriptGzip : app.assets.clientScript
  let contents = try readFile(root: app.settings.assetDirectory, relative: file, maximum: maximumFileBytes)
  let base = [["cache-control", "public, max-age=31536000, immutable"], ["content-type", "application/javascript; charset=utf-8"], ["vary", "Accept-Encoding"]]
  let headers = try headerList(pairs: accepted ? list.append(item: ["content-encoding", "gzip"], onto: base) : base)
  return httpResult(value: http.response(status: 200, reason: "OK", headers: headers, body: contents), context: request.path)
}

// ---------------------------------------------------------------- responses

function redirect(location: String): Result<Response, Error> {
  let headers = try headerList(pairs: [["location", location], ["refresh", "0;url=" + location]])
  return httpResult(value: http.response(status: 308, reason: "Permanent Redirect", headers: headers, body: bytes.fromUtf8(of: location)), context: location)
}

function methodNotAllowed(request: Request): Result<Response, Error> {
  let headers = try headerList(pairs: [["allow", "GET"], ["allow", "HEAD"]])
  return httpResult(value: http.response(status: 405, reason: "Method Not Allowed", headers: headers, body: bytes.empty), context: request.path)
}

/// Upstream answers a malformed percent escape in the path with a bare 500.
function internalError(request: Request, message: String): Result<Response, Error> {
  io.eprint(message: "commerce.request " + request.path + ": " + message)
  return textResponse(status: 500, reason: "Internal Server Error", contentType: "text/plain", cacheControl: pageCacheControl, body: "Internal Server Error")
}

function emptyResponse(status: Int, reason: String, headers: List<Header>): Result<Response, Error> {
  return httpResult(value: http.response(status: status, reason: reason, headers: headers, body: bytes.empty), context: reason)
}

function textResponse(status: Int, reason: String, contentType: String, cacheControl: String, body: String): Result<Response, Error> {
  let headers = try headerList(pairs: cacheControl == "" ? [["content-type", contentType]] : [["cache-control", cacheControl], ["content-type", contentType]])
  return httpResult(value: http.response(status: status, reason: reason, headers: headers, body: bytes.fromUtf8(of: body)), context: reason)
}

function headerList(pairs: List<List<String>>): Result<List<Header>, Error> {
  return match pairs {
    [] => Ok([]),
    [[name, value], ...rest] => {
      let first = try httpResult(value: http.header(name: name, value: value), context: name)
      let others = try headerList(pairs: rest)
      produce Ok(list.prepend(item: first, onto: others))
    },
    _ => failure(operation: "commerce.response", context: "headers", message: "a header is not a [name, value] pair"),
  }
}

function concatHeaders(left: List<Header>, right: List<Header>): List<Header> {
  return list.fold(over: right, from: left, with: (done: List<Header>, item: Header) => list.append(item: item, onto: done))
}

function httpDate(unit: void): Result<String, Error> {
  unit
  let now = try systemResult(value: clock.unixMilliseconds(unused: 0), operation: "commerce.date", context: "wall clock")
  let today = try calendarDate(milliseconds: now, operation: "commerce.date")
  return Ok(date.toUTCString(date: today))
}

function calendarDate(milliseconds: Int, operation: String): Result<Date, Error> {
  return match date.fromTime(ms: milliseconds) {
    Ok(value) => Ok(value),
    Err(_) => failure(operation: operation, context: "wall clock", message: "the time is outside the calendar range"),
  }
}

// ---------------------------------------------------------------- files

function readFile(root: Path, relative: String, maximum: Int): Result<Bytes, Error> {
  let relativePath = try systemResult(value: path.fromString(value: relative), operation: "commerce.file", context: relative)
  return systemResult(value: fs.readBytesBeneath(root: root, relative: relativePath, maximumBytes: maximum), operation: "commerce.file", context: path.display(path: root) + "/" + relative)
}

function readText(root: Path, relative: String): Result<String, Error> {
  let contents = try readFile(root: root, relative: relative, maximum: maximumFileBytes)
  return match bytes.toUtf8(of: contents) {
    None => failure(operation: "commerce.file", context: relative, message: "not valid UTF-8"),
    Some(value) => Ok(value),
  }
}

function decodeText<T>(source: Bytes, using: Codec<String, T>, context: String): Result<T, Error> {
  let textValue = try match bytes.toUtf8(of: source) {
    None => failure(operation: "commerce.assets", context: context, message: "not valid UTF-8"),
    Some(value) => Ok(value),
  }
  return match codec.decode(input: textValue, using: using) {
    Err(error) => failure(operation: "commerce.assets", context: context, message: error.path + ": " + error.message),
    Ok(value) => Ok(value),
  }
}

// ---------------------------------------------------------------- errors

function systemResult<T>(value: Result<T, SystemError>, operation: String, context: String): Result<T, Error> {
  return match value {
    Ok(result) => Ok(result),
    Err(error) => failure(operation: operation, context: context, message: inspect(error)),
  }
}

function httpResult<T>(value: Result<T, HttpError>, context: String): Result<T, Error> {
  return match value {
    Ok(result) => Ok(result),
    Err(error) => failure(operation: "commerce.http", context: context, message: error.message),
  }
}

function cryptoResult<T>(value: Result<T, CryptoError>, context: String): Result<T, Error> {
  return match value {
    Ok(result) => Ok(result),
    Err(error) => failure(operation: "commerce.crypto", context: context, message: error.message),
  }
}

function failure<T>(operation: String, context: String, message: String): Result<T, Error> {
  let error = Error(operation: operation, context: context, message: message)
  io.eprint(message: "[local-catalog] " + operation + " " + context + ": " + message)
  return Err(error)
}

// ---------------------------------------------------------------- helpers

function concat<T>(parts: List<List<T>>): List<T> {
  return list.fold(over: parts, from: [], with: (done: List<T>, part: List<T>) => list.fold(over: part, from: done, with: (inner: List<T>, item: T) => list.append(item: item, onto: inner)))
}

function joinWith(items: List<String>, separator: String): String {
  return match items {
    [] => "",
    [first, ...rest] => list.fold(over: rest, from: first, with: (done: String, item: String) => done + separator + item),
  }
}

function joinLines(items: List<String>): String {
  return joinWith(items: items, separator: "\n  ")
}

function hex(value: Int): String {
  let digits = "0123456789abcdef"
  if (value < 16) {
    return string.slice(of: digits, from: value, to: plus(left: value, right: 1))
  }
  let low = match value % 16 | Ok(found) => found | Err(_) => value
  let high = match value / 16 | Ok(found) => found | Err(_) => value
  return hex(value: high) + string.slice(of: digits, from: low, to: plus(left: low, right: 1))
}

function countOf<T>(items: List<T>): Int {
  return match list.length(of: items) | Ok(value) => value | Err(_) => 0
}

function plus(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => left
}

function minus(left: Int, right: Int): Int {
  return match left - right | Ok(value) => value | Err(_) => left
}

function times(left: Int, right: Int): Int {
  return match left * right | Ok(value) => value | Err(_) => left
}
