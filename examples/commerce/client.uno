// The browser program: upstream's client components (cart context and modal,
// add to cart, variant selector, gallery, mobile menu, filter dropdowns,
// welcome toast) plus client-side navigation. All decisions live here; the
// host shim (browser_host.mjs) only delivers events and applies DOM effects.
import "uno:html" as ui
import { type Node } from "uno:html"
import "uno:log" as log
import "uno:list" as list
import "uno:int" as int
import "uno:codec" as codec
import "uno:json" as json
import "uno:schema" as schema
import "pkg:web/script_state" as scriptState
import { type Ordering, Less, Equal, Greater, Keep, Drop } from "uno:core"
import "web:net/http_client" as http
import { Header, type HttpClientError } from "web:net/http_client"
import "file:./urlencoded.uno" as urlencoded
import { type Pair, Pair } from "file:./urlencoded.uno"
import "file:./text.uno" as text
import { HasPrefix, NoPrefix } from "file:./text.uno"
import "file:./money.uno" as money
import { type Currency } from "file:./money.uno"
import "file:./product.uno" as product
import { type Product, type Variant } from "file:./product.uno"
import "file:./cart.uno" as cart
import { type Cart, type CartLine, type ActionResult, type Update, Plus, Minus, Delete } from "file:./cart.uno"
import "file:./views.uno" as views
import { Location, type Location, LineStatus, type LineStatus, type Pending, Idle, Busy } from "file:./views.uno"
import "file:./boot.uno" as boot
import { type PageState, ProductPage } from "file:./boot.uno"

extern "./browser_host.mjs" {
  function install<M>(initial: M, handle: (model: M, kind: String, first: String, second: String, third: String) => M): void
  function current<M>(): M
  function commit<M>(next: M): void
  function location(): String
  function pushUrl(url: String): void
  function replaceUrl(url: String): void
  function scrollToTop(): void
  function viewportHeight(): Int
  function cookie(name: String): Option<String>
  function setCookie(text: String): void
  function localeCompare(left: String, right: String): Int
  function setInner(selector: String, html: String): void
  function setOuter(selector: String, html: String): void
  function setMain(html: String): void
  function openDialog(name: String, html: String, backdrop: String, panel: String): void
  function updateDialog(name: String, html: String): void
  function closeDialog(name: String, backdrop: String, panel: String): void
  function showToast(html: String): void
  function hideToast(): void
  function stateText(id: String): Option<String>
  function swapDocument(html: String): void
  function report(message: String): void
  function background(task: AsyncResult<void, HttpClientError>, failed: (error: HttpClientError) => void): void
  function blurActive(): void
}

/// One optimistic cart change waiting for its server action.
type Change = | AddLine(variant: Variant, owner: Product) | UpdateLine(variantId: String, update: Update)
type Optimistic = Optimistic(id: Int, change: Change)

/// Which form's status region an action's message belongs to.
type Target = | AddForm | LineForm(variantId: String, update: Update)

/// Upstream's cart context and the modal's own state.
type CartState = CartState(
  /// The last cart the server answered (`None`: the visitor has no cart).
  server: Option<Cart>,
  /// Optimistic changes applied over `server` until their actions settle.
  pending: List<Optimistic>,
  nextId: Int,
  /// `quantityRef`: the last non-zero total quantity the modal saw.
  quantitySeen: Int,
  addStatus: String,
  lineStatuses: List<LineStatus>,
  checkout: Pending,
)

type PanelState =
  | PanelOpen
  | PanelClosed

type Overlays = Overlays(cart: PanelState, menu: PanelState, dropdown: Option<String>)

type Model = Model(
  boot: PageState,
  shop: CartState,
  overlays: Overlays,
  /// Sequence number of the latest navigation; older responses are dropped.
  navigation: Int,
)

