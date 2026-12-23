// Cancelling an in-flight HTTPS worker must join it before closing the
// completion reader. This specifically guards the Darwin SIGPIPE race where
// the worker's final notification used to terminate the whole Uno process.

import "uno:bytes"
import "posix:net/http_client" as client
import {
  HttpGet,
  RequestStarted,
  RequestStartFailed,
  RequestCancelled,
  RequestCancelFailed,
} from "posix:net/http_client"
import "posix:net" as net
import { type =Reactor, ReactorClosed } from "posix:net"

export function main(): Int {
  return match net.capacity(maximumRegistrations: 1) {
    Err(_) => 1,
    Ok(capacity) => match client.request(
      method: HttpGet,
      url: "https://192.0.2.1/",
      headers: [],
      body: bytes.empty,
      timeoutMilliseconds: 10000,
      maximumResponseBytes: 1024,
      maximumRedirects: 0,
    ) {
      Err(_) => 2,
      Ok(request) => match net.create(capacity: capacity) {
        Err(_) => 3,
        Ok(=reactor) => match client.start(reactor: reactor, request: request) {
          RequestStartFailed(=next, _) => closeCode(reactor: next, code: 4),
          RequestStarted(=next, =task) => match client.cancel(
            reactor: next,
            task: task,
          ) {
            RequestCancelFailed(=afterCancel, _) => closeCode(
              reactor: afterCancel,
              code: 5,
            ),
            RequestCancelled(=afterCancel) => closeCode(
              reactor: afterCancel,
              code: 0,
            ),
          },
        },
      },
    },
  }
}

function closeCode(reactor: =Reactor, code: Int): Int {
  return match net.close(reactor: reactor) {
    Err(_) => 6,
    Ok(ReactorClosed) => code,
  }
}
