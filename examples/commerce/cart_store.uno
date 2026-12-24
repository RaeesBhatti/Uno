// The in-process cart store (fixture README "Cart semantics") and upstream's
// cart server actions (`components/cart/actions.ts`) on top of it. Carts live
// for the life of the process in the server state; nothing expires.
import "uno:list" as list
import "uno:dict" as dict
import { type Dict } from "uno:dict"
import "uno:int" as int
import "uno:bytes" as bytes
import { type Bytes } from "uno:bytes"
import "uno:string" as string
import { Keep, Drop } from "uno:core"
import "file:./catalog.uno" as catalog
import { type Catalog } from "file:./catalog.uno"
import "file:./product.uno" as product
import { type Product, type Variant, Unavailable } from "file:./product.uno"
import "file:./cart.uno" as cart
import { type Cart, Cart, CartLine, Merchandise, CartProduct, ActionResult, type ActionResult } from "file:./cart.uno"
import "file:./text.uno" as text

/// A random UUID v4 (lowercase, hyphenated). Only `uuid` constructs one.
export type Uuid = Uuid(private value: String)

type StoredLine = StoredLine(id: Uuid, variantId: String, quantity: Int)
type StoredCart = StoredCart(id: Uuid, lines: List<StoredLine>)

/// Every cart this process issued, by id.
export type Store = Store(private carts: Dict<String, StoredCart>)

/// A provider error. Upstream logs it and the action returns its status text.
export type CartError = CartError(message: String)

export let emptyStore: Store = Store(carts: dict.from(entries: []))

export function uuidText(of: Uuid): String {
  return of.value
}

/// Format 16 random bytes as a version 4, variant 1 UUID.
export function uuid(random: Bytes): Result<Uuid, CartError> {
  if (bytes.length(of: random) != 16) {
    return Err(CartError(message: "a UUID needs exactly 16 random bytes"))
  }
  let hex = list.fold(over: indexed(values: bytes.toIntList(of: random)), from: "", with: (done: String, entry: IndexedByte) => {
    let adjusted = entry.index == 6 ? orVersion(value: entry.value) : entry.index == 8 ? orVariant(value: entry.value) : entry.value
    let dash = entry.index == 4 || entry.index == 6 || entry.index == 8 || entry.index == 10 ? "-" : ""
    produce done + dash + hexByte(value: adjusted)
  })
  return Ok(Uuid(value: hex))
}

type IndexedByte = IndexedByte(index: Int, value: Int)

function indexed(values: List<Int>): List<IndexedByte> {
  return list.reverse(of: list.fold(over: values, from: [], with: (done: List<IndexedByte>, value: Int) => list.prepend(item: IndexedByte(index: countOf(items: done), value: value), onto: done)))
}

// Version nibble 4 in byte 6, RFC 4122 variant bits 10 in byte 8.
function orVersion(value: Int): Int {
  return plus(left: remainder(value: value, by: 16), right: 64)
}

function orVariant(value: Int): Int {
  return plus(left: remainder(value: value, by: 64), right: 128)
}

let hexDigits: String = "0123456789abcdef"

function hexByte(value: Int): String {
  let high = quotient(value: value, by: 16)
  let low = remainder(value: value, by: 16)
  return string.slice(of: hexDigits, from: high, to: plus(left: high, right: 1)) + string.slice(of: hexDigits, from: low, to: plus(left: low, right: 1))
}

/// `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`
export function parseUuid(value: String): Option<Uuid> {
  let parts = text.split(of: value, separator: "-")
  return match parts {
    [a, b, c, d, e] => lowerHex(value: a, length: 8) == Hex && lowerHex(value: b, length: 4) == Hex && lowerHex(value: c, length: 4) == Hex && lowerHex(value: d, length: 4) == Hex && lowerHex(value: e, length: 12) == Hex
      && string.slice(of: c, from: 0, to: 1) == "4" && list.find(in: ["8", "9", "a", "b"], item: string.slice(of: d, from: 0, to: 1)) != None
      ? Some(Uuid(value: value)) : None,
    _ => None,
  }
}

type HexCheck = | Hex | NotHex

function lowerHex(value: String, length: Int): HexCheck {
  return string.length(of: value) == length && hexFrom(value: value, at: 0) == Hex ? Hex : NotHex
}