let backdropEnter: String = "transition-all ease-in-out duration-300|opacity-0 backdrop-blur-none|opacity-100 backdrop-blur-[.5px]"
let backdropLeave: String = "transition-all ease-in-out duration-200|opacity-100 backdrop-blur-[.5px]|opacity-0 backdrop-blur-none"
let cartPanelEnter: String = "transition-all ease-in-out duration-300|translate-x-full|translate-x-0"
let cartPanelLeave: String = "transition-all ease-in-out duration-200|translate-x-0|translate-x-full"
let menuPanelEnter: String = "transition-all ease-in-out duration-300|translate-x-[-100%]|translate-x-0"
let menuPanelLeave: String = "transition-all ease-in-out duration-200|translate-x-0|translate-x-[-100%]"

export type BootError = BootError(message: String)

/// Entry point, called by the page's module script with the ids of the
/// page state and cart state scripts.
export function start(pageId: String, cartId: String): Result<void, BootError> {
  let state = try readPage(id: pageId)
  let server = try readCart(id: cartId)
  let initial = Model(
    boot: state,
    shop: CartState(
      server: server,
      pending: [],
      nextId: 1,
      quantitySeen: match server | Some(current) => cart.totalQuantity(of: current) | None => 0,
      addStatus: "",
      lineStatuses: [],
      checkout: Idle,
    ),
    overlays: Overlays(cart: PanelClosed, menu: PanelClosed, dropdown: None),
    navigation: 0,
  )
  install(initial, handle)
  welcome(viewport: viewportHeight())
  ensureCart(shop: initial.shop)
  return Ok(void)
}

function readPage(id: String): Result<PageState, BootError> {
  let wire = try readFrame(id: id)
  return match codec.decode(input: wire, using: boot.pageStateCodec) {
    Err(error) => {
      report(message: "commerce page state rejected at " + error.path + ": " + error.message)
      produce Err(BootError(message: error.path + ": " + error.message))
    },
    Ok(value) => Ok(value),
  }
}

function readCart(id: String): Result<Option<Cart>, BootError> {
  let wire = try readFrame(id: id)
  return match codec.decode(input: wire, using: boot.cartStateCodec) {
    Err(error) => {
      report(message: "commerce cart state rejected at " + error.path + ": " + error.message)
      produce Err(BootError(message: error.path + ": " + error.message))
    },
    Ok(value) => Ok(value),
  }
}

function readFrame(id: String): Result<String, BootError> {
  let framed = try match stateText(id: id) | Some(value) => Ok(value) | None => Err(BootError(message: "missing #" + id + " state script"))
  return match scriptState.decode(of: framed) {
    Ok(value) => Ok(value),
    Err(error) => {
      report(message: "commerce state #" + id + " frame rejected: " + error.message)
      produce Err(BootError(message: "#" + id + " frame: " + error.message))
    },
  }
}

// ---------------------------------------------------------------- model updates

function withShop(model: Model, shop: CartState): Model {
  return Model(boot: model.boot, shop: shop, overlays: model.overlays, navigation: model.navigation)
}

function withOverlays(model: Model, overlays: Overlays): Model {
  return Model(boot: model.boot, shop: model.shop, overlays: overlays, navigation: model.navigation)
}

function withNavigation(model: Model, navigation: Int): Model {
  return Model(boot: model.boot, shop: model.shop, overlays: model.overlays, navigation: navigation)
}

function withBoot(model: Model, state: PageState): Model {
  return Model(boot: state, shop: model.shop, overlays: model.overlays, navigation: model.navigation)
}

function shopWithServer(shop: CartState, server: Option<Cart>): CartState {
  return CartState(server: server, pending: shop.pending, nextId: shop.nextId, quantitySeen: shop.quantitySeen, addStatus: shop.addStatus, lineStatuses: shop.lineStatuses, checkout: shop.checkout)
}

function shopWithPending(shop: CartState, pending: List<Optimistic>, nextId: Int): CartState {
  return CartState(server: shop.server, pending: pending, nextId: nextId, quantitySeen: shop.quantitySeen, addStatus: shop.addStatus, lineStatuses: shop.lineStatuses, checkout: shop.checkout)
}

function shopWithSeen(shop: CartState, quantitySeen: Int): CartState {
  return CartState(server: shop.server, pending: shop.pending, nextId: shop.nextId, quantitySeen: quantitySeen, addStatus: shop.addStatus, lineStatuses: shop.lineStatuses, checkout: shop.checkout)
}

