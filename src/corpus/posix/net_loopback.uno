// Real loopback coverage for the bounded POSIX TCP reactor.
import "uno:bytes"
import { type Bytes } from "uno:bytes"
import "posix:net"
import {
  type =Reactor,
  type Listener,
  type Connection,
  type PendingConnection,
  type WaitTimeout,
} from "posix:net"
import "uno:log"

type TestFailure = TestFailure(message: String)

type =ClientStep =
  | ClientReady(reactor: =Reactor, connection: Connection)
  | ClientFailed(reactor: =Reactor)

type =ServerStep =
  | ServerReady(reactor: =Reactor, connection: Connection)
  | ServerFailed(reactor: =Reactor)

type =ReadProbe =
  | ProbeRead(reactor: =Reactor, bytes: Bytes)
  | ProbeReadFailed(reactor: =Reactor)

function closeReactor(reactor: =Reactor): Result<void, TestFailure> {
  return Ok(match net.close(reactor: reactor) {
    Ok(_) => void,
    Err(error) => try Err(TestFailure(message: "reactor close failed: " + error.message)),
  })
}

function previous(value: Int): Int {
  return match value - 1 {
    Ok(next) => next,
    Err(_) => 0,
  }
}

function awaitClient(
  reactor: =Reactor,
  pending: PendingConnection,
  timeout: WaitTimeout,
  remaining: Int,
): =ClientStep {
  if (remaining == 0) {
    return ClientFailed(reactor: reactor)
  }
  return match net.finishConnect(reactor: reactor, connection: pending) {
    Connected(=next, connection) => ClientReady(reactor: next, connection: connection),
    FinishConnectFailed(=next, _) => ClientFailed(reactor: next),
    ConnectStillPending(=next, waiting) => match net.wait(
      reactor: next,
      timeout: timeout,
    ) {
      Ready(=afterWait, _) => awaitClient(
        reactor: afterWait,
        pending: waiting,
        timeout: timeout,
        remaining: previous(value: remaining),
      ),
      WaitTimedOut(=afterWait) => awaitClient(
        reactor: afterWait,
        pending: waiting,
        timeout: timeout,
        remaining: previous(value: remaining),
      ),
      ReactorWaitFailed(=afterWait, _) => ClientFailed(reactor: afterWait),
    },
  }
}

function awaitServer(
  reactor: =Reactor,
  listener: Listener,
  timeout: WaitTimeout,
  remaining: Int,
): =ServerStep {
  if (remaining == 0) {
    return ServerFailed(reactor: reactor)
  }
  return match net.accept(reactor: reactor, listener: listener) {
    Accepted(=next, connection) => ServerReady(reactor: next, connection: connection),
    AcceptFailed(=next, _) => ServerFailed(reactor: next),
    AcceptWouldBlock(=next) => match net.wait(reactor: next, timeout: timeout) {
      Ready(=afterWait, _) => awaitServer(
        reactor: afterWait,
        listener: listener,
        timeout: timeout,
        remaining: previous(value: remaining),
      ),
      WaitTimedOut(=afterWait) => awaitServer(
        reactor: afterWait,
        listener: listener,
        timeout: timeout,
        remaining: previous(value: remaining),
      ),
      ReactorWaitFailed(=afterWait, _) => ServerFailed(reactor: afterWait),
    },
  }
}

function writeAll(
  reactor: =Reactor,
  connection: Connection,
  contents: Bytes,
  offset: Int,
): =ClientStep {
  if (offset == bytes.length(of: contents)) {
    return ClientReady(reactor: reactor, connection: connection)
  }
  let remaining = bytes.slice(
    of: contents,
    from: offset,
    to: bytes.length(of: contents),
  )
  return match net.write(
    reactor: reactor,
    connection: connection,
    contents: remaining,
  ) {
    WriteProgress(=next, count) => match offset + count {
      Ok(nextOffset) => writeAll(
        reactor: next,
        connection: connection,
        contents: contents,
        offset: nextOffset,
      ),
      Err(_) => ClientFailed(reactor: next),
    },
    WriteWouldBlock(=next) => ClientFailed(reactor: next),
    WriteFailed(=next, _) => ClientFailed(reactor: next),
  }
}

function readProbe(
  reactor: =Reactor,
  connection: Connection,
  timeout: WaitTimeout,
  remaining: Int,
): =ReadProbe {
  if (remaining == 0) {
    return ProbeReadFailed(reactor: reactor)
  }
  return match net.read(
    reactor: reactor,
    connection: connection,
    maximumBytes: 64,
  ) {
    ReadData(=next, value) => ProbeRead(reactor: next, bytes: value),
    ReadEnd(=next) => ProbeReadFailed(reactor: next),
    ReadFailed(=next, _) => ProbeReadFailed(reactor: next),
    ReadWouldBlock(=next) => match net.wait(reactor: next, timeout: timeout) {
      Ready(=afterWait, _) => readProbe(
        reactor: afterWait,
        connection: connection,
        timeout: timeout,
        remaining: previous(value: remaining),
      ),
      WaitTimedOut(=afterWait) => readProbe(
        reactor: afterWait,
        connection: connection,
        timeout: timeout,
        remaining: previous(value: remaining),
      ),
      ReactorWaitFailed(=afterWait, _) => ProbeReadFailed(reactor: afterWait),
    },
  }
}

