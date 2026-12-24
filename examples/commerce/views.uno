// Markup of every page, region and overlay, reproducing the settled
// post-hydration DOM of the reference (upstream components after React, Next
// Image, Headless UI and Sonner rendered them). Portable `uno:html`, shared
// by the native server (whole documents) and the browser (regions it
// re-renders: product description and gallery, cart, menus, dropdowns,
// loading shell, toast).
//
// `data-uno` attributes mark the regions and controls the browser program
// binds to; they are the only attributes that do not exist upstream.
// React's `action="javascript:..."` placeholders on forms are omitted.
import "uno:html" as ui
import { type Node, type HtmlError, Prop } from "uno:html"
import "uno:list" as list
import "uno:int" as int
import "uno:string" as string
import { Keep, Drop } from "uno:core"
import "file:./money.uno" as money
import { type Money, type MoneyError } from "file:./money.uno"
import "file:./text.uno" as text
import "file:./urlencoded.uno" as urlencoded
import { type Pair, Pair } from "file:./urlencoded.uno"
import "file:./product.uno" as product
import { type Product, type Image, type ProductOption, type Variant, type Selector, Available, Unavailable, SelectorHidden, SelectorShown, ImageAt, NotANumber } from "file:./product.uno"
import "file:./cart.uno" as cart
import { type Cart, type CartLine } from "file:./cart.uno"
import "file:./sorting.uno" as sorting
import { type Sorting } from "file:./sorting.uno"

/// One navigation entry (header/footer menus, the collections list).
export type Link = Link(title: String, path: String)

// ---------------------------------------------------------------- icons

function outlineIcon(classes: String, path: String): Node {
  return <svg xmlns="http://www.w3.org/2000/svg" fill="none" viewBox="0 0 24 24" stroke-width="1.5" stroke="currentColor" aria-hidden="true" data-slot="icon" class={classes}><path stroke-linecap="round" stroke-linejoin="round" d={path}></path></svg>
}

let barsPath: String = "M3.75 6.75h16.5M3.75 12h16.5m-16.5 5.25h16.5"
let xMarkPath: String = "M6 18 18 6M6 6l12 12"
let magnifierPath: String = "m21 21-5.197-5.197m0 0A7.5 7.5 0 1 0 5.196 5.196a7.5 7.5 0 0 0 10.607 10.607Z"
let shoppingCartPath: String = "M2.25 3h1.386c.51 0 .955.343 1.087.835l.383 1.437M7.5 14.25a3 3 0 0 0-3 3h15.75m-12.75-3h11.218c1.121-2.3 2.1-4.684 2.924-7.138a60.114 60.114 0 0 0-16.536-1.84M7.5 14.25 5.106 5.272M6 20.25a.75.75 0 1 1-1.5 0 .75.75 0 0 1 1.5 0Zm12.75 0a.75.75 0 1 1-1.5 0 .75.75 0 0 1 1.5 0Z"
let chevronDownPath: String = "m19.5 8.25-7.5 7.5-7.5-7.5"
let arrowLeftPath: String = "M10.5 19.5 3 12m0 0 7.5-7.5M3 12h18"
let arrowRightPath: String = "M13.5 4.5 21 12m0 0-7.5 7.5M21 12H3"
let plusPath: String = "M12 4.5v15m7.5-7.5h-15"
let minusPath: String = "M5 12h14"

type LogoSize =
  | SmallLogo
  | LargeLogo

/// `LogoSquare`: the bordered two-triangle mark.
function logoSquare(size: LogoSize): Node {
  let box = size == SmallLogo ? "h-[30px] w-[30px] rounded-lg" : "h-[40px] w-[40px] rounded-xl"
  let mark = size == SmallLogo ? "h-[10px] w-[10px]" : "h-[16px] w-[16px]"
  return <div class={"flex flex-none items-center justify-center border border-neutral-200 bg-white dark:border-neutral-700 dark:bg-black " + box}><svg xmlns="http://www.w3.org/2000/svg" aria-label="Acme Store logo" viewBox="0 0 32 28" class={"h-4 w-4 fill-black dark:fill-white " + mark}><path d="M21.5758 9.75769L16 0L0 28H11.6255L21.5758 9.75769Z"></path><path d="M26.2381 17.9167L20.7382 28H32L26.2381 17.9167Z"></path></svg></div>
}

// ---------------------------------------------------------------- images

// next/image defaults: device sizes, then image sizes, ascending.
let allWidths: List<Int> = [32, 48, 64, 96, 128, 256, 384, 640, 750, 828, 1080, 1200, 1920, 2048, 3840]
let firstDeviceWidth: Int = 640

/// `/_next/image?url=<encodeURIComponent(src)>&w=<w>&q=75`. Fixture file
/// names are `[a-z0-9-]+.png`, so only the slashes need escaping.
export function imageUrl(file: String, width: Int): String {
  return "/_next/image?url=%2Fcatalog%2Fimages%2F" + file + "&w=" + int.toString(of: width) + "&q=75"
}

// next/image `getWidths` for `fill` images: candidates no smaller than the
// first device size times the smallest `vw` share named in `sizes`.
function fillWidths(sizes: String): List<Int> {
  let smallest = list.fold(over: text.words(of: sizes), from: 100, with: (lowest: Int, word: String) => match viewportShare(word: word) {
    None => lowest,
    Some(share) => share < lowest ? share : lowest,
  })
  return list.filter(over: allWidths, where: (width: Int) => times(left: width, right: 100) >= times(left: firstDeviceWidth, right: smallest) ? Keep : Drop)
}

function viewportShare(word: String): Option<Int> {
  let full = string.length(of: word)
  let trimmed = full > 0 && string.slice(of: word, from: minus(left: full, right: 1), to: full) == "," ? string.slice(of: word, from: 0, to: minus(left: full, right: 1)) : word
  let length = string.length(of: trimmed)
  if (length < 3 || string.slice(of: trimmed, from: minus(left: length, right: 2), to: length) != "vw") {
    return None
  }
  return text.parseInteger(of: string.slice(of: trimmed, from: 0, to: minus(left: length, right: 2)))
}

/// `srcset` candidates are described by width (`fill`) or density (fixed).
type Descriptor = | ByWidth | ByDensity

function srcSet(file: String, widths: List<Int>, descriptor: Descriptor): String {
  return joinComma(items: list.map(over: indexedWidths(widths: widths), transform: (entry: WidthEntry) => imageUrl(file: file, width: entry.width) + " " + match descriptor {
    ByWidth => int.toString(of: entry.width) + "w",
    ByDensity => int.toString(of: plus(left: entry.position, right: 1)) + "x",
  }))
}

type WidthEntry = WidthEntry(width: Int, position: Int)

function indexedWidths(widths: List<Int>): List<WidthEntry> {
  return list.reverse(of: list.fold(over: widths, from: [], with: (done: List<WidthEntry>, width: Int) => list.prepend(item: WidthEntry(width: width, position: countOf(items: done)), onto: done)))
}

/// next/image always has width candidates; without any, `imageUrl` asks for 0.
function lastWidth(widths: List<Int>): Int {
  return match list.last(of: widths) | Some(width) => width | None => 0
}

let fillStyle: String = "position:absolute;height:100%;width:100%;left:0;top:0;right:0;bottom:0;color:transparent"

/// Whether the browser loads an image before it nears the viewport.
export type ImagePriority =
  | Eager
  | Lazy