function shopWithStatuses(shop: CartState, addStatus: String, lineStatuses: List<LineStatus>): CartState {
  return CartState(server: shop.server, pending: shop.pending, nextId: shop.nextId, quantitySeen: shop.quantitySeen, addStatus: addStatus, lineStatuses: lineStatuses, checkout: shop.checkout)
}

function shopWithCheckout(shop: CartState, checkout: Pending): CartState {
  return CartState(server: shop.server, pending: shop.pending, nextId: shop.nextId, quantitySeen: shop.quantitySeen, addStatus: shop.addStatus, lineStatuses: shop.lineStatuses, checkout: checkout)
}

// ---------------------------------------------------------------- events

function handle(model: Model, kind: String, first: String, second: String, third: String): Model {
  return match kind {
    "click" => clicked(model: model, action: first, value: second, name: third),
    "link" => linkClicked(model: model, href: first, control: second, dropdown: third),
    // The mobile menu stays open until the navigation changes the location
    // (upstream closes it in an effect on pathname/searchParams).
    "search" => submitSearch(model: model, query: first, place: second),
    "popstate" => navigate(model: closeDropdown(model: model), url: first, entry: RestoreEntry),
    "resize" => resized(model: model, width: text.parseInteger(of: first)),
    "escape" => model.overlays.cart == PanelOpen ? closeCart(model: model) : model.overlays.menu == PanelOpen ? closeMenu(model: model) : model,
    _ => model,
  }
}

/// The mobile menu closes when the window grows wider than 768px.
function resized(model: Model, width: Option<Int>): Model {
  return match width {
    Some(value) => value > 768 && model.overlays.menu == PanelOpen ? closeMenu(model: model) : model,
    None => model,
  }
}

function clicked(model: Model, action: String, value: String, name: String): Model {
  // Upstream's dropdowns close on any click outside them.
  let base = match model.overlays.dropdown {
    Some(open) => name == "dropdown-" + open ? model : closeDropdown(model: model),
    None => model,
  }
  return match action {
    "open-cart" => openCart(model: base),
    "close-cart" | "backdrop" => base.overlays.cart == PanelOpen ? closeCart(model: base) : base.overlays.menu == PanelOpen ? closeMenu(model: base) : base,
    "open-menu" => openMenu(model: base),
    "close-menu" => closeMenu(model: base),
    "toggle-dropdown" => toggleDropdown(model: model, name: name),
    "option" => updateParams(model: base, name: name, value: value),
    "image" => updateParams(model: base, name: "image", value: value),
    "add-to-cart" => addToCart(model: base, variantId: value),
    "plus" => changeLine(model: base, variantId: value, update: Plus),
    "minus" => changeLine(model: base, variantId: value, update: Minus),
    "remove" => changeLine(model: base, variantId: value, update: Delete),
    "checkout" => checkout(model: base),
    "retry" => navigate(model: base, url: location(), entry: ReplaceEntry),
    "close-toast" => dismissToast(model: base),
    _ => base,
  }
}

/// `next/form` submission. Observed in the reference: the navbar's input
/// loses focus while the navigation to /search?q= is pending; the mobile
/// menu's input keeps it until the menu closes.
function submitSearch(model: Model, query: String, place: String): Model {
  releaseFocus(place: place)
  return navigate(model: closeDropdown(model: model), url: searchUrl(query: query), entry: PushEntry)
}

function releaseFocus(place: String): void {
  return place == "dialog" ? void : blurActive()
}

function linkClicked(model: Model, href: String, control: String, dropdown: String): Model {
  // Links in the cart, the mobile menu and dropdown panels close them first.
  let closed = control == "cart-link" && model.overlays.cart == PanelOpen ? closeCart(model: model) : closeOverlays(model: model)
  return navigate(model: dropdown == "" ? closed : closeDropdown(model: closed), url: href, entry: PushEntry)
}

function closeOverlays(model: Model): Model {
  let withoutMenu = model.overlays.menu == PanelOpen ? closeMenu(model: model) : model
  return closeDropdown(model: withoutMenu)
}

