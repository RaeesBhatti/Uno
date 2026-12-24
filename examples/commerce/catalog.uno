// The local catalog provider: decodes `catalog.json` against the structure of
// `catalog.schema.json`, enforces every rule of the fixture README, derives
// the read model and answers the storefront's queries (fixture README "Query
// semantics"). Host access (files) stays in the server; this module is pure.
import "uno:list" as list
import "uno:string" as string
import "uno:int" as int
import "uno:dict" as dict
import "uno:bytes" as bytes
import "uno:u8" as u8
import "uno:schema" as schema
import "uno:json_value" as jsonValue
import { type Schema } from "uno:schema"
import { type Bytes } from "uno:bytes"
import { type DecodeError, type Filter, Keep, Drop, type Ordering, Less, Equal, Greater } from "uno:core"
import { JsonObject, JsonString } from "uno:json_value"
import "file:./money.uno" as money
import { type Currency, type Money } from "file:./money.uno"
import "file:./text.uno" as text
import { HasPrefix, NoPrefix, NotWhitespace } from "file:./text.uno"
import "file:./product.uno" as product
import { type Product, Product, type Image, Image, Gallery, type Variant, Variant, Variants, type ProductOption, ProductOption, SelectedOption, type Seo, Seo, Listed, Hidden, type Availability, Available, Unavailable } from "file:./product.uno"
import "file:./sorting.uno" as sorting
import { type Sorting, Relevance, BestSelling, CreatedAt, Price, Reversed } from "file:./sorting.uno"

export let schemaFileName: String = "catalog.schema.json"
export let catalogFileName: String = "catalog.json"
let formatVersion: Int = 1
let defaultOptionName: String = "Title"
let featuredCollection: String = "hidden-homepage-featured-items"
let carouselCollection: String = "hidden-homepage-carousel"
let featuredSlotCount: Int = 3
let headerMenuHandle: String = "next-js-frontend-header-menu"
let footerMenuHandle: String = "next-js-frontend-footer-menu"
let checkoutPageHandle: String = "checkout"
let reservedOptionParameters: List<String> = ["image"]
let reservedPageHandles: List<String> = ["api", "catalog", "opengraph-image", "product", "search"]

/// Every violation found, each with its JSON path. Startup prints them all.
export type CatalogError = CatalogError(problems: List<String>)

export type Collection = Collection(handle: String, title: String, description: String, seo: Seo, updatedAt: String)

export type MenuItem = MenuItem(title: String, path: String)

export type Page = Page(
  id: String,
  handle: String,
  title: String,
  body: String,
  bodySummary: String,
  seo: Seo,
  createdAt: String,
  updatedAt: String,
)

/// PNG header facts read by the host for rule 11.
export type PngSize = PngSize(width: Int, height: Int)
export type FileProblem = FileProblem(message: String)

// Per-product facts the read model does not carry.
type Entry = Entry(product: Product, rank: Int, createdAt: String, related: List<String>, haystack: String)
type CollectionEntry = CollectionEntry(collection: Collection, members: List<String>)

/// The validated, immutable catalog. Only `load` constructs one.
export type Catalog = Catalog(
  private entries: List<Entry>,
  private collectionEntries: List<CollectionEntry>,
  private headerMenu: List<MenuItem>,
  private footerMenu: List<MenuItem>,
  private pages: List<Page>,
  private currency: Currency,
)

// ---------------------------------------------------------------- wire format

type SeoWire = SeoWire(title: String, description: String)
type ImageWire = ImageWire(file: String, altText: String, width: Int, height: Int)
type OptionWire = OptionWire(id: String, name: String, values: List<String>)
type VariantWire = VariantWire(id: String, optionValues: List<String>, priceCents: Int, availableForSale: Availability)
type ProductWire = ProductWire(
  id: String,
  handle: String,
  title: String,
  description: String,
  options: List<OptionWire>,
  variants: List<VariantWire>,
  images: List<ImageWire>,
  seo: SeoWire,
  tags: List<String>,
  bestSellingRank: Int,
  createdAt: String,
  updatedAt: String,
  relatedProducts: List<String>,
)
type CollectionWire = CollectionWire(handle: String, title: String, description: String, seo: SeoWire, updatedAt: String, products: List<String>)
type MenuItemWire = MenuItemWire(title: String, path: String)
type MenuWire = MenuWire(handle: String, items: List<MenuItemWire>)
type PageWire = PageWire(id: String, handle: String, title: String, body: String, bodySummary: String, seo: SeoWire, createdAt: String, updatedAt: String)
type CatalogWire = CatalogWire(
  formatVersion: Int,
  currencyCode: String,
  products: List<ProductWire>,
  collections: List<CollectionWire>,
  menus: List<MenuWire>,
  pages: List<PageWire>,
)

function refined(base: Schema<String>, check: (value: String) => Result<String, DecodeError>): Schema<String> {
  return schema.transform(from: base, decode: check, encode: (value: String) => value)
}

let handleSchema: Schema<String> = refined(base: schema.string, check: (value: String) => isHandle(value: value) == Valid ? Ok(value) : Err(schema.decodeError(path: "", message: "must be lowercase ASCII words separated by single hyphens")))
let textSchema: Schema<String> = refined(base: schema.string, check: (value: String) => isText(value: value) == Valid ? Ok(value) : Err(schema.decodeError(path: "", message: "must be non-empty single-line text without leading or trailing whitespace")))
let timestampSchema: Schema<String> = refined(base: schema.string, check: (value: String) => isTimestamp(value: value) == Valid ? Ok(value) : Err(schema.decodeError(path: "", message: "must be a real UTC instant formatted as YYYY-MM-DDTHH:MM:SSZ")))
let imageFileSchema: Schema<String> = refined(base: schema.string, check: (value: String) => isImageFile(value: value) == Valid ? Ok(value) : Err(schema.decodeError(path: "", message: "must be a lowercase hyphenated .png file name")))
let menuPathSchema: Schema<String> = refined(base: schema.string, check: (value: String) => isMenuPath(value: value) == Valid ? Ok(value) : Err(schema.decodeError(path: "", message: "must be '/', '/<segment>' or '/<segment>/<segment>' of [a-z0-9-]")))
let bodySchema: Schema<String> = refined(base: schema.string, check: (value: String) => value == "" ? Err(schema.decodeError(path: "", message: "must not be empty")) : Ok(value))
let currencyCodeSchema: Schema<String> = refined(base: schema.string, check: (value: String) => isCurrencyCode(value: value) == Valid ? Ok(value) : Err(schema.decodeError(path: "", message: "must be three uppercase ASCII letters")))