/// A `fill` image with `sizes`. Priority images load eagerly (and are
/// preloaded in the head); the others are `loading="lazy"`.
export function fillImage(file: String, alt: String, classes: String, sizes: String, priority: ImagePriority): Node {
  let widths = fillWidths(sizes: sizes)
  let set = srcSet(file: file, widths: widths, descriptor: ByWidth)
  let src = imageUrl(file: file, width: lastWidth(widths: widths))
  return priority == Eager
    ? <img alt={alt} decoding="async" data-nimg="fill" class={classes} style={fillStyle} sizes={sizes} srcset={set} src={src}/>
    : <img alt={alt} loading="lazy" decoding="async" data-nimg="fill" class={classes} style={fillStyle} sizes={sizes} srcset={set} src={src}/>
}

/// The `<link rel="preload">` React emits for a priority `fill` image.
export function preloadImage(file: String, sizes: String): Node {
  let set = srcSet(file: file, widths: fillWidths(sizes: sizes), descriptor: ByWidth)
  return <link rel="preload" as="image" imagesrcset={set} imagesizes={sizes}/>
}

/// How a `style` attribute reads in the settled DOM: as React serialized it
/// on the server (`color:transparent`) or as the browser's CSSOM wrote it
/// when React set it on the client (`color: transparent;`).
export type StyleSource = | ServerRendered | ClientRendered

// next/image for a fixed width: the smallest candidates covering 1x and 2x.
function fixedImage(file: String, alt: String, size: Int, classes: String, source: StyleSource): Node {
  let first = candidateFor(width: size)
  let second = candidateFor(width: times(left: size, right: 2))
  let widths = first == second ? [first] : [first, second]
  let set = srcSet(file: file, widths: widths, descriptor: ByDensity)
  let dimension = int.toString(of: size)
  return <img alt={alt} loading="lazy" width={dimension} height={dimension} decoding="async" data-nimg="1" class={classes} style={match source | ServerRendered => "color:transparent" | ClientRendered => "color: transparent;"} srcset={set} src={imageUrl(file: file, width: lastWidth(widths: widths))}/>
}

function candidateFor(width: Int): Int {
  return match list.head(of: list.filter(over: allWidths, where: (candidate: Int) => candidate >= width ? Keep : Drop)) {
    Some(found) => found,
    None => lastWidth(widths: allWidths),
  }
}

// ---------------------------------------------------------------- tiles

function price(amount: Money, classes: String, codeClasses: String): Node {
  return <p class={classes}>${ui.text(of: moneyFormat(value: amount))}<span class={"ml-1 inline" + codeClasses}>${ui.text(of: currencyCode(value: amount))}</span></p>
}

/// A computed amount. One too large to represent is shown as such.
function cartPrice(amount: Result<Money, MoneyError>, classes: String, codeClasses: String): Node {
  return match amount {
    Ok(value) => price(amount: value, classes: classes, codeClasses: codeClasses),
    Err(error) => <p class={classes}>${ui.text(of: error.message)}</p>,
  }
}

function moneyFormat(value: Money): String {
  return money.format(of: value)
}

function currencyCode(value: Money): String {
  return money.currencyCode(of: value.currency)
}

/// A bare `<p>` price (no class attribute), as `Price` renders without one.
function plainPrice(value: Money): Node {
  return <p>${ui.text(of: moneyFormat(value: value))}<span class="ml-1 inline">${ui.text(of: currencyCode(value: value))}</span></p>
}

type LabelPosition = | Bottom | Center

function label(title: String, value: Money, position: LabelPosition): Node {
  let placement = match position | Center => " lg:px-20 lg:pb-[35%]" | Bottom => ""
  return <div class={"absolute bottom-0 left-0 flex w-full px-4 pb-4 @container/label" + placement}><div class="flex items-center rounded-full border bg-white/70 p-1 text-xs font-semibold text-black backdrop-blur-md dark:border-neutral-800 dark:bg-black/70 dark:text-white"><h3 class="mr-4 line-clamp-2 grow pl-2 leading-none tracking-tight">${ui.text(of: title)}</h3>${price(amount: value, classes: "flex-none rounded-full bg-blue-600 p-2 text-white", codeClasses: " hidden @[275px]/label:inline")}</div></div>
}

let tileClasses: String = "group flex h-full w-full items-center justify-center overflow-hidden rounded-lg border bg-white hover:border-blue-600 dark:bg-black"
let interactiveImage: String = "relative h-full w-full object-contain transition duration-300 ease-in-out group-hover:scale-105"

/// `GridTileImage` with a label: a product tile.
function productTile(item: Product, sizes: String, position: LabelPosition, priority: ImagePriority): Node {
  return <div class={tileClasses + " relative border-neutral-200 dark:border-neutral-800"}>${fillImage(file: item.gallery.featured.file, alt: item.title, classes: interactiveImage, sizes: sizes, priority: priority)}${label(title: item.title, value: product.maxPrice(of: item), position: position)}</div>
}

// ---------------------------------------------------------------- navbar

let searchInputClasses: String = "text-md w-full rounded-lg border bg-white px-4 py-2 text-black placeholder:text-neutral-500 md:text-sm dark:border-neutral-800 dark:bg-transparent dark:text-white dark:placeholder:text-neutral-400"

/// `Search`: a GET form to /search prefilled from the current `q`.
export function searchForm(query: String): Node {
  return <form action="/search" class="w-max-[550px] relative w-full lg:w-80 xl:w-full" data-uno="search"><input type="text" placeholder="Search for products..." autocomplete="off" class={searchInputClasses} name="q" value={query}/><div class="absolute right-0 top-0 mr-3 flex h-full items-center">${outlineIcon(classes: "h-4", path: magnifierPath)}</div></form>
}

/// `OpenCart`: the bordered cart icon with the quantity badge.
export function openCart(quantity: Int): Node {
  let badge = quantity > 0 ? <div class="absolute right-0 top-0 -mr-2 -mt-2 h-4 w-4 rounded-sm bg-blue-600 text-[11px] font-medium text-white">${ui.text(of: int.toString(of: quantity))}</div> : ui.frag(children: [])
  return <div class="relative flex h-11 w-11 items-center justify-center rounded-md border border-neutral-200 text-black transition-colors dark:border-neutral-700 dark:text-white">${outlineIcon(classes: "h-4 transition-all ease-in-out hover:scale-110", path: shoppingCartPath)}${badge}</div>
}

export function navbar(siteName: String, menu: List<Link>, query: String, cartQuantity: Int): Node {
  let items = list.map(over: menu, transform: (item: Link) => <li><a class="text-neutral-500 underline-offset-4 hover:text-black hover:underline dark:text-neutral-400 dark:hover:text-neutral-300" href={item.path}>${ui.text(of: item.title)}</a></li>)
  return <nav class="relative flex items-center justify-between p-4 lg:px-6">
    <div class="block flex-none md:hidden"><button aria-label="Open mobile menu" class="flex h-11 w-11 items-center justify-center rounded-md border border-neutral-200 text-black transition-colors md:hidden dark:border-neutral-700 dark:text-white" data-uno="open-menu">${outlineIcon(classes: "h-4", path: barsPath)}</button></div>
    <div class="flex w-full items-center">
      <div class="flex w-full md:w-1/3"><a class="mr-2 flex w-full items-center justify-center md:w-auto lg:mr-6" href="/">${logoSquare(size: LargeLogo)}<div class="ml-2 flex-none text-sm font-medium uppercase md:hidden lg:block">${ui.text(of: siteName)}</div></a>${items == [] ? ui.frag(children: []) : <ul class="hidden gap-6 text-sm md:flex md:items-center">${ui.frag(children: items)}</ul>}</div>
      <div class="hidden justify-center md:flex md:w-1/3">${searchForm(query: query)}</div>
      <div class="flex justify-end md:w-1/3"><button aria-label="Open cart" data-uno="open-cart">${openCart(quantity: cartQuantity)}</button></div>
    </div>
  </nav>
}