// ---------------------------------------------------------------- location

function currentLocation(fallbackPath: String): Location {
  return locationOf(url: location(), fallbackPath: fallbackPath)
}

function locationOf(url: String, fallbackPath: String): Location {
  return match text.split(of: url, separator: "?") {
    [path] => Location(pathname: path, params: []),
    [path, ...rest] => Location(pathname: path, params: urlencoded.parse(query: joinWith(items: rest, separator: "?"))),
    [] => Location(pathname: fallbackPath, params: []),
  }
}

/// `next/form` submits `q` as a GET to /search.
function searchUrl(query: String): String {
  return "/search?" + urlencoded.serialize(pairs: [Pair(name: "q", value: query)])
}

/// `router.replace("?" + params, { scroll: false })` on the product page.
function updateParams(model: Model, name: String, value: String): Model {
  let here = currentLocation(fallbackPath: "/")
  let params = urlencoded.set(pairs: here.params, name: name, value: value)
  replaceUrl(url: here.pathname + "?" + urlencoded.serialize(pairs: params))
  renderProduct(model: model, params: params)
  return model
}

function renderProduct(model: Model, params: List<Pair>): void {
  return match model.boot.page {
    ProductPage(item) => {
      setInner(selector: "[data-uno=gallery-region]", html: markup(node: views.gallery(item: item, params: params)))
      produce setInner(selector: "[data-uno=description]", html: markup(node: ui.frag(children: views.productDescription(item: item, params: params, addStatus: model.shop.addStatus))))
    },
    _ => void,
  }
}

// ---------------------------------------------------------------- navigation

type Entry = | PushEntry | ReplaceEntry | RestoreEntry

/// Client navigation: fetch the target document and swap it in. Entering a
/// /search route from another path first shows `app/search/loading.tsx`
/// inside the search layout; other navigations keep the old page on screen
/// until the new one arrives (React transitions).
function navigate(model: Model, url: String, entry: Entry): Model {
  let sequence = increment(value: model.navigation)
  let target = locationOf(url: url, fallbackPath: "/")
  let here = currentLocation(fallbackPath: "/")
  if (searchRoute(pathname: target.pathname) == InSearch && target.pathname != here.pathname) {
    showLoading(model: model, target: target)
  }
  background(
    task: loadDocument(url: url, sequence: sequence, entry: entry),
    failed: (error: HttpClientError) => report(message: "navigation to " + url + " failed: " + error.message),
  )
  return withNavigation(model: model, navigation: sequence)
}

type SearchRoute = | InSearch | Elsewhere

function searchRoute(pathname: String): SearchRoute {
  return match text.stripPrefix(of: pathname, prefix: "/search") {
    HasPrefix(rest) => rest == "" || text.stripPrefix(of: rest, prefix: "/") != NoPrefix ? InSearch : Elsewhere,
    NoPrefix => Elsewhere,
  }
}

function showLoading(model: Model, target: Location): void {
  return setMain(html: markup(node: ui.frag(children: views.searchLayout(collections: model.boot.collections, location: target, content: views.searchLoading, footerNode: ui.frag(children: [])))))
}

async function loadDocument(url: String, sequence: Int, entry: Entry): AsyncResult<void, HttpClientError> {
  let response = try await http.fetch(input: http.get(url: url, headers: [Header(name: "accept", value: "text/html")]))
  let model: Model = current()
  if (model.navigation != sequence) {
    return Ok(void)
  }
  swapDocument(html: response.body)
  let landed = samePath(url: response.url, fallback: url)
  match entry {
    PushEntry => {
      pushUrl(url: landed)
      produce scrollToTop()
    },
    ReplaceEntry => replaceUrl(url: landed),
    RestoreEntry => void,
  }
  // The new document carries its page state and the server cart as of this
  // request; pending optimistic changes stay applied on top of it.
  let next = match readPage(id: "uno-page") {
    Err(error) => {
      report(message: "navigation to " + url + ": " + error.message)
      produce model
    },
    Ok(state) => {
      let server = match readCart(id: "uno-cart") | Ok(value) => value | Err(_) => model.shop.server
      produce withOverlays(model: withShop(model: withBoot(model: model, state: state), shop: shopWithStatuses(shop: shopWithServer(shop: model.shop, server: server), addStatus: "", lineStatuses: model.shop.lineStatuses)), overlays: Overlays(cart: model.overlays.cart, menu: model.overlays.menu, dropdown: None))
    },
  }
  let landedModel = next.overlays.menu == PanelOpen ? closeMenu(model: next) : next
  commit(next: landedModel)
  renderBadge(shop: landedModel.shop, currencyCode: landedModel.boot.currencyCode)
  return Ok(void)
}