function hexFrom(value: String, at: Int): HexCheck {
  if (at >= string.length(of: value)) {
    return Hex
  }
  let next = plus(left: at, right: 1)
  return string.contains(of: hexDigits, substring: string.slice(of: value, from: at, to: next)) ? hexFrom(value: value, at: next) : NotHex
}

/// `createCart`: a new empty cart under a fresh id.
export function create(store: Store, id: Uuid): Store {
  return Store(carts: dict.insert(dict: store.carts, key: id.value, value: StoredCart(id: id, lines: [])))
}

/// `getCart`: the cart named by the cookie, if this process issued it.
export function find(store: Store, cookie: Option<String>): Option<Uuid> {
  return match cookie {
    None => None,
    Some(value) => match parseUuid(value: value) {
      None => None,
      Some(id) => dict.has(dict: store.carts, key: id.value) ? Some(id) : None,
    },
  }
}

/// The storefront view of a stored cart, from the current catalog.
export function view(store: Store, id: Uuid, data: Catalog): Cart {
  let stored = storedCart(store: store, id: id)
  return Cart(currency: catalog.currency(of: data), lines: list.map(over: stored.lines, transform: (line: StoredLine) => {
    let entry = match variantEntry(data: data, variantId: line.variantId) | Some(found) => found | None => panic("stored cart line names a variant missing from the immutable catalog")
    produce CartLine(
      quantity: line.quantity,
      unitPrice: entry.variant.price,
      merchandise: Merchandise(
        id: entry.variant.id,
        title: entry.variant.title,
        selectedOptions: entry.variant.selectedOptions,
        product: CartProduct(id: entry.owner.id, handle: entry.owner.handle, title: entry.owner.title, featuredImage: entry.owner.gallery.featured),
      ),
    )
  }))
}

type VariantEntry = VariantEntry(owner: Product, variant: Variant)

function variantEntry(data: Catalog, variantId: String): Option<VariantEntry> {
  return list.head(of: list.fold(over: catalog.products(of: data), from: [], with: (found: List<VariantEntry>, owner: Product) => list.fold(
    over: product.variantList(of: owner),
    from: found,
    with: (inner: List<VariantEntry>, variant: Variant) => variant.id == variantId ? list.append(item: VariantEntry(owner: owner, variant: variant), onto: inner) : inner,
  )))
}

function storedCart(store: Store, id: Uuid): StoredCart {
  return match dict.get(dict: store.carts, key: id.value) {
    Some(found) => found,
    None => panic("a resolved cart id is always in the store"),
  }
}

/// `addToCart([{ merchandiseId, quantity }])`: every variant known and
/// available, quantity >= 1; merges into an existing line. `lineId` names
/// the new line when one is appended.
export function add(store: Store, id: Uuid, data: Catalog, variantId: String, quantity: Int, lineId: Uuid): Result<Store, CartError> {
  if (quantity < 1) {
    return Err(CartError(message: "Quantity must be an integer >= 1, got " + int.toString(of: quantity)))
  }
  let entry = try match variantEntry(data: data, variantId: variantId) {
    None => Err(CartError(message: "Unknown variant '" + variantId + "'")),
    Some(found) => Ok(found),
  }
  if (entry.variant.availableForSale == Unavailable) {
    return Err(CartError(message: "Variant '" + variantId + "' is not available for sale"))
  }
  let stored = storedCart(store: store, id: id)
  let existing = list.filter(over: stored.lines, where: (line: StoredLine) => line.variantId == variantId ? Keep : Drop)
  let lines = existing == []
    ? list.append(item: StoredLine(id: lineId, variantId: variantId, quantity: quantity), onto: stored.lines)
    : list.map(over: stored.lines, transform: (line: StoredLine) => line.variantId == variantId ? StoredLine(id: line.id, variantId: line.variantId, quantity: plus(left: line.quantity, right: quantity)) : line)
  return Ok(save(store: store, stored: StoredCart(id: id, lines: lines)))
}

/// `updateCart([{ id, merchandiseId, quantity }])` for the line holding
/// `variantId`; quantity 0 removes it.
function update(store: Store, id: Uuid, variantId: String, quantity: Int): Result<Store, CartError> {
  if (quantity < 0) {
    return Err(CartError(message: "Quantity must be an integer >= 0, got " + int.toString(of: quantity)))
  }
  let stored = storedCart(store: store, id: id)
  let lines = quantity == 0
    ? list.filter(over: stored.lines, where: (line: StoredLine) => line.variantId == variantId ? Drop : Keep)
    : list.map(over: stored.lines, transform: (line: StoredLine) => line.variantId == variantId ? StoredLine(id: line.id, variantId: line.variantId, quantity: quantity) : line)
  return Ok(save(store: store, stored: StoredCart(id: id, lines: lines)))
}