// ---------------------------------------------------------------- footer

export function footer(siteName: String, companyName: String, menu: List<Link>, pathname: String, year: Int): Node {
  let copyrightDate = year > 2023 ? "2023-" + int.toString(of: year) : "2023"
  let copyrightName = companyName == "" ? siteName : companyName
  let period = copyrightName != "" && string.slice(of: copyrightName, from: minus(left: string.length(of: copyrightName), right: 1), to: string.length(of: copyrightName)) != "." ? "." : ""
  let items = list.map(over: menu, transform: (item: Link) => <li><a class={"block p-2 text-lg underline-offset-4 hover:text-black hover:underline md:inline-block md:text-sm dark:hover:text-neutral-300" + (item.path == pathname ? " text-black dark:text-neutral-300" : "")} href={item.path}>${ui.text(of: item.title)}</a></li>)
  return <footer class="text-sm text-neutral-500 dark:text-neutral-400">
    <div class="mx-auto flex w-full max-w-7xl flex-col gap-6 border-t border-neutral-200 px-6 py-12 text-sm md:flex-row md:gap-12 md:px-4 min-[1320px]:px-0 dark:border-neutral-700">
      <div><a class="flex items-center gap-2 text-black md:pt-1 dark:text-white" href="/">${logoSquare(size: SmallLogo)}<span class="uppercase">${ui.text(of: siteName)}</span></a></div>
      ${items == [] ? ui.frag(children: []) : <nav><ul>${ui.frag(children: items)}</ul></nav>}
      <div class="md:ml-auto"><a class="flex h-8 w-max flex-none items-center justify-center rounded-md border border-neutral-200 bg-white text-xs text-black dark:border-neutral-700 dark:bg-black dark:text-white" aria-label="Deploy on Vercel" href="https://vercel.com/templates/next.js/nextjs-commerce"><span class="px-3">▲</span><hr class="h-full border-r border-neutral-200 dark:border-neutral-700"/><span class="px-3">Deploy</span></a></div>
    </div>
    <div class="border-t border-neutral-200 py-6 text-sm dark:border-neutral-700">
      <div class="mx-auto flex w-full max-w-7xl flex-col items-center gap-1 px-4 md:flex-row md:gap-0 md:px-4 min-[1320px]:px-0">
        <p>${ui.frag(children: reactText(parts: ["© ", copyrightDate, " ", copyrightName, period, " ", "All rights reserved."]))}</p>
        <hr class="mx-4 hidden h-4 w-[1px] border-l border-neutral-400 md:inline-block"/>
        <p><a href="https://github.com/vercel/commerce">View the source</a></p>
        <p class="md:ml-auto"><a href="https://vercel.com" class="text-black dark:text-white">Created by ▲ Vercel</a></p>
      </div>
    </div>
  </footer>
}

// ---------------------------------------------------------------- home

let featuredLargeSizes: String = "(min-width: 768px) 66vw, 100vw"
let featuredSmallSizes: String = "(min-width: 768px) 33vw, 100vw"
let carouselSizes: String = "(min-width: 1024px) 25vw, (min-width: 768px) 33vw, 50vw"

/// The head preloads of the homepage's two priority tiles.
export function homePreloads(featured: List<Product>): List<Node> {
  return match featured {
    // The catalog loader requires three featured products.
    [first, second, ..._] => [preloadImage(file: first.gallery.featured.file, sizes: featuredLargeSizes), preloadImage(file: second.gallery.featured.file, sizes: featuredSmallSizes)],
    _ => [],
  }
}

export function home(featured: List<Product>, carousel: List<Product>): List<Node> {
  let grid = match featured {
    [first, second, third, ..._] => <section class="mx-auto grid max-w-(--breakpoint-2xl) gap-4 px-4 pb-4 md:grid-cols-6 md:grid-rows-2 lg:max-h-[calc(100vh-200px)]">
      ${featuredItem(item: first, wrapper: "md:col-span-4 md:row-span-2", sizes: featuredLargeSizes, priority: Eager, position: Center)}
      ${featuredItem(item: second, wrapper: "md:col-span-2 md:row-span-1", sizes: featuredSmallSizes, priority: Eager, position: Bottom)}
      ${featuredItem(item: third, wrapper: "md:col-span-2 md:row-span-1", sizes: featuredSmallSizes, priority: Lazy, position: Bottom)}
    </section>,
    _ => ui.frag(children: []),
  }
  let repeated = list.fold(over: [carousel, carousel, carousel], from: [], with: (done: List<Product>, part: List<Product>) => list.fold(over: part, from: done, with: (inner: List<Product>, item: Product) => list.append(item: item, onto: inner)))
  let slides = list.map(over: repeated, transform: (item: Product) => <li class="relative aspect-square h-[30vh] max-h-[275px] w-2/3 max-w-[475px] flex-none md:w-1/3"><a class="relative h-full w-full" href={"/product/" + item.handle}>${productTile(item: item, sizes: carouselSizes, position: Bottom, priority: Lazy)}</a></li>)
  return [grid, <div class="w-full overflow-x-auto pb-6 pt-1"><ul class="flex animate-carousel gap-4">${ui.frag(children: slides)}</ul></div>]
}

function featuredItem(item: Product, wrapper: String, sizes: String, priority: ImagePriority, position: LabelPosition): Node {
  return <div class={wrapper}><a class="relative block aspect-square h-full w-full" href={"/product/" + item.handle}>${productTile(item: item, sizes: sizes, position: position, priority: priority)}</a></div>
}

// ---------------------------------------------------------------- search

/// The current location of a search page, as `usePathname` and
/// `useSearchParams` see it.
export type Location = Location(pathname: String, params: List<Pair>)

function createUrl(pathname: String, params: List<Pair>): String {
  let query = urlencoded.serialize(pairs: params)
  return query == "" ? pathname : pathname + "?" + query
}

/// `PathFilterItem`: a collection link keeping the query except `q`.
function collectionItem(item: Link, location: Location): Node {
  let href = createUrl(pathname: item.path, params: list.filter(over: location.params, where: (pair: Pair) => pair.name == "q" ? Drop : Keep))
  let classes = "w-full text-sm underline-offset-4 hover:underline dark:hover:text-neutral-100"
  return <li class="mt-2 flex text-black dark:text-white">${location.pathname == item.path
    ? <p href={href} class={classes + " underline underline-offset-4"}>${ui.text(of: item.title)}</p>
    : <a class={classes} href={href}>${ui.text(of: item.title)}</a>}</li>
}