/// The path and query of a same-origin response URL.
function samePath(url: String, fallback: String): String {
  return match text.split(of: url, separator: "/") {
    [scheme, "", _, ...rest] => match text.stripPrefix(of: scheme, prefix: "http") | HasPrefix(_) => "/" + joinWith(items: rest, separator: "/") | NoPrefix => fallback,
    _ => fallback,
  }
}

// ---------------------------------------------------------------- overlays

function openMenu(model: Model): Model {
  let here = currentLocation(fallbackPath: "/")
  let query = match urlencoded.firstValue(pairs: here.params, name: "q") | Some(value) => value | None => ""
  openDialog(name: "menu", html: markup(node: views.dialog(name: "menu", panelClasses: views.menuPanelClasses, panel: views.mobileMenu(menu: model.boot.headerMenu, query: query))), backdrop: backdropEnter, panel: menuPanelEnter)
  return withOverlays(model: model, overlays: Overlays(cart: model.overlays.cart, menu: PanelOpen, dropdown: model.overlays.dropdown))
}

function closeMenu(model: Model): Model {
  closeDialog(name: "menu", backdrop: backdropLeave, panel: menuPanelLeave)
  return withOverlays(model: model, overlays: Overlays(cart: model.overlays.cart, menu: PanelClosed, dropdown: model.overlays.dropdown))
}

function toggleDropdown(model: Model, name: String): Model {
  let kind = match text.stripPrefix(of: name, prefix: "dropdown-") | HasPrefix(rest) => rest | NoPrefix => name
  return match model.overlays.dropdown {
    Some(open) => open == kind ? closeDropdown(model: model) : renderDropdown(model: closeDropdown(model: model), kind: kind, panelState: PanelOpen),
    None => renderDropdown(model: model, kind: kind, panelState: PanelOpen),
  }
}

function closeDropdown(model: Model): Model {
  return match model.overlays.dropdown {
    None => model,
    Some(kind) => renderDropdown(model: model, kind: kind, panelState: PanelClosed),
  }
}

function renderDropdown(model: Model, kind: String, panelState: PanelState): Model {
  let here = currentLocation(fallbackPath: "/")
  let isCollections = kind == "collections"
  let title = isCollections ? views.activeCollection(collections: model.boot.collections, location: here) : views.activeSort(location: here)
  let items = isCollections ? views.collectionItems(collections: model.boot.collections, location: here) : views.sortItems(location: here)
  let panel = panelState == PanelOpen ? views.dropdownPanel(items: items) : ui.frag(children: [])
  setOuter(selector: "[data-uno=dropdown-" + kind + "]", html: markup(node: views.dropdown(kind: kind, activeTitle: title, panel: panel)))
  return withOverlays(model: model, overlays: Overlays(cart: model.overlays.cart, menu: model.overlays.menu, dropdown: panelState == PanelOpen ? Some(kind) : None))
}

// ---------------------------------------------------------------- toast

/// `WelcomeToast`: once per visitor, only on viewports at least 650px tall.
function welcome(viewport: Int): void {
  return viewport < 650 ? void : match cookie(name: "welcome-toast") {
    Some("2") => void,
    _ => showToast(html: markup(node: views.welcomeToast)),
  }
}

function dismissToast(model: Model): Model {
  setCookie(text: "welcome-toast=2; max-age=31536000; path=/")
  hideToast()
  return model
}

// ---------------------------------------------------------------- cart

