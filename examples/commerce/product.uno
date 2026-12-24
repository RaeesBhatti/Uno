// The product read model (upstream `lib/shopify/types.ts` after reshaping) and
// the selection rules of the product page. Shared by the native server, which
// builds products from the validated fixture, and the browser, which decodes
// the product of the current page from its boot state.
import "uno:list" as list
import "uno:schema" as schema
import { type Schema } from "uno:schema"
import { type Filter, Keep, Drop } from "uno:core"
import "file:./money.uno" as money
import { type Money } from "file:./money.uno"
import "file:./text.uno" as text
import "file:./urlencoded.uno" as urlencoded
import { type Pair, Pair } from "file:./urlencoded.uno"

export type Image = Image(file: String, altText: String, width: Int, height: Int)

/// Images in display order; the featured image is always the first one.
export type Gallery = Gallery(featured: Image, rest: List<Image>)

export type SelectedOption = SelectedOption(name: String, value: String)

export type Variant = Variant(
  id: String,
  title: String,
  availableForSale: Availability,
  selectedOptions: List<SelectedOption>,
  price: Money,
)

/// Variants in fixture order; a product always has at least one.
export type Variants = Variants(first: Variant, rest: List<Variant>)

export type ProductOption = ProductOption(id: String, name: String, values: List<String>)

export type Seo = Seo(title: String, description: String)

export type Product = Product(
  id: String,
  handle: String,
  title: String,
  description: String,
  options: List<ProductOption>,
  variants: Variants,
  gallery: Gallery,
  seo: Seo,
  tags: List<String>,
  updatedAt: String,
)

export let hiddenProductTag: String = "nextjs-frontend-hidden"
export let defaultOptionValue: String = "Default Title"
export let imageUrlPrefix: String = "/catalog/images/"

export type Visibility = | Listed | Hidden

export function visibility(of: Product): Visibility {
  return list.find(in: of.tags, item: hiddenProductTag) == None ? Listed : Hidden
}

export function imageUrl(of: Image): String {
  return imageUrlPrefix + of.file
}

export function images(of: Gallery): List<Image> {
  return list.prepend(item: of.featured, onto: of.rest)
}

export function variantList(of: Product): List<Variant> {
  return list.prepend(item: of.variants.first, onto: of.variants.rest)
}

export type Availability = | Available | Unavailable

/// Upstream `availableForSale`: any variant is available.
export function availability(of: Product): Availability {
  return list.fold(
    over: variantList(of: of),
    from: Unavailable,
    with: (found: Availability, variant: Variant) => variant.availableForSale == Available ? Available : found,
  )
}

/// `priceRange.minVariantPrice` over every variant, available or not.
export function minPrice(of: Product): Money {
  return list.fold(
    over: of.variants.rest,
    from: of.variants.first.price,
    with: (lowest: Money, variant: Variant) => money.cents(of: variant.price) < money.cents(of: lowest) ? variant.price : lowest,
  )
}

export function maxPrice(of: Product): Money {
  return list.fold(
    over: of.variants.rest,
    from: of.variants.first.price,
    with: (highest: Money, variant: Variant) => money.cents(of: variant.price) > money.cents(of: highest) ? variant.price : highest,
  )
}

// ---------------------------------------------------------------- selection

/// Upstream `AddToCart`: the variant whose every selected option equals the
/// URL parameter named after the lowercased option name; a product with a
/// single variant selects it implicitly.
export function selectedVariant(product: Product, params: List<Pair>): Option<Variant> {
  let matching = list.filter(over: variantList(of: product), where: (variant: Variant) => matchesParams(options: variant.selectedOptions, params: params))
  return match list.head(of: matching) {
    Some(variant) => Some(variant),
    None => match product.variants.rest {
      [] => Some(product.variants.first),
      [_, ..._] => None,
    },
  }
}

function matchesParams(options: List<SelectedOption>, params: List<Pair>): Filter {
  return match options {
    [] => Keep,
    [option, ...rest] => urlencoded.firstValue(pairs: params, name: text.toLowerCase(of: option.name)) == Some(option.value) ? matchesParams(options: rest, params: params) : Drop,
  }
}

/// Upstream `VariantSelector` is hidden for products without options or with
/// one option of one value.
export type SelectorVisibility = | SelectorHidden | SelectorShown

export function selectorVisibility(of: Product): SelectorVisibility {
  return match of.options {
    [] => SelectorHidden,
    [only] => match only.values {
      [_] => SelectorHidden,
      _ => SelectorShown,
    },
    _ => SelectorShown,
  }
}

/// Upstream `VariantSelector`'s `combinations`, built once per render: each
/// variant's options keyed by lowercased option name, and each option's
/// URL parameter with its values.
export type Selector = Selector(private combinations: List<Combination>, private parameters: List<Parameter>)
type Combination = Combination(availableForSale: Availability, pairs: List<Pair>)
type Parameter = Parameter(name: String, values: List<String>)

export function selector(of: Product): Selector {
  return Selector(
    combinations: list.map(over: variantList(of: of), transform: (variant: Variant) => Combination(
      availableForSale: variant.availableForSale,
      pairs: list.map(over: variant.selectedOptions, transform: (option: SelectedOption) => Pair(name: text.toLowerCase(of: option.name), value: option.value)),
    )),
    parameters: list.map(over: of.options, transform: (option: ProductOption) => Parameter(name: text.toLowerCase(of: option.name), values: option.values)),
  )
}