function gidSchema(kind: String): Schema<String> {
  return refined(base: schema.string, check: (value: String) => match text.stripPrefix(of: value, prefix: "gid://acme/" + kind + "/") {
    NoPrefix => Err(schema.decodeError(path: "", message: "must be gid://acme/" + kind + "/<lowercase-hyphenated>")),
    HasPrefix(rest) => isHandle(value: rest) == Valid ? Ok(value) : Err(schema.decodeError(path: "", message: "must be gid://acme/" + kind + "/<lowercase-hyphenated>")),
  })
}

function intRange(minimum: Int, maximum: Int): Schema<Int> {
  return schema.transform(
    from: schema.int,
    decode: (value: Int) => value >= minimum && value <= maximum ? Ok(value) : Err(schema.decodeError(path: "", message: "must be an integer from " + int.toString(of: minimum) + " to " + int.toString(of: maximum))),
    encode: (value: Int) => value,
  )
}

function sized<T>(of: Schema<T>, minimum: Int, maximum: Option<Int>): Schema<List<T>> {
  return schema.transform(
    from: schema.list(of: of),
    decode: (items: List<T>) => {
      let count = countOf(items: items)
      produce count < minimum
        ? Err(schema.decodeError(path: "", message: "must have at least " + int.toString(of: minimum) + " items"))
        : match maximum {
          Some(limit) => count > limit ? Err(schema.decodeError(path: "", message: "must have at most " + int.toString(of: limit) + " items")) : Ok(items),
          None => Ok(items),
        }
    },
    encode: (items: List<T>) => items,
  )
}

let seoWire: Schema<SeoWire> = schema.shape({
  title: schema.required(values: textSchema),
  description: schema.required(values: textSchema),
})

let imageWire: Schema<ImageWire> = schema.shape({
  file: schema.required(values: imageFileSchema),
  altText: schema.required(values: textSchema),
  width: schema.required(values: intRange(minimum: 1, maximum: 8192)),
  height: schema.required(values: intRange(minimum: 1, maximum: 8192)),
})

let optionWire: Schema<OptionWire> = schema.shape({
  id: schema.required(values: gidSchema(kind: "ProductOption")),
  name: schema.required(values: textSchema),
  values: schema.required(values: sized(of: textSchema, minimum: 1, maximum: None)),
})

let variantWire: Schema<VariantWire> = schema.shape({
  id: schema.required(values: gidSchema(kind: "ProductVariant")),
  optionValues: schema.required(values: sized(of: textSchema, minimum: 1, maximum: None)),
  priceCents: schema.required(values: intRange(minimum: 1, maximum: 100000000)),
  availableForSale: schema.required(values: schema.flag(whenTrue: Available, whenFalse: Unavailable)),
})

let productWire: Schema<ProductWire> = schema.shape({
  id: schema.required(values: gidSchema(kind: "Product")),
  handle: schema.required(values: handleSchema),
  title: schema.required(values: textSchema),
  description: schema.required(values: textSchema),
  options: schema.required(values: sized(of: optionWire, minimum: 1, maximum: Some(3))),
  variants: schema.required(values: sized(of: variantWire, minimum: 1, maximum: Some(250))),
  images: schema.required(values: sized(of: imageWire, minimum: 1, maximum: Some(20))),
  seo: schema.required(values: seoWire),
  tags: schema.required(values: schema.list(of: textSchema)),
  bestSellingRank: schema.required(values: intRange(minimum: 1, maximum: 9007199254740991)),
  createdAt: schema.required(values: timestampSchema),
  updatedAt: schema.required(values: timestampSchema),
  relatedProducts: schema.required(values: schema.list(of: handleSchema)),
})

let collectionWire: Schema<CollectionWire> = schema.shape({
  handle: schema.required(values: handleSchema),
  title: schema.required(values: textSchema),
  description: schema.required(values: textSchema),
  seo: schema.required(values: seoWire),
  updatedAt: schema.required(values: timestampSchema),
  products: schema.required(values: schema.list(of: handleSchema)),
})

let menuItemWire: Schema<MenuItemWire> = schema.shape({
  title: schema.required(values: textSchema),
  path: schema.required(values: menuPathSchema),
})

let menuWire: Schema<MenuWire> = schema.shape({
  handle: schema.required(values: handleSchema),
  items: schema.required(values: sized(of: menuItemWire, minimum: 1, maximum: None)),
})

let pageWire: Schema<PageWire> = schema.shape({
  id: schema.required(values: gidSchema(kind: "Page")),
  handle: schema.required(values: handleSchema),
  title: schema.required(values: textSchema),
  body: schema.required(values: bodySchema),
  bodySummary: schema.required(values: textSchema),
  seo: schema.required(values: seoWire),
  createdAt: schema.required(values: timestampSchema),
  updatedAt: schema.required(values: timestampSchema),
})

let catalogWire: Schema<CatalogWire> = schema.shape({
  formatVersion: schema.required(values: intRange(minimum: formatVersion, maximum: formatVersion)),
  currencyCode: schema.required(values: currencyCodeSchema),
  products: schema.required(values: sized(of: productWire, minimum: 1, maximum: None)),
  collections: schema.required(values: sized(of: collectionWire, minimum: 1, maximum: None)),
  menus: schema.required(values: schema.list(of: menuWire)),
  pages: schema.required(values: schema.list(of: pageWire)),
})

