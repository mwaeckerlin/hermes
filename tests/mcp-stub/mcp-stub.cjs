// An MCP server for the tests, with the interface of mwaeckerlin/mcp-github
// towards the sandbox, in the place of the MCP server of GitLab:
// GET /healthz answers as mcp-github does without its token, POST / takes
// JSON-RPC over the streamable HTTP transport, refuses a client that does not
// accept both application/json and text/event-stream with 406, and answers
// initialize and tools/list as an SSE event, the way the MCP SDK 1.29.0 of
// mcp-github writes them (webStandardStreamableHttp.js). Its name, its one
// tool and its port come from the environment; every request is logged.
const http = require("http")
const name = process.env.MCP_STUB_NAME || "mcp-stub"
const tool = process.env.MCP_STUB_TOOL || "stub_tool"
const port = Number(process.env.MCP_STUB_PORT || 4000)

const json = (res, status, body) => {
  res.writeHead(status, { "content-type": "application/json" })
  res.end(JSON.stringify(body))
}

const result = (method, params) => {
  if (method === "initialize") {
    return {
      protocolVersion: params?.protocolVersion || "2025-06-18",
      capabilities: { tools: {} },
      serverInfo: { name, version: "1.0.0" },
    }
  }
  if (method === "tools/list") {
    return { tools: [{ name: tool, description: `the tool of ${name}`, inputSchema: { type: "object", properties: {} } }] }
  }
  return undefined
}

http.createServer((req, res) => {
  let body = ""
  req.on("data", (chunk) => (body += chunk))
  req.on("end", () => {
    console.log("REQUEST", req.method, req.url, "accept=" + (req.headers.accept ?? "none"), body.slice(0, 300))
    const path = new URL(req.url, "http://localhost").pathname
    if (path === "/healthz" && req.method === "GET") {
      return json(res, 200, { ok: true, status: "degraded", tokenConfigured: false, message: `${name} has no token in the test stack` })
    }
    if (path !== "/") return json(res, 404, { error: "not_found", message: "Unknown endpoint" })
    const accept = req.headers.accept ?? ""
    if (!accept.includes("application/json") || !accept.includes("text/event-stream")) {
      return json(res, 406, { jsonrpc: "2.0", error: { code: -32000, message: "Not Acceptable: Client must accept both application/json and text/event-stream" }, id: null })
    }
    let message
    try {
      message = JSON.parse(body)
    } catch {
      return json(res, 400, { jsonrpc: "2.0", error: { code: -32700, message: "Parse error: Invalid JSON" }, id: null })
    }
    if (message.id === undefined) {
      res.writeHead(202)
      return res.end()
    }
    const answer = result(message.method, message.params)
    const reply = answer === undefined
      ? { jsonrpc: "2.0", id: message.id, error: { code: -32601, message: "Method not found" } }
      : { jsonrpc: "2.0", id: message.id, result: answer }
    res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-cache" })
    res.end(`event: message\ndata: ${JSON.stringify(reply)}\n\n`)
  })
}).listen(port, () => console.log(`${name} listening on ${port}`))
