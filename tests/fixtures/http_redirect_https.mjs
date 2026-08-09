import fs from "node:fs";
import https from "node:https";

const [certificatePath, keyPath] = process.argv.slice(2);
if (!certificatePath || !keyPath) {
  throw new Error("usage: http_redirect_https.mjs <certificate.pem> <key.pem>");
}

const server = https.createServer({
  cert: fs.readFileSync(certificatePath),
  key: fs.readFileSync(keyPath),
}, (request, response) => {
  if (request.url === "/redirect") {
    response.writeHead(302, {
      location: "/final",
      "content-type": "text/plain",
      "x-intermediate": "must-not-escape",
    });
    response.end("redirect-body-must-not-escape");
    return;
  }
  if (request.url === "/final") {
    response.writeHead(204, { "x-final": "yes" });
    response.end();
    response.on("finish", () => setImmediate(() => server.close()));
    return;
  }
  response.writeHead(404).end("unexpected path");
});

server.listen(18445, "127.0.0.1", () => {
  console.log("redirect-https-fixture-ready");
});