// ---------------------------------------------------------------- loading

/// Decode and validate `catalog.json`. `pngSize` reads the PNG header of an
/// image file of the fixture (rule 11). The schema-file digest (rule 12) is
/// checked by the host before this runs.
export function load(source: String, pngSize: (file: String) => Result<PngSize, FileProblem>): Result<Catalog, CatalogError> {
  let parsed = try match jsonValue.parse(source: source) {
    Err(error) => Err(CatalogError(problems: ["catalog.json is not valid JSON: " + error.path + " " + error.message])),
    Ok(value) => Ok(value),
  }
  let members = try match parsed {
    JsonObject(entries) => Ok(entries),
    _ => Err(CatalogError(problems: ["(root): expected an object"])),
  }
  let schemaReference = try match dict.get(dict: members, key: "$schema") {
    Some(JsonString(value)) => value == "./" + schemaFileName ? Ok(value) : Err(CatalogError(problems: ["$schema: must be './" + schemaFileName + "'"])),
    Some(_) => Err(CatalogError(problems: ["$schema: must be './" + schemaFileName + "'"])),
    None => Err(CatalogError(problems: ["$schema: missing field"])),
  }
  let wire = try match schema.decodeValue(value: JsonObject(dict.remove(dict: members, key: "$schema")), using: catalogWire) {
    Err(error) => Err(CatalogError(problems: [(error.path == "" ? "(root)" : error.path) + ": " + error.message + " (" + schemaReference + ")"])),
    Ok(value) => Ok(value),
  }
  let currency = try match money.currencyFromCode(code: wire.currencyCode) {
    Err(error) => Err(CatalogError(problems: ["currencyCode: " + error.message])),
    Ok(value) => Ok(value),
  }
  let problems = rules(wire: wire)
  if (problems != []) {
    return Err(CatalogError(problems: problems))
  }
  let imageProblems = list.fold(over: wire.products, from: [], with: (found: List<String>, item: ProductWire) => list.fold(
    over: item.images,
    from: found,
    with: (inner: List<String>, image: ImageWire) => match pngSize(file: image.file) {
      Err(problem) => list.append(item: item.handle + ": " + problem.message, onto: inner),
      Ok(size) => size.width == image.width && size.height == image.height ? inner : list.append(
        item: item.handle + ": " + image.file + " is " + int.toString(of: size.width) + "x" + int.toString(of: size.height) + ", fixture says " + int.toString(of: image.width) + "x" + int.toString(of: image.height),
        onto: inner,
      ),
    },
  ))
  if (imageProblems != []) {
    return Err(CatalogError(problems: list.prepend(item: "Image dimensions disagree with the fixture:", onto: imageProblems)))
  }
  return build(wire: wire, currency: currency)
}

function build(wire: CatalogWire, currency: Currency): Result<Catalog, CatalogError> {
  let entries = try entriesFrom(products: wire.products, currency: currency, reversed: [])
  let collectionEntries = list.map(over: wire.collections, transform: (item: CollectionWire) => CollectionEntry(
    collection: Collection(handle: item.handle, title: item.title, description: item.description, seo: Seo(title: item.seo.title, description: item.seo.description), updatedAt: item.updatedAt),
    members: item.products,
  ))
  let pages = list.map(over: wire.pages, transform: (item: PageWire) => Page(
    id: item.id,
    handle: item.handle,
    title: item.title,
    body: item.body,
    bodySummary: item.bodySummary,
    seo: Seo(title: item.seo.title, description: item.seo.description),
    createdAt: item.createdAt,
    updatedAt: item.updatedAt,
  ))
  let headerMenu = try menuItems(menus: wire.menus, handle: headerMenuHandle)
  let footerMenu = try menuItems(menus: wire.menus, handle: footerMenuHandle)
  let catalog = Catalog(
    entries: entries,
    collectionEntries: collectionEntries,
    headerMenu: headerMenu,
    footerMenu: footerMenu,
    pages: pages,
    currency: currency,
  )
  let featured = visibleMembers(catalog: catalog, handle: featuredCollection)
  if (countOf(items: featured) < featuredSlotCount) {
    return Err(CatalogError(problems: ["Collection '" + featuredCollection + "' needs at least " + int.toString(of: featuredSlotCount) + " products without the '" + product.hiddenProductTag + "' tag"]))
  }
  if (visibleMembers(catalog: catalog, handle: carouselCollection) == []) {
    return Err(CatalogError(problems: ["Collection '" + carouselCollection + "' needs at least one product without the '" + product.hiddenProductTag + "' tag"]))
  }
  return Ok(catalog)
}

function entriesFrom(products: List<ProductWire>, currency: Currency, reversed: List<Entry>): Result<List<Entry>, CatalogError> {
  return match products {
    [] => Ok(list.reverse(of: reversed)),
    [first, ...rest] => {
      let built = try entry(wire: first, currency: currency)
      produce entriesFrom(products: rest, currency: currency, reversed: list.prepend(item: built, onto: reversed))
    },
  }
}

function variantsFrom(wire: ProductWire, rest: List<VariantWire>, currency: Currency, reversed: List<Variant>): Result<List<Variant>, CatalogError> {
  return match rest {
    [] => Ok(list.reverse(of: reversed)),
    [variant, ...others] => {
      let price = try match money.money(cents: variant.priceCents, currency: currency) {
        Ok(value) => Ok(value),
        Err(error) => rejected(wire: wire, problem: error.message),
      }
      let built = Variant(
        id: variant.id,
        title: joinWith(items: variant.optionValues, separator: " / "),
        availableForSale: variant.availableForSale,
        selectedOptions: zipOptions(options: wire.options, values: variant.optionValues),
        price: price,
      )
      produce variantsFrom(wire: wire, rest: others, currency: currency, reversed: list.prepend(item: built, onto: reversed))
    },
  }
}

