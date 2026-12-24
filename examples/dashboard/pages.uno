import "pkg:web/script_state" as scriptState
import "uno:html" as html
import { type Node, Prop } from "uno:html"
import "uno:list" as list
import "uno:int" as int
import "uno:string" as string
import "uno:form" as form
import "uno:codec" as codec
import "file:./contracts.uno" as contract
import { type Page, LoginScreen, LandingScreen, OverviewScreen, InvoicesScreen, CustomersScreen, CreateScreen, EditScreen, type Boot, type Overview, type Revenue, type Invoice, type Invoices, type Customer } from "file:./contracts.uno"
import { type EncodeError } from "uno:core"

function node(tag: String, children: List<Node>): Node { return html.el(tag: tag, props: [], children: children) }
function text(value: String): Node { return html.text(of: value) }
function link(url: String, label: String): Node { return html.el(tag: "a", props: [Prop(name: "href", value: url)], children: [text(value: label)]) }
function input(name: String, kind: String, value: String): Node {
  return html.el(tag: "input", props: [Prop(name: "name", value: name),Prop(name: "type", value: kind),Prop(name: "value", value: value),Prop(name: "required", value: "")],children: [])
}
function button(label: String): Node { return html.el(tag: "button",props: [Prop(name: "type",value: "submit")],children: [text(value: label)]) }
function cell(value: String): Node { return node(tag: "td",children: [text(value: value)]) }
function shell(title: String, content: List<Node>): String {
  return html.render(node: node(tag: "div",children: [
    html.el(tag: "aside", props: [Prop(name: "class",value: "sidebar")],children: [
      node(tag: "h1",children: [text(value: "◉ Acme")]),
      node(tag: "nav",children: [link(url: "/dashboard",label: "Home"),link(url: "/dashboard/invoices?query=&page=1",label: "Invoices"),link(url: "/dashboard/customers?query=",label: "Customers")]),
      html.el(tag: "form",props: [Prop(name: "id",value: "logout"),Prop(name: "data-action",value: "logout")],children: [button(label: "Sign out")]),
    ]),
    html.el(tag: "main",props: [Prop(name: "class",value: "content")],children: list.prepend(item: node(tag: "h2",children: [text(value: title)]),onto: content)),
  ]))
}
function login(message: String): String {
  return html.render(node: html.el(tag: "main",props: [Prop(name: "class",value: "login")],children: [
    node(tag: "h1",children: [text(value: "◉ Acme")]),node(tag: "h2",children: [text(value: "Please log in to continue.")]),
    node(tag: "p",children: [text(value: message)]),
    html.el(tag: "form",props: [Prop(name: "id",value: "login"),Prop(name: "data-action",value: "login")],children: [
      node(tag: "label",children: [text(value: "Email"),input(name: "email",kind: "email",value: "")]),
      node(tag: "label",children: [text(value: "Password"),input(name: "password",kind: "password",value: "")]),button(label: "Log in →"),
    ]),
  ]))
}
function landing(unit: void): String {
  unit
  return html.render(node: node(tag: "main",children: [node(tag: "h1",children: [text(value: "◉ Acme")]),node(tag: "h2",children: [text(value: "Welcome to Acme.")]),node(tag: "p",children: [text(value: "The fullstack Uno port of the Next.js Learn dashboard.")]),link(url: "/login",label: "Log in →")]))
}
function card(label: String, value: String): Node {
  return html.el(tag: "article",props: [Prop(name: "class",value: "card")],children: [node(tag: "h3",children: [text(value: label)]),node(tag: "strong",children: [text(value: value)])])
}
function overview(data: Overview): String {
  return shell(title: "Dashboard",content: [
    html.el(tag: "section",props: [Prop(name: "class",value: "cards")],children: [card(label: "Collected",value: contract.currency(cents: data.paid)),card(label: "Pending",value: contract.currency(cents: data.pending)),card(label: "Total invoices",value: int.toString(of: data.invoices)),card(label: "Total customers",value: int.toString(of: data.customers))]),
    node(tag: "h3",children: [text(value: "Recent revenue")]),
    html.el(tag: "div",props: [Prop(name: "class",value: "revenue")],children: list.map(over: data.revenue,transform: (item: Revenue) => html.el(tag: "div",props: [Prop(name: "class",value: "revenue-bar")],children: [
      html.el(tag: "div",props: [Prop(name: "class",value: "bar"),Prop(name: "style",value: "height:" + int.toString(of: match item.revenue / 2000 | Ok(value) => value | Err(_) => panic("revenue division invariant")) + "px")],children: []),
      node(tag: "span",children: [text(value: item.month)]),node(tag: "small",children: [text(value: contract.currency(cents: item.revenue))]),
    ]))),
    node(tag: "h3",children: [text(value: "Latest invoices")]),table(items: data.latest,actions: ReadOnly),
  ])
}
type RowActions =
  | Editable
  | ReadOnly

