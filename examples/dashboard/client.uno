import "file:../../packages/web/browser/ui.uno" as ui
import { type VNode, type UiEvent, Submit, Click, Input, KeyDown, Prop } from "file:../../packages/web/browser/ui.uno"
import "file:../../packages/web/browser/reactive.uno" as reactive
import { type Store } from "file:../../packages/web/browser/reactive.uno"
import "file:../../packages/web/browser/app.uno" as app
import "web:net/http_client" as http
import { type Method, Get, Post, Put, Delete, Header } from "web:net/http_client"
import "file:../../packages/web/browser/forms.uno" as forms
import "file:../../packages/web/browser/html.uno" as portable
import "uno:codec" as codec
import "uno:form" as form
import "uno:log" as log
import "file:./contracts.uno" as contract
import { type Boot, type Login, Login, type ApiError, ApiError } from "file:./contracts.uno"
import "file:./pages.uno" as pages

type Model = Model(boot: Boot, notice: String)
function view(model: Store<Model>): VNode {
  let state = reactive.snapshot(of: model)
  let notice = reactive.select(from: model,project: (value: Model) => value.notice)
  return ui.frag(children: [portable.node(of: pages.view(page: state.boot.page)),
    ui.el(tag: "p",props: [Prop(name: "class",value: "notice"),Prop(name: "role",value: "alert")],children: [ui.signalText(of: notice,render: (value: String) => value)]),
  ])
}
function show(model: Store<Model>,error: ApiError): void {
  log.error(message: "dashboard form " + error.field + ": " + error.message)
  let state = reactive.snapshot(of: model)
  reactive.replace(in: model,value: Model(boot: state.boot,notice: error.field + ": " + error.message))
  return void
}
async function send(model: Store<Model>,method: Method,path: String,body: String): AsyncResult<void,ApiError> {
  let state = reactive.snapshot(of: model)
  let request = try match http.request(method: method,url: state.boot.origin + path,headers: [Header(name: "content-type",value: "application/json"),Header(name: "x-csrf-token",value: state.boot.csrf)],body: body) {
    Err(error) => Err(ApiError(field: "request",message: error.message)), Ok(value) => Ok(value),
  }
  let response = try match await http.fetch(input: request) {
    Err(error) => Err(ApiError(field: "network",message: error.message)), Ok(value) => Ok(value),
  }
  if (!http.toBool(of: response)) {
    return match codec.decode(input: response.body,using: contract.errorCodec) {
      Ok(error) => Err(error), Err(error) => Err(ApiError(field: "response",message: "Invalid server error at " + error.path + ": " + error.message)),
    }
  }
  let _ = try match codec.decode(input: response.body,using: contract.identityCodec) {
    Err(error) => Err(ApiError(field: "response",message: error.message)), Ok(value) => Ok(value),
  }
  forms.navigate(url: (path == "/api/logout") ? "/login" : (path == "/api/login") ? "/dashboard" : "/dashboard/invoices?query=&page=1")
  return Ok(void)
}
async function submit(model: Store<Model>,action: String,payload: String): AsyncResult<void,ApiError> {
  let formId = (action == "create" || action == "edit") ? "invoice" : (action == "delete") ? "delete-" + payload : action
  let encoded = try match forms.read(formId: formId) | Err(error) => Err(ApiError(field: "form",message: error.message)) | Ok(value) => Ok(value)
  return match action {
    "create" | "edit" => {
      let input = try match contract.invoiceForm(encoded: encoded) | Err(error) => Err(ApiError(field: error.path,message: error.message)) | Ok(value) => Ok(value)
      let body = try match codec.encode(value: input,using: contract.invoiceInputCodec) | Err(error) => Err(ApiError(field: error.path,message: error.message)) | Ok(value) => Ok(value)
      produce await send(model: model,method: (action == "create") ? Post : Put,path: (action == "create") ? "/api/invoices" : "/api/invoice?id=" + form.encodeComponent(s: payload),body: body)
    },
    "delete" => await send(model: model,method: Delete,path: "/api/invoice?id=" + form.encodeComponent(s: payload),body: ""),
    "logout" => await send(model: model,method: Post,path: "/api/logout",body: "{}"),
    "login" => {
      let fields = try match contract.fields(encoded: encoded) | Err(error) => Err(ApiError(field: error.path,message: error.message)) | Ok(value) => Ok(value)
      let email = try match contract.field(values: fields,name: "email") | Err(error) => Err(ApiError(field: error.path,message: error.message)) | Ok(value) => Ok(value)
      let password = try match contract.field(values: fields,name: "password") | Err(error) => Err(ApiError(field: error.path,message: error.message)) | Ok(value) => Ok(value)
      let body = try match codec.encode(value: Login(email: email,password: password),using: contract.loginCodec) | Err(error) => Err(ApiError(field: error.path,message: error.message)) | Ok(value) => Ok(value)
      produce await send(model: model,method: Post,path: "/api/login",body: body)
    },
    "search" => {
      let values = try match contract.fields(encoded: encoded) | Err(error) => Err(ApiError(field: error.path,message: error.message)) | Ok(value) => Ok(value)
      let query = try match contract.field(values: values,name: "query") | Err(error) => Err(ApiError(field: error.path,message: error.message)) | Ok(value) => Ok(value)
      forms.navigate(url: payload + "?query=" + form.encodeComponent(s: query) + ((payload == "/dashboard/invoices") ? "&page=1" : ""))
      produce Ok(void)
    },
    _ => Err(ApiError(field: "action",message: "Unknown form action: " + action)),
  }
}
async function handle(model: Store<Model>,event: UiEvent): AsyncResult<void,ApiError> {
  return match event {
    Submit(action,payload,_) => {
      let result = await submit(model: model,action: action,payload: payload)
      produce match result | Ok(_) => Ok(void) | Err(error) => { show(model: model,error: error)
 produce Ok(void) }
    },
    Click(_,_) | Input(_,_,_) | KeyDown(_,_,_,_,_,_,_) => Ok(void),
  }
}
export function boot(root: String): void {
  // Validate real SSR domain state before mounting or attaching handlers.
  let restored = match app.restoreState(stateElementId: app.stateElementId,using: contract.bootCodec) {
    Err(error) => panic("dashboard state at " + error.path + ": " + error.message), Ok(value) => value,
  }
  let model = reactive.store(initial: Model(boot: restored,notice: ""))
  ui.startManagedFineGrained(root: root,state: model,view: view,handle: (event: UiEvent) => handle(model: model,event: event))
  return void
}
