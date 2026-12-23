import "uno:bytes"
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
  return match net.capacity(maximumRegistrations: 1) {
    Err(_) => 1,
    Ok(capacity) => match net.waitTimeout(milliseconds: 10000) {
      Err(_) => 2,
      Ok(timeout) => match client.request(
        method: HttpGet,
        url: "https://example.com/",
        headers: [],
        body: bytes.empty,
        timeoutMilliseconds: 10000,
        maximumResponseBytes: 1048576,
        maximumRedirects: 2,
      ) {
        Err(_) => 3,
        Ok(request) => match net.create(capacity: capacity) {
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
      reactor: next,
      task: task,
      event: event,
    ) {
      RequestPending(=afterPoll, =pending) => awaitResponse(
        reactor: afterPoll,
        task: pending,
        timeout: timeout,
      ),
      RequestFailed(=afterPoll, _) => closeCode(reactor: afterPoll, code: 8),
      RequestCompleted(=afterPoll, ClientResponse(status, _, body)) => closeCode(
        reactor: afterPoll,
        code: if (status == 200 && bytes.length(of: body) > 0) {
          produce 42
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
  return match net.close(reactor: reactor) {
    Err(_) => 11,
    Ok(_) => code,
  }
}