function table(items: List<Invoice>, actions: RowActions): Node {
  return node(tag: "table",children: [node(tag: "thead",children: [node(tag: "tr",children: list.map(over: ["Customer","Email","Amount","Date","Status",""],transform: (value: String) => node(tag: "th",children: [text(value: value)])))]),
    node(tag: "tbody",children: list.map(over: items,transform: (item: Invoice) => node(tag: "tr",children: [
      node(tag: "td",children: [html.el(tag: "img",props: [Prop(name: "src",value: item.image),Prop(name: "alt",value: ""),Prop(name: "width",value: "32"),Prop(name: "height",value: "32")],children: []),text(value: item.name)]),
      cell(value: item.email),cell(value: contract.currency(cents: item.amount)),cell(value: item.date),
      html.el(tag: "td",props: [Prop(name: "class",value: contract.statusText(value: item.status))],children: [text(value: contract.statusText(value: item.status))]),
      node(tag: "td",children: actions == Editable ? [link(url: "/dashboard/invoices/edit?id=" + form.encodeComponent(s: item.id),label: "Edit"),
        html.el(tag: "form",props: [Prop(name: "id",value: "delete-" + item.id),Prop(name: "data-action",value: "delete"),Prop(name: "data-payload",value: item.id)],children: [button(label: "Delete")])] : []),
    ]))),
  ])
}
function search(query: String, destination: String): Node {
  return html.el(tag: "form",props: [Prop(name: "id",value: "search"),Prop(name: "data-action",value: "search"),Prop(name: "data-payload",value: destination)],children: [
    html.el(tag: "input",props: [Prop(name: "name",value: "query"),Prop(name: "type",value: "search"),Prop(name: "placeholder",value: "Search..."),Prop(name: "value",value: query)],children: []),button(label: "Search"),
  ])
}
function invoices(data: Invoices, query: String, page: Int): String {
  let pages = match (match data.total + 5 | Ok(value) => value | Err(_) => panic("invoice count overflow")) / 6 | Ok(value) => value | Err(_) => panic("pagination division invariant")
  let prev = match page - 1 | Ok(value) => value | Err(_) => panic("pagination underflow")
  let next = match page + 1 | Ok(value) => value | Err(_) => panic("pagination overflow")
  return shell(title: "Invoices",content: [search(query: query,destination: "/dashboard/invoices"),link(url: "/dashboard/invoices/create",label: "Create invoice +"),table(items: data.items,actions: Editable),
    node(tag: "nav",children: [
      (page > 1) ? link(url: "/dashboard/invoices?query=" + form.encodeComponent(s: query) + "&page=" + int.toString(of: prev),label: "← Previous") : text(value: ""),
      text(value: "Page " + int.toString(of: page) + " / " + int.toString(of: pages)),
      (page < pages) ? link(url: "/dashboard/invoices?query=" + form.encodeComponent(s: query) + "&page=" + int.toString(of: next),label: "Next →") : text(value: ""),
    ]),
  ])
}
function customers(data: List<Customer>, query: String): String {
  return shell(title: "Customers",content: [search(query: query,destination: "/dashboard/customers"),node(tag: "p",children: [text(value: "Showing up to 100 matching customers.")]),
    node(tag: "table",children: [node(tag: "thead",children: [node(tag: "tr",children: list.map(over: ["Name","Email","Invoices","Pending","Paid"],transform: (v: String) => node(tag: "th",children: [text(value: v)])))]),
      node(tag: "tbody",children: list.map(over: data,transform: (c: Customer) => node(tag: "tr",children: [cell(value: c.name),cell(value: c.email),cell(value: int.toString(of: c.invoices)),cell(value: contract.currency(cents: c.pending)),cell(value: contract.currency(cents: c.paid))]))),
    ]),
  ])
}
function invoiceForm(customers: List<Customer>, editing: Option<Invoice>): String {
  let customerId = match editing | None => "" | Some(value) => value.customerId
  let amount = match editing | None => "" | Some(value) => string.slice(of: contract.currency(cents: value.amount),from: 1,to: string.length(of: contract.currency(cents: value.amount)))
  let status = match editing | None => "pending" | Some(value) => contract.statusText(value: value.status)
  let action = match editing | None => "create" | Some(_) => "edit"
  let id = match editing | None => "" | Some(value) => value.id
  return shell(title: (action == "edit") ? "Edit invoice" : "Create invoice",content: [
    html.el(tag: "form",props: [Prop(name: "id",value: "invoice"),Prop(name: "data-action",value: action),Prop(name: "data-payload",value: id)],children: [
      node(tag: "label",children: [text(value: "Choose customer"),html.el(tag: "select",props: [Prop(name: "name",value: "customerId"),Prop(name: "required",value: "")],children: list.prepend(item: html.el(tag: "option",props: [Prop(name: "value",value: "")],children: [text(value: "Select a customer")]),onto: list.map(over: customers,transform: (c: Customer) => html.el(tag: "option",props: list.prepend(item: Prop(name: "value",value: c.id),onto: (c.id == customerId) ? [Prop(name: "selected",value: "")] : []),children: [text(value: c.name)]))))]),
      node(tag: "label",children: [text(value: "Amount (USD)"),html.el(tag: "input",props: [Prop(name: "name",value: "amount"),Prop(name: "type",value: "number"),Prop(name: "min",value: "0.01"),Prop(name: "step",value: "0.01"),Prop(name: "required",value: ""),Prop(name: "value",value: amount)],children: [])]),
      node(tag: "label",children: [text(value: "Status"),html.el(tag: "select",props: [Prop(name: "name",value: "status")],children: list.map(over: ["pending","paid"],transform: (value: String) => html.el(tag: "option",props: list.prepend(item: Prop(name: "value",value: value),onto: (value == status) ? [Prop(name: "selected",value: "")] : []),children: [text(value: value)])))]),
      button(label: (action == "edit") ? "Save invoice" : "Create invoice"),link(url: "/dashboard/invoices?query=&page=1",label: "Cancel"),
    ]),
  ])
}
export function document(model: Boot): Result<String, EncodeError> {
  let wire = try codec.encode(value: model,using: contract.bootCodec)
  let encoded = try scriptState.encode(of: wire)
  // The shared state frame preserves arbitrary codec text through HTML parsing.
  let page = html.el(tag: "html",props: [Prop(name: "lang",value: "en")],children: [
    node(tag: "head",children: [html.el(tag: "meta",props: [Prop(name: "charset",value: "utf-8")],children: []),html.el(tag: "meta",props: [Prop(name: "name",value: "viewport"),Prop(name: "content",value: "width=device-width,initial-scale=1")],children: []),node(tag: "title",children: [text(value: "Acme Dashboard · Uno")]),html.el(tag: "link",props: [Prop(name: "rel",value: "stylesheet"),Prop(name: "href",value: "/assets/style.css")],children: [])]),
    node(tag: "body",children: [
      html.el(tag: "div",props: [Prop(name: "id",value: "app")],children: [view(page: model.page)]),
      html.el(tag: "script",props: [Prop(name: "id",value: "uno-state"),Prop(name: "type",value: "application/uno-state")],children: [text(value: encoded)]),
      html.el(tag: "script",props: [Prop(name: "type",value: "module")],children: [text(value: "import {boot} from '/dist/client.mjs'; boot('#app');")]),
    ]),
  ])
  return Ok("<!DOCTYPE html>\n" + html.render(node: page))
}

export function view(page: Page): Node {
  return html.raw(trustedHtml: render(page: page))
}
function render(page: Page): String {
  return match page {
    LoginScreen => login(message: ""), LandingScreen => landing(unit: void),
    OverviewScreen(data) => overview(data: data), InvoicesScreen(data, query, page) => invoices(data: data, query: query, page: page),
    CustomersScreen(data, query) => customers(data: data, query: query), CreateScreen(customers) => invoiceForm(customers: customers, editing: None),
    EditScreen(customers, invoice) => invoiceForm(customers: customers, editing: Some(invoice)),
  }
}