function closeAfterClient(
  reactor: =Reactor,
  listener: Listener,
  client: Connection,
  server: Connection,
  result: Int,
): Result<Int, TestFailure> {
  let =afterClient = match net.closeConnection(
    reactor: reactor,
    connection: client,
  ) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
  let =afterServer = match net.closeConnection(
    reactor: afterClient,
    connection: server,
  ) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
  let =afterListener = match net.closeListener(
    reactor: afterServer,
    listener: listener,
  ) {
    RegistrationClosed(=next) => next,
    RegistrationCloseFailed(=next, _) => next,
  }
  try closeReactor(reactor: afterListener)
  return Ok(result)
}

function runProbe(
  reactor: =Reactor,
  listener: Listener,
  timeout: WaitTimeout,
  port: Int,
): Result<Int, TestFailure> {
  return Ok(match net.remoteAddress(host: "127.0.0.1", port: port) {
    Err(_) => {
      try closeReactor(reactor: reactor)
      produce 11
    },
    Ok(remote) => match net.connect(reactor: reactor, address: remote) {
      ConnectFailed(=next, _) => {
        try closeReactor(reactor: next)
        produce 12
      },
      ConnectedImmediately(=next, client) => try continueProbe(
        reactor: next,
        listener: listener,
        client: client,
        timeout: timeout,
      ),
      Connecting(=next, pending) => match awaitClient(
        reactor: next,
        pending: pending,
        timeout: timeout,
        remaining: 20,
      ) {
        ClientFailed(=afterClient) => {
          try closeReactor(reactor: afterClient)
          produce 13
        },
        ClientReady(=afterClient, client) => try continueProbe(
          reactor: afterClient,
          listener: listener,
          client: client,
          timeout: timeout,
        ),
      },
    },
  })
}

function continueProbe(
  reactor: =Reactor,
  listener: Listener,
  client: Connection,
  timeout: WaitTimeout,
): Result<Int, TestFailure> {
  return Ok(match awaitServer(
    reactor: reactor,
    listener: listener,
    timeout: timeout,
    remaining: 20,
  ) {
    ServerFailed(=next) => {
      try closeReactor(reactor: next)
      produce 14
    },
    ServerReady(=next, server) => match writeAll(
      reactor: next,
      connection: client,
      contents: bytes.fromUtf8(of: "ping"),
      offset: 0,
    ) {
      ClientFailed(=afterWrite) => try closeAfterClient(
        reactor: afterWrite,
        listener: listener,
        client: client,
        server: server,
        result: 15,
      ),
      ClientReady(=afterWrite, writtenClient) => match readProbe(
        reactor: afterWrite,
        connection: server,
        timeout: timeout,
        remaining: 20,
      ) {
        ProbeReadFailed(=afterRead) => try closeAfterClient(
          reactor: afterRead,
          listener: listener,
          client: writtenClient,
          server: server,
          result: 16,
        ),
        ProbeRead(=afterRead, value) => try closeAfterClient(
          reactor: afterRead,
          listener: listener,
          client: writtenClient,
          server: server,
          result: match bytes.toUtf8(of: value) {
            Some("ping") => 0,
            Some(_) => 17,
            None => 18,
          },
        ),
      },
    },
  })
}

function checks(): Result<Int, TestFailure> {
  return Ok(match net.capacity(maximumRegistrations: 8) {
    Err(_) => 1,
    Ok(capacity) => match net.bindAddress(host: "127.0.0.1", port: 0) {
      Err(_) => 2,
      Ok(address) => match net.backlog(maximumPending: 8) {
        Err(_) => 3,
        Ok(backlog) => match net.waitTimeout(milliseconds: 50) {
          Err(_) => 4,
          Ok(timeout) => match net.create(capacity: capacity) {
            Err(_) => 5,
            Ok(=reactor) => match net.listen(
              reactor: reactor,
              address: address,
              backlog: backlog,
            ) {
              ListenFailed(=next, _) => {
                try closeReactor(reactor: next)
                produce 6
              },
              Listening(=next, listener) => match net.localPort(
                reactor: next,
                listener: listener,
              ) {
                LocalPortFailed(=afterPort, _) => {
                  try closeReactor(reactor: afterPort)
                  produce 7
                },
                LocalPort(=afterPort, port) => try runProbe(
                  reactor: afterPort,
                  listener: listener,
                  timeout: timeout,
                  port: port,
                ),
              },
            },
          },
        },
      },
    },
  })
}

export function main(): Int {
  return match checks() {
    Ok(code) => code,
    Err(failure) => {
      log.error(message: failure.message)
      produce 1
    },
  }
}
