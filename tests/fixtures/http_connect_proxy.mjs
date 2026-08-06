import http from "node:http";
import https from "node:https";
import net from "node:net";
import fs from "node:fs";

const [certificatePath, keyPath] = process.argv.slice(2);
if (!certificatePath || !keyPath) {
  throw new Error("usage: http_connect_proxy.mjs <certificate.pem> <key.pem>");
}

const expectedHeaders = new Map([
  ["authorization", "Bearer worker-secret"],
  ["x-kamui-account-id", "account-connect-proxy"],
  ["x-kamui-station-key-id", "station-connect-proxy"],
  ["x-kamui-owner-user-id", "owner-connect-proxy"],
]);

let proxyAccepted = false;
let originAccepted = false;

const origin = https.createServer({
  cert: fs.readFileSync(certificatePath),
  key: fs.readFileSync(keyPath),
}, (request, response) => {
  if (request.url !== "/proxied") {
    response.writeHead(404).end("unexpected origin path");
    return;
  }
  originAccepted = true;
  response.writeHead(200, { "content-type": "text/plain" });
  response.end("station-proxy-ok");
  response.on("finish", () => {
    setImmediate(() => {
      proxy.close();
      origin.close(() => {
        if (!proxyAccepted || !originAccepted) process.exitCode = 1;
        console.log("connect-proxy-fixture-ok");
      });
    });
  });
});

const proxy = http.createServer((_request, response) => {
  response.writeHead(405).end("CONNECT only");
});

proxy.on("connect", (request, client, head) => {
  if (request.url !== "127.0.0.1:18444") {
    client.end("HTTP/1.1 400 Bad Request\r\n\r\n");
    return;
  }
  for (const [name, expected] of expectedHeaders) {
    if (request.headers[name] !== expected) {
      client.end("HTTP/1.1 403 Forbidden\r\n\r\n");
      return;
    }
  }
  proxyAccepted = true;
  const upstream = net.connect({ host: "127.0.0.1", port: 18444 }, () => {
    client.write("HTTP/1.1 200 Connection Established\r\n\r\n");
    if (head.length > 0) upstream.write(head);
    upstream.pipe(client);
    client.pipe(upstream);
  });
  upstream.on("error", () => client.destroy());
});

origin.listen(18444, "127.0.0.1", () => {
  proxy.listen(18088, "127.0.0.1", () => {
    console.log("connect-proxy-fixture-ready");
  });
});
