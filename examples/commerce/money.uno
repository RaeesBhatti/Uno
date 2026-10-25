// Prices in integer minor units and their display, shared by the native server
// and the browser so both render identical strings.
//
// Upstream renders `Intl.NumberFormat(undefined, { style: "currency",
// currency, currencyDisplay: "narrowSymbol" })` in the server's en-US locale,
// followed by the currency code. The port supports the currencies of the
// closed `Currency` type only; the catalog loader rejects any other code at
// startup instead of guessing a format.
import "uno:int" as int
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import { type DecodeError } from "uno:core"

/// A supported display currency. Only `currencyFromCode` constructs one.
export type Currency = Currency(private code: String, private symbol: String)

export type MoneyError = MoneyError(message: String)

/// Integer minor units (cents) of the catalog currency. Never negative.
export type Money = Money(private cents: Int, currency: Currency)

// en-US narrow symbols of the supported currencies, all with two fraction digits.
let supported: List<Currency> = [Currency(code: "USD", symbol: "$")]

export function currencyFromCode(code: String): Result<Currency, MoneyError> {
  return findCurrency(rest: supported, code: code)
}

function findCurrency(rest: List<Currency>, code: String): Result<Currency, MoneyError> {
  return match rest {
    [] => Err(MoneyError(message: "currency '" + code + "' is not supported by the Uno port (supported: USD)")),
    [first, ...tail] => first.code == code ? Ok(first) : findCurrency(rest: tail, code: code),
  }
}

export function currencyCode(of: Currency): String {
  return of.code
}

export function money(cents: Int, currency: Currency): Result<Money, MoneyError> {
  if (cents < 0) {
    return Err(MoneyError(message: "money amount must not be negative, got " + int.toString(of: cents)))
  }
  return Ok(Money(cents: cents, currency: currency))
}

export function cents(of: Money): Int {
  return of.cents
}

export function zero(currency: Currency): Money {
  return Money(cents: 0, currency: currency)
}

/// `price x quantity`; quantities are validated non-negative integers.
export function times(of: Money, quantity: Int): Result<Money, MoneyError> {
  return match of.cents * quantity {
    Err(_) => Err(MoneyError(message: "money amount overflow")),
    Ok(total) => money(cents: total, currency: of.currency),
  }
}

export function plus(left: Money, right: Money): Result<Money, MoneyError> {
  if (left.currency != right.currency) {
    return Err(MoneyError(message: "cannot add amounts in different currencies"))
  }
  return match left.cents + right.cents {
    Err(_) => Err(MoneyError(message: "money amount overflow")),
    Ok(total) => money(cents: total, currency: left.currency),
  }
}

/// Upstream's `Money.amount`: decimal string with exactly two fraction digits.
export function amount(of: Money): String {
  let whole = match of.cents / 100 | Ok(value) => value | Err(_) => panic("division by a non-zero constant")
  let fraction = match of.cents % 100 | Ok(value) => value | Err(_) => panic("remainder by a non-zero constant")
  return int.toString(of: whole) + "." + twoDigits(value: fraction)
}

/// `$1,234.56` (en-US grouping, narrow symbol, two fraction digits).
export function format(of: Money): String {
  let whole = match of.cents / 100 | Ok(value) => value | Err(_) => panic("division by a non-zero constant")
  let fraction = match of.cents % 100 | Ok(value) => value | Err(_) => panic("remainder by a non-zero constant")
  return of.currency.symbol + grouped(value: whole) + "." + twoDigits(value: fraction)
}

function twoDigits(value: Int): String {
  return value < 10 ? "0" + int.toString(of: value) : int.toString(of: value)
}

function grouped(value: Int): String {
  if (value < 1000) {
    return int.toString(of: value)
  }
  let head = match value / 1000 | Ok(found) => found | Err(_) => panic("division by a non-zero constant")
  let tail = match value % 1000 | Ok(found) => found | Err(_) => panic("remainder by a non-zero constant")
  let padded = tail < 10 ? "00" + int.toString(of: tail) : tail < 100 ? "0" + int.toString(of: tail) : int.toString(of: tail)
  return grouped(value: head) + "," + padded
}

/// Wire form shared by server and browser: `{ "cents": 2000, "currencyCode": "USD" }`.
type MoneyWire = MoneyWire(cents: Int, currencyCode: String)

let moneyWire: Schema<MoneyWire> = schema.shape({
  cents: schema.required(values: schema.int),
  currencyCode: schema.required(values: schema.string),
})

export let moneySchema: Schema<Money> = schema.transform(
  from: moneyWire,
  decode: decodeMoney,
  encode: (value: Money) => MoneyWire(cents: value.cents, currencyCode: currencyCode(of: value.currency)),
)

function decodeMoney(wire: MoneyWire): Result<Money, DecodeError> {
  let currency = try match currencyFromCode(code: wire.currencyCode) {
    Err(error) => Err(schema.decodeError(path: "currencyCode", message: error.message)),
    Ok(value) => Ok(value),
  }
  return match money(cents: wire.cents, currency: currency) {
    Err(error) => Err(schema.decodeError(path: "cents", message: error.message)),
    Ok(value) => Ok(value),
  }
}