/// `SortFilterItem`: the current pathname plus `q` (if any) and `sort`.
function sortItem(item: Sorting, location: Location): Node {
  let query = match urlencoded.firstValue(pairs: location.params, name: "q") | Some(value) => value == "" ? [] : [Pair(name: "q", value: value)] | None => []
  let sortPair = match item.slug | Some(slug) => [Pair(name: "sort", value: slug)] | None => []
  let href = createUrl(pathname: location.pathname, params: list.fold(over: sortPair, from: query, with: (done: List<Pair>, pair: Pair) => list.append(item: pair, onto: done)))
  let active = urlencoded.firstValue(pairs: location.params, name: "sort") == item.slug
  let classes = "w-full hover:underline hover:underline-offset-4"
  return <li class="mt-2 flex text-sm text-black dark:text-white">${active
    ? <p href={href} class={classes + " underline underline-offset-4"}>${ui.text(of: item.title)}</p>
    : <a class={classes} href={href}>${ui.text(of: item.title)}</a>}</li>
}

/// `FilterItemDropdown`: the bordered label (the last active item, or
/// nothing) and, when open, the panel. The browser re-renders it on toggle.
export function dropdown(kind: String, activeTitle: String, panel: Node): Node {
  return <div class="relative" data-uno={"dropdown-" + kind}><div class="flex w-full items-center justify-between rounded-sm border border-black/30 px-4 py-2 text-sm dark:border-white/30" data-uno="toggle-dropdown"><div>${ui.text(of: activeTitle)}</div>${outlineIcon(classes: "h-4", path: chevronDownPath)}</div>${panel}</div>
}

/// The open dropdown panel (rendered by the browser when toggled).
export function dropdownPanel(items: List<Node>): Node {
  return <div class="absolute z-40 w-full rounded-b-md bg-white p-4 shadow-md dark:bg-black">${ui.frag(children: items)}</div>
}

export function collectionItems(collections: List<Link>, location: Location): List<Node> {
  return list.map(over: collections, transform: (item: Link) => collectionItem(item: item, location: location))
}

export function sortItems(location: Location): List<Node> {
  return list.map(over: sorting.sortings, transform: (item: Sorting) => sortItem(item: item, location: location))
}

export function activeCollection(collections: List<Link>, location: Location): String {
  return list.fold(over: collections, from: "", with: (found: String, item: Link) => item.path == location.pathname ? item.title : found)
}

export function activeSort(location: Location): String {
  return list.fold(over: sorting.sortings, from: "", with: (found: String, item: Sorting) => urlencoded.firstValue(pairs: location.params, name: "sort") == item.slug ? item.title : found)
}

/// `app/search/layout.tsx`: collections | results | sort, then the footer.
export function searchLayout(collections: List<Link>, location: Location, content: List<Node>, footerNode: Node): List<Node> {
  return [
    <div class="mx-auto flex max-w-(--breakpoint-2xl) flex-col gap-8 px-4 pb-4 text-black md:flex-row dark:text-white">
      <div class="order-first w-full flex-none md:max-w-[125px]"><nav><h3 class="hidden text-xs text-neutral-500 md:block dark:text-neutral-400">Collections</h3><ul class="hidden md:block">${ui.frag(children: collectionItems(collections: collections, location: location))}</ul><ul class="md:hidden">${dropdown(kind: "collections", activeTitle: activeCollection(collections: collections, location: location), panel: ui.frag(children: []))}</ul></nav></div>
      <div class="order-last min-h-screen w-full md:order-none" data-uno="results">${ui.frag(children: content)}</div>
      <div class="order-none flex-none md:order-last md:w-[125px]"><nav><h3 class="hidden text-xs text-neutral-500 md:block dark:text-neutral-400">Sort by</h3><ul class="hidden md:block">${ui.frag(children: sortItems(location: location))}</ul><ul class="md:hidden">${dropdown(kind: "sort", activeTitle: activeSort(location: location), panel: ui.frag(children: []))}</ul></nav></div>
    </div>,
    footerNode,
  ]
}

let resultSizes: String = "(min-width: 768px) 33vw, (min-width: 640px) 50vw, 100vw"

/// One result of the search grid (`ProductGridItems`). The catalog is
/// immutable, so the server renders these once at startup.
export function resultItem(item: Product): Node {
  return <li class="aspect-square transition-opacity animate-fadeIn"><a class="relative inline-block h-full w-full" href={"/product/" + item.handle}>${productTile(item: item, sizes: resultSizes, position: Bottom, priority: Lazy)}</a></li>
}

function productGrid(items: List<Node>): Node {
  return <ul class="grid grid-flow-row gap-4 grid-cols-1 sm:grid-cols-2 lg:grid-cols-3">${ui.frag(children: items)}</ul>
}

/// `app/search/page.tsx`; `items` are the rendered `resultItem`s.
export function searchResults(query: String, items: List<Node>): List<Node> {
  let count = countOf(items: items)
  let sentence = query == "" ? [] : [<p class="mb-4">${ui.text(of: count == 0 ? "There are no products that match " : "Showing " + int.toString(of: count) + (count > 1 ? " results" : " result") + " for ")}<span class="font-bold">${ui.frag(children: reactText(parts: ["\"", query, "\""]))}</span></p>]
  return count == 0 ? sentence : list.append(item: productGrid(items: items), onto: sentence)
}

/// `app/search/[collection]/page.tsx`; `items` are rendered `resultItem`s.
export function collectionResults(items: List<Node>): List<Node> {
  return [<section>${items == [] ? <p class="py-3 text-lg">No products found in this collection</p> : productGrid(items: items)}</section>]
}

/// `app/search/loading.tsx` inside the search layout, shown while a client
/// navigation into /search is pending.
export let searchLoading: List<Node> = [<div class="mb-4 h-6"></div>, <ul class="grid grid-flow-row gap-4 grid-cols-2 lg:grid-cols-3">${ui.frag(children: skeletonCells(count: 12))}</ul>]

function skeletonCells(count: Int): List<Node> {
  if (count <= 0) {
    return []
  }
  return list.prepend(item: <li class="aspect-square transition-opacity animate-pulse bg-neutral-100 dark:bg-neutral-800"></li>, onto: skeletonCells(count: minus(left: count, right: 1)))
}

// ---------------------------------------------------------------- product

let gallerySizes: String = "(min-width: 1024px) 66vw, 100vw"
let relatedSizes: String = "(min-width: 1024px) 20vw, (min-width: 768px) 25vw, (min-width: 640px) 33vw, (min-width: 475px) 50vw, 100vw"
let proseClasses: String = "prose mx-auto max-w-6xl text-base leading-7 text-black prose-headings:mt-8 prose-headings:font-semibold prose-headings:tracking-wide prose-headings:text-black prose-h1:text-5xl prose-h2:text-4xl prose-h3:text-3xl prose-h4:text-2xl prose-h5:text-xl prose-h6:text-lg prose-a:text-black prose-a:underline prose-a:hover:text-neutral-300 prose-strong:text-black prose-ol:mt-8 prose-ol:list-decimal prose-ol:pl-6 prose-ul:mt-8 prose-ul:list-disc prose-ul:pl-6 dark:text-white dark:prose-headings:text-white dark:prose-a:text-white dark:prose-strong:text-white"

/// The preload of the main gallery image, when it exists.
export function productPreloads(item: Product, params: List<Pair>): List<Node> {
  return match mainImage(item: item, params: params) {
    None => [],
    Some(image) => [preloadImage(file: image.file, sizes: gallerySizes)],
  }
}

