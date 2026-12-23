import "uno:bytes"
import "uno:string"
import "posix:net/http_client" as client
import {
  type =Task,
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
  return match client.request(
    method: HttpGet,
    url: "https://127.0.0.1:18445/redirect",
    headers: [],
    body: bytes.empty,
    timeoutMilliseconds: 5000,
    maximumResponseBytes: 1024,
    maximumRedirects: 2,
  ) {
    Err(_) => 1,
    Ok(request) => match net.capacity(maximumRegistrations: 2) {
      Err(_) => 2,
      Ok(capacity) => match net.waitTimeout(milliseconds: 6000) {
        Err(_) => 3,
        Ok(timeout) => match net.create(capacity: capacity) {
          Err(_) => 4,
          Ok(=reactor) => match client.start(reactor: reactor, request: request) {
            RequestStartFailed(=next, _) => closeCode(reactor: next, code: 5),
            RequestStarted(=next, =task) => awaitResponse(
              reactor: next, task: task, timeout: timeout,
            ),
          },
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
    ReactorWaitFailed(=next, _) => cancelCode(reactor: next, task: task, code: 6),
    WaitTimedOut(=next) => cancelCode(reactor: next, task: task, code: 7),
    Ready(=next, event) => match client.poll(
      reactor: next, task: task, event: event,
    ) {
      RequestPending(=afterPoll, =pending) => awaitResponse(
        reactor: afterPoll, task: pending, timeout: timeout,
      ),
      RequestFailed(=afterPoll, _) => closeCode(reactor: afterPoll, code: 8),
      RequestCompleted(=afterPoll, ClientResponse(status, headers, body)) => closeCode(
        reactor: afterPoll,
        code: if (status == 204 && bytes.length(of: body) == 0
          && string.contains(of: headers, substring: "x-final: yes")
          && !string.contains(of: headers, substring: "x-intermediate")) {
          produce 0
        } else {
          produce 9
        },
      ),
    },
  }
}

function cancelCode(reactor: =Reactor, task: =Task, code: Int): Int {
  return match client.cancel(reactor: reactor, task: task) {
    RequestCancelFailed(=next, _) => closeCode(reactor: next, code: 10),
    RequestCancelled(=next) => closeCode(reactor: next, code: code),
  }
}

function closeCode(reactor: =Reactor, code: Int): Int {
  return match net.close(reactor: reactor) | Err(_) => 11 | Ok(_) => code
}
