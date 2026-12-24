// The cart as the storefront sees it (upstream `Cart`/`CartItem` from
// `lib/shopify/types.ts`), its wire schema between server and browser, and
// the optimistic transitions of `components/cart/cart-context.tsx`.
//
// Totals are derived from the lines rather than carried beside them, so they
// can never disagree. Lines carry no line ids: every upstream cart action
// addresses a line by its merchandise (variant) id, and the server resolves
// the line itself.
import "uno:list" as list
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import "uno:json" as json
import { type Codec } from "uno:codec"
import { type DecodeError, Keep, Drop } from "uno:core"
import "file:./money.uno" as money
import { type Money, type MoneyError, type Currency } from "file:./money.uno"
import "file:./product.uno" as product
import { type Image, type SelectedOption, type Variant, type Product } from "file:./product.uno"

export type CartProduct = CartProduct(id: String, handle: String, title: String, featuredImage: Image)

export type Merchandise = Merchandise(id: String, title: String, selectedOptions: List<SelectedOption>, product: CartProduct)

/// One line: `quantity` of one variant at its unit price.
export type CartLine = CartLine(quantity: Int, unitPrice: Money, merchandise: Merchandise)

/// Lines in insertion order (the modal sorts them for display).
export type Cart = Cart(lines: List<CartLine>, currency: Currency)

/// Fails when the amount is too large to represent.
export function lineTotal(of: CartLine): Result<Money, MoneyError> {
  return money.times(of: of.unitPrice, quantity: of.quantity)
}

/// `cost.subtotalAmount` and `cost.totalAmount`: the sum of line totals.
export function total(of: Cart): Result<Money, MoneyError> {
  return sumLines(rest: of.lines, sum: money.zero(currency: of.currency))
}

function sumLines(rest: List<CartLine>, sum: Money): Result<Money, MoneyError> {
  return match rest {
    [] => Ok(sum),
    [line, ...others] => {
      let amount = try lineTotal(of: line)
      let next = try money.plus(left: sum, right: amount)
      produce sumLines(rest: others, sum: next)
    },
  }
}

/// `cost.totalTaxAmount` is always zero (no tax calculation exists locally).
export function tax(of: Cart): Money {
  return money.zero(currency: of.currency)
}

export function totalQuantity(of: Cart): Int {
  return list.fold(over: of.lines, from: 0, with: (sum: Int, line: CartLine) => match sum + line.quantity | Ok(value) => value | Err(_) => sum)
}

/// The line that holds `variantId`, if any.
export function lineFor(cart: Cart, variantId: String): Option<CartLine> {
  return list.head(of: list.filter(over: cart.lines, where: (line: CartLine) => line.merchandise.id == variantId ? Keep : Drop))
}

// ---------------------------------------------------------------- optimistic

/// `ADD_ITEM`: quantity + 1 on the variant's line, or a new line appended.
export function optimisticAdd(cart: Cart, variant: Variant, owner: Product): Cart {
  return match lineFor(cart: cart, variantId: variant.id) {
    Some(_) => Cart(currency: cart.currency, lines: list.map(over: cart.lines, transform: (line: CartLine) => line.merchandise.id == variant.id ? CartLine(unitPrice: line.unitPrice, merchandise: line.merchandise, quantity: increment(value: line.quantity)) : line)),
    None => Cart(currency: cart.currency, lines: list.append(item: CartLine(
      quantity: 1,
      unitPrice: variant.price,
      merchandise: Merchandise(
        id: variant.id,
        title: variant.title,
        selectedOptions: variant.selectedOptions,
        product: CartProduct(id: owner.id, handle: owner.handle, title: owner.title, featuredImage: owner.gallery.featured),
      ),
    ), onto: cart.lines)),
  }
}

export type Update = | Plus | Minus | Delete