function mainImage(item: Product, params: List<Pair>): Option<Image> {
  return match product.imageIndex(params: params) {
    NotANumber => None,
    ImageAt(index) => valueAt(values: product.galleryImages(of: item), index: index),
  }
}

/// `components/product/gallery.tsx` (the browser re-renders it in place).
export function gallery(item: Product, params: List<Pair>): Node {
  let images = product.galleryImages(of: item)
  let count = countOf(items: images)
  let current = product.imageIndex(params: params)
  let next = match current | ImageAt(index) => plus(left: index, right: 1) < count ? int.toString(of: plus(left: index, right: 1)) : "0" | NotANumber => "0"
  let previous = match current | ImageAt(index) => index == 0 ? int.toString(of: minus(left: count, right: 1)) : int.toString(of: minus(left: index, right: 1)) | NotANumber => "NaN"
  let main = match mainImage(item: item, params: params) | Some(image) => fillImage(file: image.file, alt: image.altText, classes: "h-full w-full object-contain", sizes: gallerySizes, priority: Eager) | None => ui.frag(children: [])
  let buttonClasses = "h-full px-6 transition-all ease-in-out hover:scale-110 hover:text-black dark:hover:text-white flex items-center justify-center"
  let arrows = count > 1 ? <div class="absolute bottom-[15%] flex w-full justify-center"><div class="mx-auto flex h-11 items-center rounded-full border border-white bg-neutral-50/80 text-neutral-500 backdrop-blur-sm dark:border-black dark:bg-neutral-900/80"><button aria-label="Previous product image" class={buttonClasses} data-uno="image" value={previous}>${outlineIcon(classes: "h-5", path: arrowLeftPath)}</button><div class="mx-1 h-6 w-px bg-neutral-500"></div><button aria-label="Next product image" class={buttonClasses} data-uno="image" value={next}>${outlineIcon(classes: "h-5", path: arrowRightPath)}</button></div></div> : ui.frag(children: [])
  let thumbnails = count > 1 ? <ul class="my-12 flex items-center flex-wrap justify-center gap-2 overflow-auto py-1 lg:mb-0">${ui.frag(children: list.map(over: indexedImages(images: images), transform: (entry: IndexedImage) => <li class="h-20 w-20"><button aria-label="Select product image" class="h-full w-full" data-uno="image" value={int.toString(of: entry.index)}><div class={tileClasses + (current == ImageAt(index: entry.index) ? " border-2 border-blue-600" : " border-neutral-200 dark:border-neutral-800")}>${fixedImage(file: entry.image.file, alt: entry.image.altText, size: 80, classes: interactiveImage, source: ServerRendered)}</div></button></li>))}</ul> : ui.frag(children: [])
  return <form data-uno="gallery"><div class="relative aspect-square h-full max-h-[550px] w-full overflow-hidden">${main}${arrows}</div>${thumbnails}</form>
}

type IndexedImage = IndexedImage(index: Int, image: Image)

function indexedImages(images: List<Image>): List<IndexedImage> {
  return list.reverse(of: list.fold(over: images, from: [], with: (done: List<IndexedImage>, image: Image) => list.prepend(item: IndexedImage(index: countOf(items: done), image: image), onto: done)))
}

/// A form whose server action is in flight shows its pending state.
export type Pending = | Idle | Busy

/// `ProductDescription`: title, price, variant selector, prose, add to cart.
export function productDescription(item: Product, params: List<Pair>, addStatus: String): List<Node> {
  return list.fold(over: [
    [<div class="mb-6 flex flex-col border-b pb-6 dark:border-neutral-700"><h1 class="mb-2 text-5xl font-medium">${ui.text(of: item.title)}</h1><div class="mr-auto w-auto rounded-full bg-blue-600 p-2 text-sm text-white">${plainPrice(value: product.maxPrice(of: item))}</div></div>],
    variantSelector(item: item, params: params),
    [<div class={proseClasses + " mb-6 text-sm leading-tight dark:text-white/[60%]"}><p>${ui.text(of: item.description)}</p></div>],
    [addToCart(item: item, params: params, status: addStatus)],
  ], from: [], with: (done: List<Node>, part: List<Node>) => list.fold(over: part, from: done, with: (inner: List<Node>, node: Node) => list.append(item: node, onto: inner)))
}

let optionBase: String = "flex min-w-[48px] items-center justify-center rounded-full border bg-neutral-100 px-2 py-1 text-sm dark:border-neutral-800 dark:bg-neutral-900"

function variantSelector(item: Product, params: List<Pair>): List<Node> {
  return match product.selectorVisibility(of: item) {
    SelectorHidden => [],
    SelectorShown => {
      let state = product.selector(of: item)
      produce list.map(over: item.options, transform: (option: ProductOption) => <form><dl class="mb-8"><dt class="mb-4 text-sm uppercase tracking-wide">${ui.text(of: option.name)}</dt><dd class="flex flex-wrap gap-3">${ui.frag(children: list.map(over: option.values, transform: (value: String) => optionButton(state: state, params: params, option: option, value: value)))}</dd></dl></form>)
    },
  }
}

function optionButton(state: Selector, params: List<Pair>, option: ProductOption, value: String): Node {
  let name = text.toLowerCase(of: option.name)
  let active = urlencoded.firstValue(pairs: params, name: name) == Some(value)
  return match product.valueAvailability(selector: state, params: params, parameter: name, value: value) {
    Available => <button aria-disabled="false" title={option.name + " " + value} class={optionBase + (active ? " cursor-default ring-2 ring-blue-600" : " ring-1 ring-transparent transition duration-300 ease-in-out hover:ring-blue-600")} data-uno="option" data-name={name} value={value}>${ui.text(of: value)}</button>,
    Unavailable => <button aria-disabled="true" disabled="" title={option.name + " " + value + " (Out of Stock)"} class={optionBase + (active ? " cursor-default ring-2 ring-blue-600" : "") + " relative z-10 cursor-not-allowed overflow-hidden bg-neutral-100 text-neutral-500 ring-1 ring-neutral-300 before:absolute before:inset-x-0 before:-z-10 before:h-px before:-rotate-45 before:bg-neutral-300 before:transition-transform dark:bg-neutral-900 dark:text-neutral-400 dark:ring-neutral-700 dark:before:bg-neutral-700"} data-uno="option" data-name={name} value={value}>${ui.text(of: value)}</button>,
  }
}

let addButtonClasses: String = "relative flex w-full items-center justify-center rounded-full bg-blue-600 p-4 tracking-wide text-white"

function addToCart(item: Product, params: List<Pair>, status: String): Node {
  let plusIcon = <div class="absolute left-0 ml-4">${outlineIcon(classes: "h-5", path: plusPath)}</div>
  let button = match product.availability(of: item) {
    Unavailable => <button disabled="" class={addButtonClasses + " cursor-not-allowed opacity-60 hover:opacity-60"}>Out Of Stock</button>,
    Available => match product.selectedVariant(product: item, params: params) {
      None => <button aria-label="Please select an option" disabled="" class={addButtonClasses + " cursor-not-allowed opacity-60 hover:opacity-60"}>${plusIcon}Add To Cart</button>,
      Some(variant) => <button aria-label="Add to cart" class={addButtonClasses + " hover:opacity-90"} data-uno="add-to-cart" value={variant.id}>${plusIcon}Add To Cart</button>,
    },
  }
  return <form data-uno="add-form">${button}<p aria-live="polite" class="sr-only" role="status">${ui.text(of: status)}</p></form>
}