function rejected<T>(wire: ProductWire, problem: String): Result<T, CatalogError> {
  return Err(CatalogError(problems: ["Product '" + wire.handle + "': " + problem]))
}

function entry(wire: ProductWire, currency: Currency): Result<Entry, CatalogError> {
  let variants = try match try variantsFrom(wire: wire, rest: wire.variants, currency: currency, reversed: []) {
    [first, ...rest] => Ok(Variants(first: first, rest: rest)),
    [] => rejected(wire: wire, problem: "has no variants"),
  }
  let images = list.map(over: wire.images, transform: (image: ImageWire) => Image(file: image.file, altText: image.altText, width: image.width, height: image.height))
  let gallery = try match images {
    [first, ...rest] => Ok(Gallery(featured: first, rest: rest)),
    [] => rejected(wire: wire, problem: "has no images"),
  }
  let built = Product(
    id: wire.id,
    handle: wire.handle,
    title: wire.title,
    description: wire.description,
    options: list.map(over: wire.options, transform: (option: OptionWire) => ProductOption(id: option.id, name: option.name, values: option.values)),
    variants: variants,
    gallery: gallery,
    seo: Seo(title: wire.seo.title, description: wire.seo.description),
    tags: wire.tags,
    updatedAt: wire.updatedAt,
  )
  let haystack = text.toLowerCase(of: joinWith(items: list.prepend(item: wire.title, onto: list.prepend(item: wire.description, onto: wire.tags)), separator: "\n"))
  return Ok(Entry(product: built, rank: wire.bestSellingRank, createdAt: wire.createdAt, related: wire.relatedProducts, haystack: haystack))
}

function zipOptions(options: List<OptionWire>, values: List<String>): List<SelectedOption> {
  return match options {
    [] => [],
    [option, ...restOptions] => match values {
      [] => [],
      [value, ...restValues] => list.prepend(item: SelectedOption(name: option.name, value: value), onto: zipOptions(options: restOptions, values: restValues)),
    },
  }
}

function menuItems(menus: List<MenuWire>, handle: String): Result<List<MenuItem>, CatalogError> {
  return match list.head(of: list.filter(over: menus, where: (menu: MenuWire) => menu.handle == handle ? Keep : Drop)) {
    None => Err(CatalogError(problems: ["required menu '" + handle + "' is missing"])),
    Some(menu) => Ok(list.map(over: menu.items, transform: (item: MenuItemWire) => MenuItem(title: item.title, path: item.path))),
  }
}

// ---------------------------------------------------------------- rules

function rules(wire: CatalogWire): List<String> {
  let productHandles = list.map(over: wire.products, transform: (item: ProductWire) => item.handle)
  let collectionHandles = list.map(over: wire.collections, transform: (item: CollectionWire) => item.handle)
  let pageHandles = list.map(over: wire.pages, transform: (item: PageWire) => item.handle)
  let uniqueness = concatAll(lists: [
    duplicates(path: "products.handle", values: productHandles),
    duplicates(path: "products.id", values: list.map(over: wire.products, transform: (item: ProductWire) => item.id)),
    duplicates(path: "products.variants.id", values: flatMap(over: wire.products, transform: (item: ProductWire) => list.map(over: item.variants, transform: (variant: VariantWire) => variant.id))),
    duplicates(path: "products.options.id", values: flatMap(over: wire.products, transform: (item: ProductWire) => list.map(over: item.options, transform: (option: OptionWire) => option.id))),
    duplicates(path: "products.images.file", values: flatMap(over: wire.products, transform: (item: ProductWire) => list.map(over: item.images, transform: (image: ImageWire) => image.file))),
    duplicates(path: "products.bestSellingRank", values: list.map(over: wire.products, transform: (item: ProductWire) => int.toString(of: item.bestSellingRank))),
    duplicates(path: "collections.handle", values: collectionHandles),
    duplicates(path: "collections.title", values: list.map(over: wire.collections, transform: (item: CollectionWire) => item.title)),
    duplicates(path: "menus.handle", values: list.map(over: wire.menus, transform: (item: MenuWire) => item.handle)),
    duplicates(path: "pages.handle", values: pageHandles),
    duplicates(path: "pages.id", values: list.map(over: wire.pages, transform: (item: PageWire) => item.id)),
  ])
  let productRules = flatMap(over: indexed(items: wire.products), transform: (item: Indexed<ProductWire>) => productProblems(wire: item.value, at: "products[" + int.toString(of: item.index) + "]", productHandles: productHandles))
  let collectionRules = flatMap(over: indexed(items: wire.collections), transform: (item: Indexed<CollectionWire>) => concatAll(lists: [
    duplicates(path: "collections[" + int.toString(of: item.index) + "].products", values: item.value.products),
    unknownProducts(path: "collections[" + int.toString(of: item.index) + "].products", members: item.value.products, productHandles: productHandles),
  ]))
  let required = concatAll(lists: [
    list.find(in: collectionHandles, item: featuredCollection) == None ? ["collections: Missing required collection '" + featuredCollection + "'"] : [],
    list.find(in: collectionHandles, item: carouselCollection) == None ? ["collections: Missing required collection '" + carouselCollection + "'"] : [],
    list.filter(over: list.map(over: [headerMenuHandle, footerMenuHandle], transform: (handle: String) => list.find(in: list.map(over: wire.menus, transform: (menu: MenuWire) => menu.handle), item: handle) == None ? "menus: Missing required menu '" + handle + "'" : ""), where: (message: String) => message == "" ? Drop : Keep),
    list.find(in: pageHandles, item: checkoutPageHandle) == None ? ["pages: Missing required page '" + checkoutPageHandle + "' (the local checkout destination)"] : [],
  ])
  let menuRules = flatMap(over: indexed(items: wire.menus), transform: (menu: Indexed<MenuWire>) => flatMap(over: indexed(items: menu.value.items), transform: (item: Indexed<MenuItemWire>) => resolves(path: item.value.path, collectionHandles: collectionHandles, productHandles: productHandles, pageHandles: pageHandles) == Valid ? [] : ["menus[" + int.toString(of: menu.index) + "].items[" + int.toString(of: item.index) + "].path: Path '" + item.value.path + "' does not resolve to a catalog route"]))
  let pageRules = flatMap(over: indexed(items: wire.pages), transform: (item: Indexed<PageWire>) => pageProblems(wire: item.value, at: "pages[" + int.toString(of: item.index) + "]"))
  return concatAll(lists: [uniqueness, productRules, collectionRules, required, menuRules, pageRules])
}

