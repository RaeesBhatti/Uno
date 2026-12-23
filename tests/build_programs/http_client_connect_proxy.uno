// End-to-end fixture target for explicit HTTP CONNECT proxy behavior. The
// test harness supplies a trusted local TLS origin and CONNECT proxy on these
// ports, then asserts the proxy received all identity headers.

import "uno:bytes"
import "posix:net/http_client" as client
import {
  type =Task,
  type ClientRequest,
  type HttpClientError,
  HttpClientError,
  HttpGet,
  ClientResponse,
  RequestStarted,
  RequestStartFailed,
  RequestPending,
  RequestCompleted,
  RequestFailed,
  RequestCancelled,
  RequestCancelFailed,
} from "posix:net/http_client"
import "posix:net" as net
import {
  type =Reactor,
  type WaitTimeout,
  Ready,
  WaitTimedOut,
  ReactorWaitFailed,
} from "posix:net"

export function main(): Int {
  return match fixtureRequest(unused: 0) {
    Err(_) => 1,
    Ok(request) => startFixture(request: request),
  }
}

function fixtureRequest(unused: Int): Result<ClientRequest, HttpClientError> {
  if (unused != 0) {
    return Err(HttpClientError(message: "fixture sentinel must be zero"))
  }
  let authorization = try client.header(
    name: "authorization",
    value: "Bearer worker-secret",
  )
  let account = try client.header(
    name: "x-kamui-account-id",
    value: "account-connect-proxy",
  )
  let station = try client.header(
    name: "x-kamui-station-key-id",
    value: "station-connect-proxy",
  )
  let owner = try client.header(
    name: "x-kamui-owner-user-id",
    value: "owner-connect-proxy",
  )
  let proxy = try client.connectProxy(
    url: "http://127.0.0.1:18088",
    headers: [authorization, account, station, owner],
  )
  return client.requestViaConnectProxy(
    method: HttpGet,
    url: "https://127.0.0.1:18444/proxied",
    headers: [],
    body: bytes.empty,
    timeoutMilliseconds: 5000,
    maximumResponseBytes: 1024,
    maximumRedirects: 0,
    proxy: proxy,
  )
}

function startFixture(request: ClientRequest): Int {
  return match net.capacity(maximumRegistrations: 1) {
    Err(_) => 2,
    Ok(capacity) => match net.waitTimeout(milliseconds: 6000) {
      Err(_) => 3,
      Ok(timeout) => match net.create(capacity: capacity) {
        Err(_) => 4,
        Ok(=reactor) => match client.start(reactor: reactor, request: request) {
          RequestStartFailed(=next, _) => closeCode(reactor: next, code: 5),
          RequestStarted(=next, =task) => awaitResponse(
            reactor: next,
            task: task,
            timeout: timeout,
          ),
        },
      },
    },
  }
}

function awaitResponse(
  reactor: =Reactor,
  task: =Task,
  timeout: WaitTimeout,
): Int {
  return match net.wait(reactor: reactor, timeout: timeout) {
    ReactorWaitFailed(=next, _) => cancelCode(reactor: next, task: task, code: 11),
    WaitTimedOut(=next) => cancelCode(reactor: next, task: task, code: 12),
    Ready(=next, event) => match client.poll(
      reactor: next,
      task: task,
      event: event,
    ) {
      RequestPending(=afterPoll, =pending) => awaitResponse(
        reactor: afterPoll,
        task: pending,
        timeout: timeout,
      ),
      RequestFailed(=afterPoll, _) => closeCode(reactor: afterPoll, code: 13),
      RequestCompleted(=afterPoll, ClientResponse(status, _, body)) => closeCode(
        reactor: afterPoll,
        code: if (status == 200 && bytes.toUtf8(of: body) == Some("station-proxy-ok")) {
          produce 0
        } else {
          produce 14
        },
      ),
    },
  }
}

function cancelCode(reactor: =Reactor, task: =Task, code: Int): Int {
  return match client.cancel(reactor: reactor, task: task) {
    RequestCancelFailed(=next, _) => closeCode(reactor: next, code: 15),
    RequestCancelled(=next) => closeCode(reactor: next, code: code),
  }
}

function closeCode(reactor: =Reactor, code: Int): Int {
  return match net.close(reactor: reactor) | Err(_) => 16 | Ok(_) => code
}