/// The cart the visitor sees: the server cart with the pending optimistic
/// changes applied (upstream `useOptimistic`).
function displayed(shop: CartState, currencyCode: String): Cart {
  let base = match shop.server | Some(current) => current | None => cart.empty(currency: currency(code: currencyCode))
  return list.fold(over: shop.pending, from: base, with: (state: Cart, item: Optimistic) => match item.change {
    AddLine(variant, owner) => cart.optimisticAdd(cart: state, variant: variant, owner: owner),
    UpdateLine(variantId, update) => cart.optimisticUpdate(cart: state, variantId: variantId, update: update),
  })
}

/// The server refuses to start with a currency this module does not know.
function currency(code: String): Currency {
  return match money.currencyFromCode(code: code) | Ok(value) => value | Err(_) => money.defaultCurrency
}

/// Re-render everything that shows the cart, then open the modal when the
/// total quantity changed to a new non-zero value (upstream's effect).
function refreshCart(model: Model): Model {
  renderBadge(shop: model.shop, currencyCode: model.boot.currencyCode)
  let quantity = cart.totalQuantity(of: displayed(shop: model.shop, currencyCode: model.boot.currencyCode))
  let changed = quantity > 0 && quantity != model.shop.quantitySeen
  let next = changed ? withShop(model: model, shop: shopWithSeen(shop: model.shop, quantitySeen: quantity)) : model
  if (changed && next.overlays.cart == PanelClosed) {
    return openCart(model: next)
  }
  renderCartPanel(model: next)
  return next
}

function renderBadge(shop: CartState, currencyCode: String): void {
  return setInner(selector: "[data-uno=open-cart]", html: markup(node: views.openCart(quantity: cart.totalQuantity(of: displayed(shop: shop, currencyCode: currencyCode)))))
}

function cartPanelHtml(model: Model): String {
  let shown = displayed(shop: model.shop, currencyCode: model.boot.currencyCode)
  let sorted = list.sort(over: shown.lines, by: (left: CartLine, right: CartLine) => ordering(value: localeCompare(left: left.merchandise.product.title, right: right.merchandise.product.title)))
  return markup(node: ui.frag(children: views.cartPanel(current: shown, lines: sorted, statuses: model.shop.lineStatuses, checkout: model.shop.checkout)))
}

function renderCartPanel(model: Model): void {
  return model.overlays.cart == PanelOpen ? updateDialog(name: "cart", html: cartPanelHtml(model: model)) : void
}

function openCart(model: Model): Model {
  let next = withOverlays(model: model, overlays: Overlays(cart: PanelOpen, menu: model.overlays.menu, dropdown: model.overlays.dropdown))
  openDialog(name: "cart", html: markup(node: views.dialog(name: "cart", panelClasses: views.cartPanelClasses, panel: [ui.raw(trustedHtml: cartPanelHtml(model: next))])), backdrop: backdropEnter, panel: cartPanelEnter)
  return next
}

function closeCart(model: Model): Model {
  closeDialog(name: "cart", backdrop: backdropLeave, panel: cartPanelLeave)
  return withOverlays(model: model, overlays: Overlays(cart: PanelClosed, menu: model.overlays.menu, dropdown: model.overlays.dropdown))
}

/// Upstream's modal creates a cart (and its cookie) after hydration whenever
/// it finds none.
function ensureCart(shop: CartState): void {
  return match shop.server {
    Some(_) => void,
    None => background(
      task: createCart(reason: "the visitor has no cart"),
      failed: (error: HttpClientError) => report(message: "creating a cart failed: " + error.message),
    ),
  }
}

async function createCart(reason: String): AsyncResult<void, HttpClientError> {
  let response = try await http.fetch(input: http.post(url: "/api/cart", headers: [], body: ""))
  let model: Model = current()
  let next = match decodeResult(body: response.body, context: "create cart (" + reason + ")") {
    Some(result) => withShop(model: model, shop: shopWithServer(shop: model.shop, server: result.cart)),
    None => model,
  }
  commit(next: refreshCart(model: next))
  return Ok(void)
}