function productProblems(wire: ProductWire, at: String, productHandles: List<String>): List<String> {
  let optionNames = list.map(over: wire.options, transform: (option: OptionWire) => text.toLowerCase(of: option.name))
  let isDefaultProduct = match wire.options {
    [only] => only.name == defaultOptionName && only.values == [product.defaultOptionValue],
    _ => false,
  }
  let usesDefault = list.filter(over: wire.options, where: (option: OptionWire) => list.find(in: option.values, item: product.defaultOptionValue) == None ? Drop : Keep) != []
  return concatAll(lists: [
    wire.createdAt > wire.updatedAt ? [at + ".updatedAt: updatedAt precedes createdAt"] : [],
    list.map(over: duplicateValues(values: optionNames), transform: (name: String) => at + ".options: Option names collide case-insensitively as URL parameter '" + name + "'"),
    flatMap(over: indexed(items: wire.options), transform: (option: Indexed<OptionWire>) => concatAll(lists: [
      list.find(in: reservedOptionParameters, item: text.toLowerCase(of: option.value.name)) == None ? [] : [at + ".options[" + int.toString(of: option.index) + "].name: Option name is a reserved product URL parameter"],
      duplicates(path: at + ".options[" + int.toString(of: option.index) + "].values", values: option.value.values),
      list.map(
        over: list.filter(over: option.value.values, where: (value: String) => list.filter(over: wire.variants, where: (variant: VariantWire) => valueAt(values: variant.optionValues, index: option.index) == Some(value) ? Keep : Drop) == [] ? Keep : Drop),
        transform: (value: String) => at + ".options[" + int.toString(of: option.index) + "].values: Value '" + value + "' is not used by any variant",
      ),
    ])),
    usesDefault && !isDefaultProduct ? [at + ".options: '" + product.defaultOptionValue + "' is only valid as the single value of a single '" + defaultOptionName + "' option"] : [],
    list.map(over: duplicateValues(values: list.map(over: wire.variants, transform: (variant: VariantWire) => joinWith(items: variant.optionValues, separator: "\u{0}"))), transform: (combination: String) => at + ".variants: Duplicate option combination " + inspect(text.split(of: combination, separator: "\u{0}"))),
    flatMap(over: indexed(items: wire.variants), transform: (variant: Indexed<VariantWire>) => variantProblems(variant: variant.value, options: wire.options, at: at + ".variants[" + int.toString(of: variant.index) + "].optionValues")),
    list.map(over: duplicateValues(values: list.map(over: wire.images, transform: (image: ImageWire) => image.file)), transform: (file: String) => at + ".images: Duplicate image '" + file + "'"),
    list.map(over: duplicateValues(values: wire.tags), transform: (tag: String) => at + ".tags: Duplicate tag '" + tag + "'"),
    list.map(over: duplicateValues(values: wire.relatedProducts), transform: (handle: String) => at + ".relatedProducts: Duplicate handle '" + handle + "'"),
    flatMap(over: indexed(items: wire.relatedProducts), transform: (related: Indexed<String>) => related.value == wire.handle
      ? [at + ".relatedProducts[" + int.toString(of: related.index) + "]: Product relates to itself"]
      : list.find(in: productHandles, item: related.value) == None ? [at + ".relatedProducts[" + int.toString(of: related.index) + "]: Unknown product '" + related.value + "'"] : []),
  ])
}

function variantProblems(variant: VariantWire, options: List<OptionWire>, at: String): List<String> {
  if (countOf(items: variant.optionValues) != countOf(items: options)) {
    return [at + ": Expected " + int.toString(of: countOf(items: options)) + " option values"]
  }
  return flatMap(over: indexed(items: variant.optionValues), transform: (value: Indexed<String>) => match valueAt(values: list.map(over: options, transform: (option: OptionWire) => option.name), index: value.index) {
    None => [],
    Some(name) => match list.head(of: list.filter(over: options, where: (option: OptionWire) => option.name == name ? Keep : Drop)) {
      None => [],
      Some(option) => list.find(in: option.values, item: value.value) == None ? [at + "[" + int.toString(of: value.index) + "]: '" + value.value + "' is not a value of option '" + name + "'"] : [],
    },
  })
}

function pageProblems(wire: PageWire, at: String): List<String> {
  return concatAll(lists: [
    list.find(in: reservedPageHandles, item: wire.handle) == None ? [] : [at + ".handle: Handle is owned by another route"],
    wire.createdAt > wire.updatedAt ? [at + ".updatedAt: updatedAt precedes createdAt"] : [],
    markupProblems(body: wire.body, at: at + ".body"),
  ])
}

function unknownProducts(path: String, members: List<String>, productHandles: List<String>): List<String> {
  return flatMap(over: indexed(items: members), transform: (member: Indexed<String>) => list.find(in: productHandles, item: member.value) == None ? [path + "[" + int.toString(of: member.index) + "]: Unknown product '" + member.value + "'"] : [])
}

function resolves(path: String, collectionHandles: List<String>, productHandles: List<String>, pageHandles: List<String>): Validity {
  if (path == "/" || path == "/search") {
    return Valid
  }
  return match text.split(of: path, separator: "/") {
    ["", "search", handle] => list.find(in: collectionHandles, item: handle) == None ? Invalid : Valid,
    ["", "product", handle] => list.find(in: productHandles, item: handle) == None ? Invalid : Valid,
    ["", handle] => list.find(in: pageHandles, item: handle) == None ? Invalid : Valid,
    _ => Invalid,
  }
}

