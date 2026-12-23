// The state a server-rendered page hands to the browser program, in two
// `pkg:web/script_state`-framed scripts: the page state (what the page is and the
// navigation data the browser renders into overlays), which is static per
// route and prerendered at startup, and the visitor's server cart, encoded
// per request. Each schema is encoded natively and decoded in the browser.
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:json" as json
import { type Codec } from "uno:codec"
import { type DecodeError } from "uno:core"
import "file:./product.uno" as product
import { type Product } from "file:./product.uno"
import "file:./cart.uno" as cart
import { type Cart } from "file:./cart.uno"
import { type Link, Link } from "file:./views.uno"

/// The rendered page. Only product pages need data beyond the DOM: the
/// browser re-renders their selector, gallery and add-to-cart button.
export type PageKind =
  | HomePage
  | SearchPage
  | ProductPage(product: Product)
  | ContentPage
  | NotFoundPage
  | ErrorPage

export type PageState = PageState(
  page: PageKind,
  currencyCode: String,
  headerMenu: List<Link>,
  /// The search sidebar list, "All" first.
  collections: List<Link>,
)

let linkSchema: Schema<Link> = schema.shape({
  title: schema.required(values: schema.string),
  path: schema.required(values: schema.string),
})

// A closed tag plus the payload the tag requires.
type PageWire = PageWire(kind: String, product: Option<Product>)

let pageWire: Schema<PageWire> = schema.shape({
  kind: schema.required(values: schema.string),
  product: schema.optional(values: product.productSchema),
})

let pageSchema: Schema<PageKind> = schema.transform(from: pageWire, decode: decodePage, encode: encodePage)

function decodePage(wire: PageWire): Result<PageKind, DecodeError> {
  return match wire.kind {
    "home" => noProduct(wire: wire, page: HomePage),
    "search" => noProduct(wire: wire, page: SearchPage),
    "content" => noProduct(wire: wire, page: ContentPage),
    "not-found" => noProduct(wire: wire, page: NotFoundPage),
    "error" => noProduct(wire: wire, page: ErrorPage),
    "product" => match wire.product {
      None => Err(schema.decodeError(path: "product", message: "a product page carries its product")),
      Some(item) => Ok(ProductPage(product: item)),
    },
    other => Err(schema.decodeError(path: "kind", message: "unknown page kind '" + other + "'")),
  }
}

function noProduct(wire: PageWire, page: PageKind): Result<PageKind, DecodeError> {
  return match wire.product {
    None => Ok(page),
    Some(_) => Err(schema.decodeError(path: "product", message: "only product pages carry a product")),
  }
}

function encodePage(page: PageKind): PageWire {
  return match page {
    HomePage => PageWire(kind: "home", product: None),
    SearchPage => PageWire(kind: "search", product: None),
    ContentPage => PageWire(kind: "content", product: None),
    NotFoundPage => PageWire(kind: "not-found", product: None),
    ErrorPage => PageWire(kind: "error", product: None),
    ProductPage(item) => PageWire(kind: "product", product: Some(item)),
  }
}

let pageStateSchema: Schema<PageState> = schema.shape({
  page: schema.required(values: pageSchema),
  currencyCode: schema.required(values: schema.string),
  headerMenu: schema.required(values: schema.list(of: linkSchema)),
  collections: schema.required(values: schema.list(of: linkSchema)),
})

export let pageStateCodec: Codec<String, PageState> = json.codec(using: pageStateSchema)

/// The visitor's server cart (`null`: the request named no cart this
/// process knows).
export let cartStateCodec: Codec<String, Option<Cart>> = json.codec(using: schema.nullable(values: cart.cartSchema))