/// Availability of one option value: take the current parameters, set this
/// option's parameter to the value, keep the pairs whose key is an option
/// parameter and whose value is one of that option's values; the value is
/// available when some available variant matches them all.
export function valueAvailability(selector: Selector, params: List<Pair>, parameter: String, value: String): Availability {
  let candidate = urlencoded.set(pairs: params, name: parameter, value: value)
  let relevant = list.filter(over: uniqueByName(pairs: candidate), where: (pair: Pair) => isOptionPair(parameters: selector.parameters, pair: pair))
  return match list.filter(over: selector.combinations, where: (combination: Combination) => combination.availableForSale == Available ? matchesAll(pairs: combination.pairs, wanted: relevant) : Drop) {
    [] => Unavailable,
    [_, ..._] => Available,
  }
}

// `searchParams.forEach((v, k) => optionParams[k] = v)`: the last value of a
// repeated name wins, at the position of its first occurrence.
function uniqueByName(pairs: List<Pair>): List<Pair> {
  return list.fold(over: pairs, from: [], with: (unique: List<Pair>, pair: Pair) => urlencoded.set(pairs: unique, name: pair.name, value: pair.value))
}

function isOptionPair(parameters: List<Parameter>, pair: Pair): Filter {
  return match parameters {
    [] => Drop,
    [parameter, ...rest] => parameter.name == pair.name && list.find(in: parameter.values, item: pair.value) != None ? Keep : isOptionPair(parameters: rest, pair: pair),
  }
}

function matchesAll(pairs: List<Pair>, wanted: List<Pair>): Filter {
  return match wanted {
    [] => Keep,
    [pair, ...rest] => urlencoded.firstValue(pairs: pairs, name: pair.name) == Some(pair.value) ? matchesAll(pairs: pairs, wanted: rest) : Drop,
  }
}

/// The gallery index: `parseInt(searchParams.get("image"))`, 0 when absent.
export type ImageIndex = | ImageAt(index: Int) | NotANumber

export function imageIndex(params: List<Pair>): ImageIndex {
  return match urlencoded.firstValue(pairs: params, name: "image") {
    None => ImageAt(index: 0),
    Some(value) => match text.parseInteger(of: value) {
      None => NotANumber,
      Some(index) => ImageAt(index: index),
    },
  }
}

/// Upstream `Gallery` uses at most the first five images.
export function galleryImages(of: Product): List<Image> {
  return firstFive(items: images(of: of.gallery), kept: 0)
}

function firstFive(items: List<Image>, kept: Int): List<Image> {
  if (kept >= 5) {
    return []
  }
  return match items {
    [] => [],
    [first, ...rest] => list.prepend(item: first, onto: firstFive(items: rest, kept: match kept + 1 | Ok(value) => value | Err(_) => 5)),
  }
}

/// The cart line link: `/product/<handle>?<lowercased option>=<value>...`
/// without `Default Title`, encoded by `URLSearchParams`.
export function merchandiseUrl(handle: String, options: List<SelectedOption>): String {
  let pairs = list.map(
    over: list.filter(over: options, where: (option: SelectedOption) => option.value == defaultOptionValue ? Drop : Keep),
    transform: (option: SelectedOption) => Pair(name: text.toLowerCase(of: option.name), value: option.value),
  )
  let query = urlencoded.serialize(pairs: uniqueByName(pairs: pairs))
  return query == "" ? "/product/" + handle : "/product/" + handle + "?" + query
}

// ---------------------------------------------------------------- wire schema

export let imageSchema: Schema<Image> = schema.shape({
  file: schema.required(values: schema.string),
  altText: schema.required(values: schema.string),
  width: schema.required(values: schema.int),
  height: schema.required(values: schema.int),
})

export let selectedOptionSchema: Schema<SelectedOption> = schema.shape({
  name: schema.required(values: schema.string),
  value: schema.required(values: schema.string),
})

export let variantSchema: Schema<Variant> = schema.shape({
  id: schema.required(values: schema.string),
  title: schema.required(values: schema.string),
  availableForSale: schema.required(values: schema.flag(whenTrue: Available, whenFalse: Unavailable)),
  selectedOptions: schema.required(values: schema.list(of: selectedOptionSchema)),
  price: schema.required(values: money.moneySchema),
})

let optionSchema: Schema<ProductOption> = schema.shape({
  id: schema.required(values: schema.string),
  name: schema.required(values: schema.string),
  values: schema.required(values: schema.list(of: schema.string)),
})

let seoSchema: Schema<Seo> = schema.shape({
  title: schema.required(values: schema.string),
  description: schema.required(values: schema.string),
})

let variantsSchema: Schema<Variants> = schema.transform(
  from: schema.list(of: variantSchema),
  decode: (items: List<Variant>) => match items {
    [] => Err(schema.decodeError(path: "", message: "a product has at least one variant")),
    [first, ...rest] => Ok(Variants(first: first, rest: rest)),
  },
  encode: (value: Variants) => list.prepend(item: value.first, onto: value.rest),
)

export let gallerySchema: Schema<Gallery> = schema.transform(
  from: schema.list(of: imageSchema),
  decode: (items: List<Image>) => match items {
    [] => Err(schema.decodeError(path: "", message: "a product has at least one image")),
    [featured, ...rest] => Ok(Gallery(featured: featured, rest: rest)),
  },
  encode: (value: Gallery) => images(of: value),
)

export let productSchema: Schema<Product> = schema.shape({
  id: schema.required(values: schema.string),
  handle: schema.required(values: schema.string),
  title: schema.required(values: schema.string),
  description: schema.required(values: schema.string),
  options: schema.required(values: schema.list(of: optionSchema)),
  variants: schema.required(values: variantsSchema),
  gallery: schema.required(values: gallerySchema),
  seo: schema.required(values: seoSchema),
  tags: schema.required(values: schema.list(of: schema.string)),
  updatedAt: schema.required(values: schema.string),
})