// Rule 9: only `<p> <h2> <h3> <ul> <ol> <li> <strong> <em>` (and their
// closing tags), `<br>` and `<a href="...">`; no stray `<` or `>` in text.
function markupProblems(body: String, at: String): List<String> {
  return scanMarkup(input: bytes.fromUtf8(of: body), position: 0, at: at, found: [])
}

function scanMarkup(input: Bytes, position: Int, at: String, found: List<String>): List<String> {
  let end = bytes.length(of: input)
  if (position >= end) {
    return found
  }
  let value = byteAt(input: input, at: position)
  if (value == 62) {
    return scanMarkup(input: input, position: step(at: position), at: at, found: list.append(item: at + ": Unbalanced angle bracket in body text", onto: found))
  }
  if (value != 60) {
    return scanMarkup(input: input, position: step(at: position), at: at, found: found)
  }
  return match bytes.indexOf(in: input, needle: bytes.u8(of: 62), from: position) {
    None => list.append(item: at + ": Unbalanced angle bracket in body text", onto: found),
    Some(close) => {
      let tag = match bytes.toUtf8(of: bytes.slice(of: input, from: position, to: step(at: close))) | Some(value) => value | None => ""
      let nested = match bytes.indexOf(in: bytes.slice(of: input, from: step(at: position), to: close), needle: bytes.u8(of: 60), from: 0) | Some(_) => Invalid | None => Valid
      produce scanMarkup(
        input: input,
        position: step(at: close),
        at: at,
        found: allowedTag(tag: tag) == Valid && nested == Valid ? found : list.append(item: at + ": Disallowed markup " + tag, onto: found),
      )
    },
  }
}

function allowedTag(tag: String): Validity {
  return match tag {
    "<p>" | "</p>" | "<h2>" | "</h2>" | "<h3>" | "</h3>" | "<ul>" | "</ul>" | "<ol>" | "</ol>" | "<li>" | "</li>" => Valid,
    "<strong>" | "</strong>" | "<em>" | "</em>" | "<br>" | "</a>" => Valid,
    _ => match text.stripPrefix(of: tag, prefix: "<a href=\"") {
      NoPrefix => Invalid,
      HasPrefix(rest) => hrefValue(rest: rest),
    },
  }
}

// `[^"<>]+` then `">`.
function hrefValue(rest: String): Validity {
  let length = string.length(of: rest)
  if (length < 3) {
    return Invalid
  }
  let valueEnd = match length - 2 | Ok(found) => found | Err(_) => length
  if (string.slice(of: rest, from: valueEnd, to: length) != "\">") {
    return Invalid
  }
  let value = string.slice(of: rest, from: 0, to: valueEnd)
  return string.contains(of: value, substring: "\"") || string.contains(of: value, substring: "<") || string.contains(of: value, substring: ">") ? Invalid : Valid
}

// ---------------------------------------------------------------- patterns

type Validity = | Valid | Invalid

// `^[a-z0-9]+(?:-[a-z0-9]+)*$`
function isHandle(value: String): Validity {
  return handleBytes(input: bytes.fromUtf8(of: value), at: 0, previous: AfterHyphen)
}

type SlugByte =
  | AfterHyphen
  | AfterAlphanumeric

function handleBytes(input: Bytes, at: Int, previous: SlugByte): Validity {
  if (at >= bytes.length(of: input)) {
    return at > 0 && previous == AfterAlphanumeric ? Valid : Invalid
  }
  let value = byteAt(input: input, at: at)
  if (value == 45) {
    return previous == AfterHyphen ? Invalid : handleBytes(input: input, at: step(at: at), previous: AfterHyphen)
  }
  return (value >= 97 && value <= 122) || (value >= 48 && value <= 57) ? handleBytes(input: input, at: step(at: at), previous: AfterAlphanumeric) : Invalid
}

// `^[a-z0-9]+(?:-[a-z0-9]+)*\.png$`
function isImageFile(value: String): Validity {
  return match text.stripPrefix(of: string.slice(of: value, from: maxZero(value: string.length(of: value) - 4), to: string.length(of: value)), prefix: ".png") {
    NoPrefix => Invalid,
    HasPrefix(_) => isHandle(value: string.slice(of: value, from: 0, to: maxZero(value: string.length(of: value) - 4))),
  }
}

// `^\S(?:[^\n\r\t]*\S)?$`
function isText(value: String): Validity {
  let length = string.length(of: value)
  if (length == 0) {
    return Invalid
  }
  if (string.contains(of: value, substring: "\n") || string.contains(of: value, substring: "\u{D}") || string.contains(of: value, substring: "\t")) {
    return Invalid
  }
  let last = maxZero(value: length - 1)
  return text.classify(character: string.slice(of: value, from: 0, to: 1)) == NotWhitespace && text.classify(character: string.slice(of: value, from: last, to: length)) == NotWhitespace ? Valid : Invalid
}

// `^[A-Z]{3}$`
function isCurrencyCode(value: String): Validity {
  let input = bytes.fromUtf8(of: value)
  return bytes.length(of: input) == 3 && upper(byte: byteAt(input: input, at: 0)) == Valid && upper(byte: byteAt(input: input, at: 1)) == Valid && upper(byte: byteAt(input: input, at: 2)) == Valid ? Valid : Invalid
}

function upper(byte: Int): Validity {
  return byte >= 65 && byte <= 90 ? Valid : Invalid
}

// `^\/(?:[a-z0-9-]+(?:\/[a-z0-9-]+)?)?$`
function isMenuPath(value: String): Validity {
  return match text.split(of: value, separator: "/") {
    ["", ""] => Valid,
    ["", first] => segment(value: first),
    ["", first, second] => segment(value: first) == Valid ? segment(value: second) : Invalid,
    _ => Invalid,
  }
}

function segment(value: String): Validity {
  return segmentBytes(input: bytes.fromUtf8(of: value), at: 0)
}