function addToCart(model: Model, variantId: String): Model {
  return match model.boot.page {
    ProductPage(item) => match list.head(of: list.filter(over: product.variantList(of: item), where: (variant: Variant) => variant.id == variantId ? Keep : Drop)) {
      None => model,
      Some(variant) => {
        let id = model.shop.nextId
        let pending = list.append(item: Optimistic(id: id, change: AddLine(variant: variant, owner: item)), onto: model.shop.pending)
        let next = withShop(model: model, shop: shopWithPending(shop: model.shop, pending: pending, nextId: increment(value: id)))
        startAction(path: "/api/cart/add", body: "{\"merchandiseId\":" + jsonString(value: variantId) + "}", optimistic: id, target: AddForm)
        produce refreshCart(model: next)
      },
    },
    _ => model,
  }
}

/// `EditItemQuantityButton` / `DeleteItemButton`: the target quantity comes
/// from the quantity shown when the button was rendered.
function changeLine(model: Model, variantId: String, update: Update): Model {
  return match cart.lineFor(cart: displayed(shop: model.shop, currencyCode: model.boot.currencyCode), variantId: variantId) {
    None => model,
    Some(line) => {
      let id = model.shop.nextId
      let pending = list.append(item: Optimistic(id: id, change: UpdateLine(variantId: variantId, update: update)), onto: model.shop.pending)
      let next = withShop(model: model, shop: shopWithPending(shop: model.shop, pending: pending, nextId: increment(value: id)))
      let request = actionRequest(variantId: variantId, update: update, quantity: line.quantity)
      startAction(path: request.path, body: request.body, optimistic: id, target: LineForm(variantId: variantId, update: update))
      produce refreshCart(model: next)
    },
  }
}

type ActionRequest = ActionRequest(path: String, body: String)

function actionRequest(variantId: String, update: Update, quantity: Int): ActionRequest {
  let id = jsonString(value: variantId)
  return match update {
    Delete => ActionRequest(path: "/api/cart/remove", body: "{\"merchandiseId\":" + id + "}"),
    Plus => ActionRequest(path: "/api/cart/update", body: "{\"merchandiseId\":" + id + ",\"quantity\":" + int.toString(of: increment(value: quantity)) + "}"),
    Minus => ActionRequest(path: "/api/cart/update", body: "{\"merchandiseId\":" + id + ",\"quantity\":" + int.toString(of: match quantity - 1 | Ok(value) => value | Err(_) => 0) + "}"),
  }
}

function startAction(path: String, body: String, optimistic: Int, target: Target): void {
  return background(
    task: runAction(path: path, body: body, optimistic: optimistic, target: target),
    failed: (error: HttpClientError) => report(message: "cart action " + path + " failed: " + error.message),
  )
}

async function runAction(path: String, body: String, optimistic: Int, target: Target): AsyncResult<void, HttpClientError> {
  let response = await http.fetch(input: http.post(url: path, headers: [Header(name: "content-type", value: "application/json")], body: body))
  let model: Model = current()
  let remaining = list.filter(over: model.shop.pending, where: (item: Optimistic) => item.id == optimistic ? Drop : Keep)
  let settled = withShop(model: model, shop: shopWithPending(shop: model.shop, pending: remaining, nextId: model.shop.nextId))
  let next = match response {
    Err(error) => {
      report(message: "cart action " + path + " failed: " + error.message)
      produce settled
    },
    Ok(answer) => match decodeResult(body: answer.body, context: path) {
      None => settled,
      Some(result) => withStatus(model: withShop(model: settled, shop: shopWithServer(shop: settled.shop, server: result.cart)), target: target, message: match result.message | Some(message) => message | None => ""),
    },
  }
  let refreshed = refreshCart(model: next)
  commit(next: refreshed)
  renderAddStatus(model: refreshed, target: target)
  ensureCart(shop: refreshed.shop)
  return Ok(void)
}