/// `UPDATE_ITEM`: plus/minus change the quantity; reaching 0 or delete drops
/// the line.
export function optimisticUpdate(cart: Cart, variantId: String, update: Update): Cart {
  let lines = list.filter(
    over: list.map(over: cart.lines, transform: (line: CartLine) => line.merchandise.id == variantId ? changed(line: line, update: update) : line),
    where: (line: CartLine) => line.quantity == 0 ? Drop : Keep,
  )
  return Cart(currency: cart.currency, lines: lines)
}

function changed(line: CartLine, update: Update): CartLine {
  return match update {
    Plus => CartLine(unitPrice: line.unitPrice, merchandise: line.merchandise, quantity: increment(value: line.quantity)),
    Minus => CartLine(unitPrice: line.unitPrice, merchandise: line.merchandise, quantity: match line.quantity - 1 | Ok(value) => value | Err(_) => 0),
    Delete => CartLine(unitPrice: line.unitPrice, merchandise: line.merchandise, quantity: 0),
  }
}

function increment(value: Int): Int {
  return match value + 1 | Ok(next) => next | Err(_) => value
}

/// Upstream `createEmptyCart`: shown when the visitor has no cart yet.
export function empty(currency: Currency): Cart {
  return Cart(lines: [], currency: currency)
}

// ---------------------------------------------------------------- wire schema

let cartProductSchema: Schema<CartProduct> = schema.shape({
  id: schema.required(values: schema.string),
  handle: schema.required(values: schema.string),
  title: schema.required(values: schema.string),
  featuredImage: schema.required(values: product.imageSchema),
})

let merchandiseSchema: Schema<Merchandise> = schema.shape({
  id: schema.required(values: schema.string),
  title: schema.required(values: schema.string),
  selectedOptions: schema.required(values: schema.list(of: product.selectedOptionSchema)),
  product: schema.required(values: cartProductSchema),
})

let lineWire: Schema<CartLine> = schema.shape({
  quantity: schema.required(values: schema.int),
  unitPrice: schema.required(values: money.moneySchema),
  merchandise: schema.required(values: merchandiseSchema),
})

let lineSchema: Schema<CartLine> = schema.transform(
  from: lineWire,
  decode: (line: CartLine) => line.quantity < 1 ? Err(schema.decodeError(path: "quantity", message: "a cart line holds at least one item")) : Ok(line),
  encode: (line: CartLine) => line,
)

type CartWire = CartWire(lines: List<CartLine>, currencyCode: String)

let cartWire: Schema<CartWire> = schema.shape({
  lines: schema.required(values: schema.list(of: lineSchema)),
  currencyCode: schema.required(values: schema.string),
})

export let cartSchema: Schema<Cart> = schema.transform(
  from: cartWire,
  decode: decodeCart,
  encode: (cart: Cart) => CartWire(lines: cart.lines, currencyCode: money.currencyCode(of: cart.currency)),
)

function decodeCart(wire: CartWire): Result<Cart, DecodeError> {
  let currency = try match money.currencyFromCode(code: wire.currencyCode) {
    Err(error) => Err(schema.decodeError(path: "currencyCode", message: error.message)),
    Ok(value) => Ok(value),
  }
  let mixed = list.filter(over: wire.lines, where: (line: CartLine) => money.currencyCode(of: line.unitPrice.currency) == wire.currencyCode ? Drop : Keep)
  if (mixed != []) {
    return Err(schema.decodeError(path: "lines", message: "every line must be priced in the cart currency"))
  }
  return Ok(Cart(lines: wire.lines, currency: currency))
}

/// Result of a cart action: the status text upstream's `useActionState`
/// shows in the form's screen-reader region, and the server cart afterwards
/// (`None` when the visitor has no known cart).
export type ActionResult = ActionResult(message: Option<String>, cart: Option<Cart>)

let actionResultSchema: Schema<ActionResult> = schema.shape({
  message: schema.required(values: schema.nullable(values: schema.string)),
  cart: schema.required(values: schema.nullable(values: cartSchema)),
})

export let actionResultCodec: Codec<String, ActionResult> = json.codec(using: actionResultSchema)