function segmentBytes(input: Bytes, at: Int): Validity {
  let end = bytes.length(of: input)
  if (at >= end) {
    return end > 0 ? Valid : Invalid
  }
  let value = byteAt(input: input, at: at)
  return value == 45 || (value >= 97 && value <= 122) || (value >= 48 && value <= 57) ? segmentBytes(input: input, at: step(at: at)) : Invalid
}

// `YYYY-MM-DDTHH:MM:SSZ` naming a real calendar instant.
function isTimestamp(value: String): Validity {
  let input = bytes.fromUtf8(of: value)
  if (bytes.length(of: input) != 20) {
    return Invalid
  }
  let separators = byteAt(input: input, at: 4) == 45 && byteAt(input: input, at: 7) == 45 && byteAt(input: input, at: 10) == 84 && byteAt(input: input, at: 13) == 58 && byteAt(input: input, at: 16) == 58 && byteAt(input: input, at: 19) == 90
  if (!separators) {
    return Invalid
  }
  return match digits(input: input, from: 0, to: 4) {
    None => Invalid,
    Some(year) => match digits(input: input, from: 5, to: 7) {
      None => Invalid,
      Some(month) => match digits(input: input, from: 8, to: 10) {
        None => Invalid,
        Some(day) => match digits(input: input, from: 11, to: 13) {
          None => Invalid,
          Some(hour) => match digits(input: input, from: 14, to: 16) {
            None => Invalid,
            Some(minute) => match digits(input: input, from: 17, to: 19) {
              None => Invalid,
              Some(second) => month >= 1 && month <= 12 && day >= 1 && day <= daysIn(month: month, year: year) && hour <= 23 && minute <= 59 && second <= 59 ? Valid : Invalid,
            },
          },
        },
      },
    },
  }
}

function daysIn(month: Int, year: Int): Int {
  let by4 = match year % 4 | Ok(value) => value | Err(_) => year
  let by100 = match year % 100 | Ok(value) => value | Err(_) => year
  let by400 = match year % 400 | Ok(value) => value | Err(_) => year
  let leapYear = by4 == 0 && (by100 != 0 || by400 == 0)
  return match month {
    2 => leapYear ? 29 : 28,
    4 | 6 | 9 | 11 => 30,
    _ => 31,
  }
}

function digits(input: Bytes, from: Int, to: Int): Option<Int> {
  let part = bytes.slice(of: input, from: from, to: to)
  if (segmentDigits(input: part, at: 0) == Invalid) {
    return None
  }
  return match bytes.toUtf8(of: part) {
    None => None,
    Some(value) => match int.fromString(of: value) {
      Ok(number) => Some(number),
      Err(_) => None,
    },
  }
}

function segmentDigits(input: Bytes, at: Int): Validity {
  if (at >= bytes.length(of: input)) {
    return Valid
  }
  let value = byteAt(input: input, at: at)
  return value >= 48 && value <= 57 ? segmentDigits(input: input, at: step(at: at)) : Invalid
}

// ---------------------------------------------------------------- queries

export function currency(of: Catalog): Currency {
  return of.currency
}

export function products(of: Catalog): List<Product> {
  return list.map(over: of.entries, transform: (item: Entry) => item.product)
}

/// Hidden products stay reachable by handle; only listings filter them.
export function productByHandle(catalog: Catalog, handle: String): Option<Product> {
  return match list.head(of: list.filter(over: catalog.entries, where: (item: Entry) => item.product.handle == handle ? Keep : Drop)) {
    None => None,
    Some(found) => Some(found.product),
  }
}

/// Search (`/search?q=`): every lowercased whitespace-separated term must be
/// a substring of the product's lowercased title, description and tags.
export function search(catalog: Catalog, query: String, sort: Sorting): List<Product> {
  let terms = text.words(of: text.toLowerCase(of: query))
  let matches = list.filter(over: catalog.entries, where: (item: Entry) => product.visibility(of: item.product) == Hidden ? Drop : containsAll(haystack: item.haystack, terms: terms))
  return ordered(entries: matches, sort: sort)
}

function containsAll(haystack: String, terms: List<String>): Filter {
  return match terms {
    [] => Keep,
    [term, ...rest] => string.contains(of: haystack, substring: term) ? containsAll(haystack: haystack, terms: rest) : Drop,
  }
}

export function collectionByHandle(catalog: Catalog, handle: String): Option<Collection> {
  return match collectionEntry(catalog: catalog, handle: handle) {
    None => None,
    Some(found) => Some(found.collection),
  }
}

function collectionEntry(catalog: Catalog, handle: String): Option<CollectionEntry> {
  return list.head(of: list.filter(over: catalog.collectionEntries, where: (item: CollectionEntry) => item.collection.handle == handle ? Keep : Drop))
}

/// Visible members of a collection in its manual order, sorted.
export function collectionProducts(catalog: Catalog, handle: String, sort: Sorting): List<Product> {
  return match collectionEntry(catalog: catalog, handle: handle) {
    None => [],
    Some(found) => ordered(entries: visibleEntries(catalog: catalog, handles: found.members), sort: sort),
  }
}

function visibleMembers(catalog: Catalog, handle: String): List<Product> {
  return collectionProducts(catalog: catalog, handle: handle, sort: sorting.relevance)
}

function visibleEntries(catalog: Catalog, handles: List<String>): List<Entry> {
  return flatMap(over: handles, transform: (handle: String) => list.filter(over: catalog.entries, where: (item: Entry) => item.product.handle == handle && product.visibility(of: item.product) == Listed ? Keep : Drop))
}

/// The homepage grid: the first three visible featured products.
export function featured(of: Catalog): List<Product> {
  return firstN(items: visibleMembers(catalog: of, handle: featuredCollection), count: featuredSlotCount)
}

export function carousel(of: Catalog): List<Product> {
  return visibleMembers(catalog: of, handle: carouselCollection)
}