function save(store: Store, stored: StoredCart): Store {
  return Store(carts: dict.insert(dict: store.carts, key: stored.id.value, value: stored))
}

function lineOf(store: Store, id: Uuid, variantId: String): Option<StoredLine> {
  return list.head(of: list.filter(over: storedCart(store: store, id: id).lines, where: (line: StoredLine) => line.variantId == variantId ? Keep : Drop))
}

// ---------------------------------------------------------------- actions

/// An action's outcome: the next store, the status text and the cart cookie
/// value the action resolved (if any).
export type Outcome = Outcome(store: Store, message: Option<String>, cartId: Option<Uuid>)

/// `addItem(prevState, selectedVariantId)`.
export function addItem(store: Store, cookie: Option<String>, data: Catalog, variantId: Option<String>, lineId: Uuid): Outcome {
  let failed = Outcome(store: store, message: Some("Error adding item to cart"), cartId: find(store: store, cookie: cookie))
  return match variantId {
    None => failed,
    Some(selected) => match find(store: store, cookie: cookie) {
      None => failed,
      Some(id) => match add(store: store, id: id, data: data, variantId: selected, quantity: 1, lineId: lineId) {
        Err(_) => failed,
        Ok(next) => Outcome(store: next, message: None, cartId: Some(id)),
      },
    },
  }
}

/// `removeItem(prevState, merchandiseId)`.
export function removeItem(store: Store, cookie: Option<String>, variantId: String): Outcome {
  return match find(store: store, cookie: cookie) {
    None => Outcome(store: store, message: Some("Error fetching cart"), cartId: None),
    Some(id) => lineOf(store: store, id: id, variantId: variantId) != None
      ? match update(store: store, id: id, variantId: variantId, quantity: 0) {
        Err(_) => Outcome(store: store, message: Some("Error removing item from cart"), cartId: Some(id)),
        Ok(next) => Outcome(store: next, message: None, cartId: Some(id)),
      }
      : Outcome(store: store, message: Some("Item not found in cart"), cartId: Some(id)),
  }
}

/// `updateItemQuantity(prevState, { merchandiseId, quantity })`: updates or
/// removes the line; when the line does not exist and quantity > 0 it adds
/// the variant with that quantity.
export function updateItemQuantity(store: Store, cookie: Option<String>, data: Catalog, variantId: String, quantity: Int, lineId: Uuid): Outcome {
  return match find(store: store, cookie: cookie) {
    None => Outcome(store: store, message: Some("Error fetching cart"), cartId: None),
    Some(id) => {
      let result = lineOf(store: store, id: id, variantId: variantId) != None
        ? update(store: store, id: id, variantId: variantId, quantity: quantity)
        : quantity > 0 ? add(store: store, id: id, data: data, variantId: variantId, quantity: quantity, lineId: lineId) : Ok(store)
      produce match result {
        Err(_) => Outcome(store: store, message: Some("Error updating item quantity"), cartId: Some(id)),
        Ok(next) => Outcome(store: next, message: None, cartId: Some(id)),
      }
    },
  }
}

/// The action's response body: status text and the server cart afterwards.
export function result(outcome: Outcome, data: Catalog): ActionResult {
  return ActionResult(message: outcome.message, cart: match outcome.cartId {
    None => None,
    Some(id) => Some(view(store: outcome.store, id: id, data: data)),
  })
}

/// The number of carts issued (for logs).
export function size(of: Store): Int {
  return match dict.length(of: of.carts) | Ok(value) => value | Err(_) => panic("store size overflow")
}

function countOf<T>(items: List<T>): Int {
  return match list.length(of: items) | Ok(value) => value | Err(_) => panic("list length overflow")
}

function plus(left: Int, right: Int): Int {
  return match left + right | Ok(value) => value | Err(_) => panic("cart arithmetic overflow")
}

function quotient(value: Int, by: Int): Int {
  return match value / by | Ok(found) => found | Err(_) => panic("division by a non-zero constant")
}

function remainder(value: Int, by: Int): Int {
  return match value % by | Ok(found) => found | Err(_) => panic("remainder by a non-zero constant")
}