/// `RelatedProducts` (nothing when empty). Static per product, so the
/// server renders it once at startup.
export function relatedProducts(related: List<Product>): Node {
  return related == [] ? ui.frag(children: []) : <div class="py-8"><h2 class="mb-4 text-2xl font-bold">Related Products</h2><ul class="flex w-full gap-4 overflow-x-auto pt-1">${ui.frag(children: list.map(over: related, transform: (other: Product) => <li class="aspect-square w-full flex-none min-[475px]:w-1/2 sm:w-1/3 md:w-1/4 lg:w-1/5"><a class="relative h-full w-full" href={"/product/" + other.handle}>${productTile(item: other, sizes: relatedSizes, position: Bottom, priority: Lazy)}</a></li>))}</ul></div>
}

/// The product page body (`app/product/[handle]/page.tsx`), with the
/// JSON-LD script first. `relatedSection` is the rendered `relatedProducts`.
export function productPage(item: Product, params: List<Pair>, jsonLd: String, relatedSection: Node, footerNode: Node): List<Node> {
  return [
    <script type="application/ld+json">${ui.text(of: jsonLd)}</script>,
    <div class="mx-auto max-w-(--breakpoint-2xl) px-4">
      <div class="flex flex-col rounded-lg border border-neutral-200 bg-white p-8 md:p-12 lg:flex-row lg:gap-8 dark:border-neutral-800 dark:bg-black">
        <div class="h-full w-full basis-full lg:basis-4/6" data-uno="gallery-region">${gallery(item: item, params: params)}</div>
        <div class="basis-full lg:basis-2/6" data-uno="description">${ui.frag(children: productDescription(item: item, params: params, addStatus: ""))}</div>
      </div>
      ${relatedSection}
    </div>,
    footerNode,
  ]
}

// ---------------------------------------------------------------- CMS pages

/// `app/[page]/page.tsx` inside `app/[page]/layout.tsx`. `body` is fixture
/// markup restricted by catalog rule 9; `updated` is the formatted date.
export function cmsPage(title: String, body: String, updated: String, footerNode: Node): List<Node> {
  return [
    <div class="w-full"><div class="mx-8 max-w-2xl py-20 sm:mx-auto"><h1 class="mb-8 text-5xl font-bold">${ui.text(of: title)}</h1><div class={proseClasses + " mb-8"}>${ui.raw(trustedHtml: body)}</div><p class="text-sm italic">${ui.text(of: "This document was last updated on " + updated + ".")}</p></div></div>,
    footerNode,
  ]
}

let monthNames: List<String> = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

/// `Intl.DateTimeFormat("en-US", { year: "numeric", month: "long", day:
/// "numeric" })` of a fixture timestamp `YYYY-MM-DDTHH:MM:SSZ` in UTC. Text in
/// any other form is shown as it is.
export function longDate(timestamp: String): String {
  let name = match text.parseInteger(of: string.slice(of: timestamp, from: 5, to: 7)) {
    Some(month) => valueAt(values: monthNames, index: minus(left: month, right: 1)),
    None => None,
  }
  let day = text.parseInteger(of: string.slice(of: timestamp, from: 8, to: 10))
  return match text.parseInteger(of: string.slice(of: timestamp, from: 0, to: 4)) {
    None => timestamp,
    Some(year) => match day {
      None => timestamp,
      Some(dayOfMonth) => match name {
        None => timestamp,
        Some(month) => month + " " + int.toString(of: dayOfMonth) + ", " + int.toString(of: year),
      },
    },
  }
}

// ---------------------------------------------------------------- errors