/// "Related Products": `relatedProducts` in order, minus hidden products.
export function recommendations(catalog: Catalog, handle: String): List<Product> {
  return match list.head(of: list.filter(over: catalog.entries, where: (item: Entry) => item.product.handle == handle ? Keep : Drop)) {
    None => [],
    Some(found) => list.map(over: visibleEntries(catalog: catalog, handles: found.related), transform: (item: Entry) => item.product),
  }
}

/// The search sidebar list (without the synthetic "All" entry): collections
/// whose handle does not start with `hidden`, by title in code-point order.
export function listedCollections(of: Catalog): List<Collection> {
  let listed = list.filter(over: of.collectionEntries, where: (item: CollectionEntry) => match text.stripPrefix(of: item.collection.handle, prefix: "hidden") | HasPrefix(_) => Drop | NoPrefix => Keep)
  return list.map(over: list.sort(over: indexed(items: listed), by: (left: Indexed<CollectionEntry>, right: Indexed<CollectionEntry>) => tieByIndex(order: string.compare(left: left.value.collection.title, right: right.value.collection.title), left: left, right: right)), transform: (item: Indexed<CollectionEntry>) => item.value.collection)
}

export function headerMenu(of: Catalog): List<MenuItem> {
  return of.headerMenu
}

export function footerMenu(of: Catalog): List<MenuItem> {
  return of.footerMenu
}

export function pages(of: Catalog): List<Page> {
  return of.pages
}

export function pageByHandle(catalog: Catalog, handle: String): Option<Page> {
  return list.head(of: list.filter(over: catalog.pages, where: (page: Page) => page.handle == handle ? Keep : Drop))
}

// Stable by construction: ties compare by base position, then `reverse`
// reverses the entire list, ties included (fixture README "Sorting").
function ordered(entries: List<Entry>, sort: Sorting): List<Product> {
  let positioned = indexed(items: entries)
  let sorted = match sort.key {
    Relevance => positioned,
    BestSelling => list.sort(over: positioned, by: (left: Indexed<Entry>, right: Indexed<Entry>) => tieByIndex(order: compareInt(left: left.value.rank, right: right.value.rank), left: left, right: right)),
    CreatedAt => list.sort(over: positioned, by: (left: Indexed<Entry>, right: Indexed<Entry>) => tieByIndex(order: string.compare(left: left.value.createdAt, right: right.value.createdAt), left: left, right: right)),
    Price => list.sort(over: positioned, by: (left: Indexed<Entry>, right: Indexed<Entry>) => tieByIndex(order: compareInt(left: money.cents(of: product.minPrice(of: left.value.product)), right: money.cents(of: product.minPrice(of: right.value.product))), left: left, right: right)),
  }
  let products = list.map(over: sorted, transform: (item: Indexed<Entry>) => item.value.product)
  return sort.direction == Reversed ? list.reverse(of: products) : products
}

function tieByIndex<T>(order: Ordering, left: Indexed<T>, right: Indexed<T>): Ordering {
  return match order {
    Equal => compareInt(left: left.index, right: right.index),
    other => other,
  }
}

function compareInt(left: Int, right: Int): Ordering {
  return left < right ? Less : left > right ? Greater : Equal
}

// ---------------------------------------------------------------- helpers

type Indexed<T> = Indexed(index: Int, value: T)

function indexed<T>(items: List<T>): List<Indexed<T>> {
  return list.reverse(of: list.fold(over: items, from: [], with: (done: List<Indexed<T>>, item: T) => list.prepend(item: Indexed(index: countOf(items: done), value: item), onto: done)))
}

function flatMap<T, U>(over: List<T>, transform: (item: T) => List<U>): List<U> {
  return concatAll(lists: list.map(over: over, transform: transform))
}

function concatAll<T>(lists: List<List<T>>): List<T> {
  return list.reverse(of: list.fold(over: lists, from: [], with: (done: List<T>, part: List<T>) => list.fold(over: part, from: done, with: (inner: List<T>, item: T) => list.prepend(item: item, onto: inner))))
}

function countOf<T>(items: List<T>): Int {
  return match list.length(of: items) | Ok(value) => value | Err(_) => 0
}

function valueAt<T>(values: List<T>, index: Int): Option<T> {
  return match values {
    [] => None,
    [first, ...rest] => index == 0 ? Some(first) : valueAt(values: rest, index: match index - 1 | Ok(value) => value | Err(_) => index),
  }
}

function firstN<T>(items: List<T>, count: Int): List<T> {
  if (count <= 0) {
    return []
  }
  return match items {
    [] => [],
    [first, ...rest] => list.prepend(item: first, onto: firstN(items: rest, count: match count - 1 | Ok(value) => value | Err(_) => 0)),
  }
}

function duplicateValues(values: List<String>): List<String> {
  let seen = list.fold(over: values, from: Seen(once: [], twice: []), with: (state: Seen, value: String) => list.find(in: state.once, item: value) == None
    ? Seen(once: list.prepend(item: value, onto: state.once), twice: state.twice)
    : list.find(in: state.twice, item: value) == None ? Seen(once: state.once, twice: list.append(item: value, onto: state.twice)) : state)
  return seen.twice
}

type Seen = Seen(once: List<String>, twice: List<String>)

function duplicates(path: String, values: List<String>): List<String> {
  return list.map(over: duplicateValues(values: values), transform: (value: String) => path + ": Duplicate value '" + value + "'")
}

function joinWith(items: List<String>, separator: String): String {
  return match items {
    [] => "",
    [first, ...rest] => list.fold(over: rest, from: first, with: (done: String, item: String) => done + separator + item),
  }
}

function byteAt(input: Bytes, at: Int): Int {
  return match bytes.get(of: input, at: at) {
    None => 0,
    Some(value) => u8.toInt(of: value),
  }
}

function step(at: Int): Int {
  return match at + 1 | Ok(value) => value | Err(_) => at
}

function maxZero(value: Result<Int, ArithError>): Int {
  return match value | Ok(found) => found < 0 ? 0 : found | Err(_) => 0
}