function withStatus(model: Model, target: Target, message: String): Model {
  return match target {
    AddForm => withShop(model: model, shop: shopWithStatuses(shop: model.shop, addStatus: message, lineStatuses: model.shop.lineStatuses)),
    LineForm(variantId, update) => withShop(model: model, shop: shopWithStatuses(
      shop: model.shop,
      addStatus: model.shop.addStatus,
      lineStatuses: list.append(item: lineStatus(previous: model.shop.lineStatuses, variantId: variantId, update: update, message: message), onto: list.filter(over: model.shop.lineStatuses, where: (status: LineStatus) => status.variantId == variantId ? Drop : Keep)),
    )),
  }
}

function lineStatus(previous: List<LineStatus>, variantId: String, update: Update, message: String): LineStatus {
  let base = match list.head(of: list.filter(over: previous, where: (status: LineStatus) => status.variantId == variantId ? Keep : Drop)) | Some(found) => found | None => LineStatus(variantId: variantId, remove: "", minus: "", plus: "")
  return match update {
    Delete => LineStatus(variantId: variantId, remove: message, minus: base.minus, plus: base.plus),
    Minus => LineStatus(variantId: variantId, remove: base.remove, minus: message, plus: base.plus),
    Plus => LineStatus(variantId: variantId, remove: base.remove, minus: base.minus, plus: message),
  }
}

function renderAddStatus(model: Model, target: Target): void {
  return match target {
    AddForm => match model.boot.page {
      ProductPage(_) => setInner(selector: "[data-uno=add-form] > p[role=status]", html: markup(node: ui.text(of: model.shop.addStatus))),
      _ => void,
    },
    LineForm(_, _) => void,
  }
}

function decodeResult(body: String, context: String): Option<ActionResult> {
  return match codec.decode(input: body, using: cart.actionResultCodec) {
    Ok(value) => Some(value),
    Err(error) => {
      report(message: "cart response for " + context + " rejected at " + error.path + ": " + error.message)
      produce None
    },
  }
}

/// `redirectToCheckout`: the button shows its pending dots until the
/// redirect's client navigation to /checkout starts.
function checkout(model: Model): Model {
  let next = withShop(model: model, shop: shopWithCheckout(shop: model.shop, checkout: Busy))
  renderCartPanel(model: next)
  background(
    task: submitCheckout(from: location()),
    failed: (error: HttpClientError) => stopCheckout(message: "checkout failed: " + error.message),
  )
  return next
}

/// The visitor stays on this page: report why and make the button usable again.
function stopCheckout(message: String): void {
  report(message)
  let model: Model = current()
  let next = withShop(model: model, shop: shopWithCheckout(shop: model.shop, checkout: Idle))
  commit(next: next)
  return renderCartPanel(model: next)
}

async function submitCheckout(from: String): AsyncResult<void, HttpClientError> {
  let response = try await http.fetch(input: http.post(url: "/api/cart/checkout", headers: [], body: ""))
  if (http.status(response: response) != 200) {
    stopCheckout(message: "checkout from " + from + " failed with HTTP " + int.toString(of: http.status(response: response)))
    return Ok(void)
  }
  let model: Model = current()
  let settled = withShop(model: model, shop: shopWithCheckout(shop: model.shop, checkout: Idle))
  commit(next: navigate(model: closeCart(model: settled), url: "/checkout", entry: PushEntry))
  return Ok(void)
}

// ---------------------------------------------------------------- helpers

function ordering(value: Int): Ordering {
  return value < 0 ? Less : value > 0 ? Greater : Equal
}

/// Every node here is built from literal tag and attribute names. If one is
/// refused anyway, its region is left empty and the console says why.
function markup(node: Node): String {
  return match ui.render(node: node) {
    Ok(html) => html,
    Err(error) => {
      log.error(message: "commerce markup: " + error.message)
      produce ""
    },
  }
}

/// A JSON string literal (request bodies carry variant ids). The empty id names
/// no variant.
function jsonString(value: String): String {
  return match codec.encode(value: value, using: json.codec(using: schema.string)) | Ok(encoded) => encoded | Err(_) => "\"\""
}

function joinWith(items: List<String>, separator: String): String {
  return match items {
    [] => "",
    [first, ...rest] => list.fold(over: rest, from: first, with: (done: String, item: String) => done + separator + item),
  }
}

function increment(value: Int): Int {
  return match value + 1 | Ok(next) => next | Err(_) => value
}
