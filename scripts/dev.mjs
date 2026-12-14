// Run the demo page locally, like Vercel does: node scripts/dev.mjs, then open http://localhost:5173
import http from "http";
import fs from "fs";
import "./lib/chain.mjs"; // loads .env
const { default: start } = await import("../api/start.mjs");

const FILES = { "/": ["app/index.html", "text/html"], "/sponsored_tx.js": ["scripts/lib/sponsored_tx.js", "text/javascript"] };
http.createServer(async (req, res) => {
  if (req.url === "/api/start") {
    let body = "";
    for await (const c of req) body += c;
    try { req.body = JSON.parse(body); } catch {}
    res.status = (c) => ((res.statusCode = c), res);
    res.json = (o) => res.setHeader("content-type", "application/json") && res.end(JSON.stringify(o));
    return start(req, res);
  }
  const f = FILES[req.url.split("?")[0]];
  if (!f) return res.writeHead(404).end();
  res.writeHead(200, { "content-type": f[1] }).end(fs.readFileSync(f[0]));
}).listen(5173, () => console.log("http://localhost:5173"));