/// Next's default not-found UI. Where it replaced a route's segment after
/// hydration (routes that exist, answering 200) React set its styles through
/// the CSSOM; on unmatched paths (404) they are the server's compact form.
export function notFound(source: StyleSource): Node {
  return match source {
    ClientRendered => notFoundClient,
    ServerRendered => <div style={"font-family:system-ui,\"Segoe UI\",Roboto,Helvetica,Arial,sans-serif,\"Apple Color Emoji\",\"Segoe UI Emoji\";height:100vh;text-align:center;display:flex;flex-direction:column;align-items:center;justify-content:center"}><div><style>body{color:#000;background:#fff;margin:0}.next-error-h1{border-right:1px solid rgba(0,0,0,.3)}@media (prefers-color-scheme:dark){body{color:#fff;background:#000}.next-error-h1{border-right:1px solid rgba(255,255,255,.3)}}</style><h1 class="next-error-h1" style="display:inline-block;margin:0 20px 0 0;padding:0 23px 0 0;font-size:24px;font-weight:500;vertical-align:top;line-height:49px">404</h1><div style="display:inline-block"><h2 style="font-size:14px;font-weight:400;line-height:49px;margin:0">This page could not be found.</h2></div></div></div>,
  }
}

let notFoundClient: Node = <div style={"font-family: system-ui, \"Segoe UI\", Roboto, Helvetica, Arial, sans-serif, \"Apple Color Emoji\", \"Segoe UI Emoji\"; height: 100vh; text-align: center; display: flex; flex-direction: column; align-items: center; justify-content: center;"}><div><style>body{color:#000;background:#fff;margin:0}.next-error-h1{border-right:1px solid rgba(0,0,0,.3)}@media (prefers-color-scheme:dark){body{color:#fff;background:#000}.next-error-h1{border-right:1px solid rgba(255,255,255,.3)}}</style><h1 class="next-error-h1" style="display: inline-block; margin: 0px 20px 0px 0px; padding: 0px 23px 0px 0px; font-size: 24px; font-weight: 500; vertical-align: top; line-height: 49px;">404</h1><div style="display: inline-block;"><h2 style="font-size: 14px; font-weight: 400; line-height: 49px; margin: 0px;">This page could not be found.</h2></div></div></div>

/// `app/error.tsx`.
export let errorCard: Node = <div class="mx-auto my-4 flex max-w-xl flex-col rounded-lg border border-neutral-200 bg-white p-8 md:p-12 dark:border-neutral-800 dark:bg-black"><h2 class="text-xl font-bold">Oh no!</h2><p class="my-2">There was an issue with our storefront. This could be a temporary issue, please try your action again.</p><button class="mx-auto mt-4 flex w-full items-center justify-center rounded-full bg-blue-600 p-4 tracking-wide text-white hover:opacity-90" data-uno="retry">Try Again</button></div>

// ---------------------------------------------------------------- overlays

let focusGuardStyle: String = "position: fixed; top: 1px; left: 1px; width: 1px; height: 0px; padding: 0px; margin: -1px; overflow: hidden; clip: rect(0px, 0px, 0px, 0px); white-space: nowrap; border-width: 0px;"

/// Headless UI `Dialog` in its portal, with the backdrop and the panel. The
/// browser animates the `data-uno="backdrop"`/`"panel"` transitions.
export function dialog(name: String, panelClasses: String, panel: List<Node>): Node {
  return <div id="headlessui-portal-root" data-uno={"dialog-" + name}><div data-headlessui-portal=""><button type="button" data-headlessui-focus-guard="true" aria-hidden="true" style={focusGuardStyle}></button><div><div class="relative z-50" id={"headlessui-dialog-" + name} role="dialog" tabindex="-1" aria-modal="true" data-headlessui-state="open" data-open="" style=""><div class="fixed inset-0 bg-black/30" aria-hidden="true" style="" data-uno="backdrop"></div><div class={panelClasses} id={"headlessui-dialog-panel-" + name} data-headlessui-state="open" data-open="" style="" data-uno="panel">${ui.frag(children: panel)}</div></div></div><button type="button" data-headlessui-focus-guard="true" aria-hidden="true" style={focusGuardStyle}></button></div></div>
}

export let cartPanelClasses: String = "fixed bottom-0 right-0 top-0 flex h-full w-full flex-col border-l border-neutral-200 bg-white/80 p-6 text-black backdrop-blur-xl md:w-[390px] dark:border-neutral-700 dark:bg-black/80 dark:text-white"
export let menuPanelClasses: String = "fixed bottom-0 left-0 right-0 top-0 flex h-full w-full flex-col bg-white pb-6 dark:bg-black"

/// `MobileMenu` panel content.
export function mobileMenu(menu: List<Link>, query: String): List<Node> {
  let items = list.map(over: menu, transform: (item: Link) => <li class="py-2 text-xl text-black transition-colors hover:text-neutral-500 dark:text-white"><a href={item.path}>${ui.text(of: item.title)}</a></li>)
  return [<div class="p-4"><button class="mb-4 flex h-11 w-11 items-center justify-center rounded-md border border-neutral-200 text-black transition-colors dark:border-neutral-700 dark:text-white" aria-label="Close mobile menu" data-uno="close-menu">${outlineIcon(classes: "h-6", path: xMarkPath)}</button><div class="mb-4 w-full">${searchForm(query: query)}</div>${items == [] ? ui.frag(children: []) : <ul class="flex w-full flex-col">${ui.frag(children: items)}</ul>}</div>]
}

/// Status texts of the forms inside the cart modal, keyed by variant id.
export type LineStatus = LineStatus(variantId: String, remove: String, minus: String, plus: String)

/// `CartModal` panel content. `lines` are already sorted for display.
export function cartPanel(current: Cart, lines: List<CartLine>, statuses: List<LineStatus>, checkout: Pending): List<Node> {
  let header = <div class="flex items-center justify-between"><p class="text-lg font-semibold">My Cart</p><button aria-label="Close cart" data-uno="close-cart"><div class="relative flex h-11 w-11 items-center justify-center rounded-md border border-neutral-200 text-black transition-colors dark:border-neutral-700 dark:text-white">${outlineIcon(classes: "h-6 transition-all ease-in-out hover:scale-110", path: xMarkPath)}</div></button></div>
  return lines == []
    ? [header, <div class="mt-20 flex w-full flex-col items-center justify-center overflow-hidden">${outlineIcon(classes: "h-16", path: shoppingCartPath)}<p class="mt-6 text-center text-2xl font-bold">Your cart is empty.</p></div>]
    : [header, <div class="flex h-full flex-col justify-between overflow-hidden p-1">
      <ul class="grow overflow-auto py-4">${ui.frag(children: list.map(over: lines, transform: (line: CartLine) => cartLine(line: line, status: statusFor(statuses: statuses, variantId: line.merchandise.id))))}</ul>
      <div class="py-4 text-sm text-neutral-500 dark:text-neutral-400">
        <div class="mb-3 flex items-center justify-between border-b border-neutral-200 pb-1 dark:border-neutral-700"><p>Taxes</p>${price(amount: cart.tax(of: current), classes: "text-right text-base text-black dark:text-white", codeClasses: "")}</div>
        <div class="mb-3 flex items-center justify-between border-b border-neutral-200 pb-1 pt-1 dark:border-neutral-700"><p>Shipping</p><p class="text-right">Calculated at checkout</p></div>
        <div class="mb-3 flex items-center justify-between border-b border-neutral-200 pb-1 pt-1 dark:border-neutral-700"><p>Total</p>${cartPrice(amount: cart.total(of: current), classes: "text-right text-base text-black dark:text-white", codeClasses: "")}</div>
      </div>
      <form data-uno="checkout-form">${match checkout {
        Idle => <button class="block w-full rounded-full bg-blue-600 p-3 text-center text-sm font-medium text-white opacity-90 hover:opacity-100" type="submit" data-uno="checkout">Proceed to Checkout</button>,
        Busy => <button class="block w-full rounded-full bg-blue-600 p-3 text-center text-sm font-medium text-white opacity-90 hover:opacity-100" type="submit" disabled="">${loadingDots(color: "bg-white")}</button>,
      }}</form>
    </div>]
}

function statusFor(statuses: List<LineStatus>, variantId: String): LineStatus {
  return match list.head(of: list.filter(over: statuses, where: (status: LineStatus) => status.variantId == variantId ? Keep : Drop)) {
    Some(found) => found,
    None => LineStatus(variantId: variantId, remove: "", minus: "", plus: ""),
  }
}

function loadingDots(color: String): Node {
  let dots = "mx-[1px] inline-block h-1 w-1 animate-blink rounded-md"
  return <span class="mx-2 inline-flex items-center"><span class={dots + " " + color}></span><span class={dots + " animation-delay-[200ms] " + color}></span><span class={dots + " animation-delay-[400ms] " + color}></span></span>
}

let quantityButton: String = "ease flex h-full min-w-[36px] max-w-[36px] flex-none items-center justify-center rounded-full p-2 transition-all duration-200 hover:border-neutral-800 hover:opacity-80"

function cartLine(line: CartLine, status: LineStatus): Node {
  let item = line.merchandise
  let variantTitle = item.title == product.defaultOptionValue ? ui.frag(children: []) : <p class="text-sm text-neutral-500 dark:text-neutral-400">${ui.text(of: item.title)}</p>
  let quantity = int.toString(of: line.quantity)
  return <li class="flex w-full flex-col border-b border-neutral-300 dark:border-neutral-700"><div class="relative flex w-full flex-row justify-between px-1 py-4">
    <div class="absolute z-40 -ml-1 -mt-2"><form><button type="submit" aria-label="Remove cart item" class="flex h-[24px] w-[24px] items-center justify-center rounded-full bg-neutral-500" data-uno="remove" value={item.id}>${outlineIcon(classes: "mx-[1px] h-4 w-4 text-white dark:text-black", path: xMarkPath)}</button><p aria-live="polite" class="sr-only" role="status">${ui.text(of: status.remove)}</p></form></div>
    <div class="flex flex-row"><div class="relative h-16 w-16 overflow-hidden rounded-md border border-neutral-300 bg-neutral-300 dark:border-neutral-700 dark:bg-neutral-900 dark:hover:bg-neutral-800">${fixedImage(file: item.product.featuredImage.file, alt: item.product.featuredImage.altText, size: 64, classes: "h-full w-full object-cover", source: ClientRendered)}</div><a class="z-30 ml-2 flex flex-row space-x-4" href={product.merchandiseUrl(handle: item.product.handle, options: item.selectedOptions)} data-uno="cart-link"><div class="flex flex-1 flex-col text-base"><span class="leading-tight">${ui.text(of: item.product.title)}</span>${variantTitle}</div></a></div>
    <div class="flex h-16 flex-col justify-between">${cartPrice(amount: cart.lineTotal(of: line), classes: "flex justify-end space-y-2 text-right text-sm", codeClasses: "")}<div class="ml-auto flex h-9 flex-row items-center rounded-full border border-neutral-200 dark:border-neutral-700">
      <form><button type="submit" aria-label="Reduce item quantity" class={quantityButton + " ml-auto"} data-uno="minus" value={item.id}>${outlineIcon(classes: "h-4 w-4 dark:text-neutral-500", path: minusPath)}</button><p aria-live="polite" class="sr-only" role="status">${ui.text(of: status.minus)}</p></form>
      <p class="w-6 text-center"><span class="w-full text-sm">${ui.text(of: quantity)}</span></p>
      <form><button type="submit" aria-label="Increase item quantity" class={quantityButton} data-uno="plus" value={item.id}>${outlineIcon(classes: "h-4 w-4 dark:text-neutral-500", path: plusPath)}</button><p aria-live="polite" class="sr-only" role="status">${ui.text(of: status.plus)}</p></form>
    </div></div>
  </div></li>
}

/// Sonner's toaster region; the welcome toast is rendered into it.
export let toaster: Node = <section aria-label="Notifications alt+T" tabindex="-1" aria-live="polite" aria-relevant="additions text" aria-atomic="false" data-uno="toaster"></section>

/// `WelcomeToast` as Sonner renders it (`data-sonner-theme` is light because
/// the Toaster keeps Sonner's default theme). The browser fills in the
/// measured heights.
export let welcomeToast: Node = <ol dir="ltr" tabindex="-1" data-sonner-toaster="true" data-sonner-theme="light" data-y-position="bottom" data-lifted="false" data-x-position="right" style="--width: 356px; --gap: 14px; --offset-top: 24px; --offset-right: 24px; --offset-bottom: 24px; --offset-left: 24px; --mobile-offset-top: 16px; --mobile-offset-right: 16px; --mobile-offset-bottom: 16px; --mobile-offset-left: 16px;"><li tabindex="0" class="" data-sonner-toast="" data-styled="true" data-mounted="false" data-promise="false" data-swiped="false" data-removed="false" data-visible="true" data-y-position="bottom" data-x-position="right" data-index="0" data-front="true" data-swiping="false" data-dismissible="true" data-swipe-out="false" data-expanded="false" style="--index: 0; --toasts-before: 0; --z-index: 1; --offset: 0px;"><button aria-label="Close toast" data-disabled="false" data-close-button="true" class="" data-uno="close-toast"><svg xmlns="http://www.w3.org/2000/svg" width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><line x1="18" y1="6" x2="6" y2="18"></line><line x1="6" y1="6" x2="18" y2="18"></line></svg></button><div data-content="" class=""><div data-title="" class="">🛍️ Welcome to Next.js Commerce!</div><div data-description="" class="">This is a high-performance, SSR storefront powered by Shopify, Next.js, and Vercel. <a href="https://vercel.com/templates/next.js/nextjs-commerce" class="text-blue-600 hover:underline" target="_blank">Deploy your own</a>.</div></div></li></ol>

// ---------------------------------------------------------------- document

/// Everything the document head and body need besides the page itself.
export type Shell = Shell(
  stylesheet: String,
  toastStylesheet: String,
  /// The browser program's URL, `/_uno/client-<16 hex>.mjs` (validated by
  /// the server, so it is safe inside the module script's string literal).
  clientScript: String,
)

/// The complete HTML document.
/// `pageState` and `cartState` are `pkg:web/script_state` frames.
export function document(shell: Shell, head: List<Node>, nav: Node, main: List<Node>, pageState: String, cartState: String): Result<String, HtmlError> {
  let page = <html lang="en" class="geistsans_d5a4f12f-module__t0IYsq__variable">
    <head>
      <meta charset="utf-8"/>
      <meta name="viewport" content="width=device-width, initial-scale=1"/>
      ${ui.frag(children: head)}
      <script type="module">${ui.text(of: "import { start } from \"" + shell.clientScript + "\"; start(\"uno-page\", \"uno-cart\");")}</script>
    </head>
    <body class="bg-neutral-50 text-black selection:bg-teal-300 dark:bg-neutral-900 dark:text-white dark:selection:bg-pink-500 dark:selection:text-white">
      ${nav}
      <main>${ui.frag(children: main)}${toaster}</main>
      <script id="uno-page" type="application/json">${ui.text(of: pageState)}</script>
      <script id="uno-cart" type="application/json">${ui.text(of: cartState)}</script>
    </body>
  </html>
  let rendered = try ui.render(node: page)
  return Ok("<!DOCTYPE html>" + rendered)
}

/// The head: preloads, the inlined upstream stylesheet, icon, font preload,
/// Sonner's stylesheet, then the metadata.
/// Next.js preloads the (unused) Geist font on rendered pages but not on
/// its not-found UI.
export type FontPreload = | PreloadFont | NoFontPreload

export function head(shell: Shell, preloads: List<Node>, metadata: List<Node>, font: FontPreload): List<Node> {
  return list.fold(over: [
    preloads,
    // The stylesheets are trusted build assets (README "Assets"); emitting
    // them as Raw avoids rescanning ~65 KB of CSS for every response.
    [ui.raw(trustedHtml: "<style>" + shell.stylesheet + "</style>")],
    [<link rel="icon" href="/favicon.ico?favicon.c540bdda.ico" sizes="48x48" type="image/x-icon"/>],
    match font | PreloadFont => [<link rel="preload" href="/_next/static/media/Geist_Variable-s.p.70416cc0.woff2" as="font" crossorigin="" type="font/woff2"/>] | NoFontPreload => [],
    [ui.raw(trustedHtml: "<style>" + shell.toastStylesheet + "</style>")],
    metadata,
  ], from: [], with: (done: List<Node>, part: List<Node>) => list.fold(over: part, from: done, with: (inner: List<Node>, node: Node) => list.append(item: node, onto: inner)))
}

/// Next.js metadata tags.
export function title(of: String): Node {
  return <title>${ui.text(of: of)}</title>
}

export function metaName(name: String, content: String): Node {
  return <meta name={name} content={content}/>
}

export function metaProperty(property: String, content: String): Node {
  return <meta property={property} content={content}/>
}

// ---------------------------------------------------------------- helpers

/// Adjacent JSX text expressions as React renders them: one text node per
/// non-empty part, separated by `<!-- -->` comments. Separate text nodes
/// are shaped separately by the browser, so this matters for pixel parity.
function reactText(parts: List<String>): List<Node> {
  let present = list.filter(over: parts, where: (part: String) => part == "" ? Drop : Keep)
  return list.fold(over: present, from: [], with: (done: List<Node>, part: String) => done == [] ? [ui.text(of: part)] : list.append(item: ui.text(of: part), onto: list.append(item: ui.raw(trustedHtml: "<!-- -->"), onto: done)))
}

function joinComma(items: List<String>): String {
  return match items {
    [] => "",
    [first, ...rest] => list.fold(over: rest, from: first, with: (done: String, item: String) => done + ", " + item),
  }
}

function countOf<T>(items: List<T>): Int {
  return match list.length(of: items) | Ok(value) => value | Err(_) => 0
}

function valueAt<T>(values: List<T>, index: Int): Option<T> {
  if (index < 0) {
    return None
  }
  return match values {
    [] => None,
    [first, ...rest] => index == 0 ? Some(first) : valueAt(values: rest, index: minus(left: index, right: 1)),
  }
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
