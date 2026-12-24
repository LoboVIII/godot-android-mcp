import { DurableObject } from "cloudflare:workers";

const PATH = /^\/(mcp|godot)\/([0-9a-f]{48})$/;
const TIMEOUT_MS = 30000;
const MAX_BODY = 2 * 1024 * 1024;

const str = { type: "string" };
const tool = (name, description, properties = {}, required = []) => ({
  name,
  description,
  inputSchema: { type: "object", properties, required },
});

const TOOLS = [
  tool("project_info", "Nome do projeto, versao do Godot e cena principal."),
  tool("list_files", "Lista arquivos de uma pasta res://, incluindo subpastas.", { path: str }),
  tool("read_file", "Le um arquivo de texto do projeto.", { path: str }, ["path"]),
  tool("write_file", "Cria ou substitui um arquivo de texto (.gd, .tscn etc.). Guarda copia .bak.", { path: str, content: str }, ["path", "content"]),
  tool("open_scene", "Abre uma cena no editor.", { path: str }, ["path"]),
  tool("run_project", "Roda a cena principal."),
  tool("stop_project", "Para o jogo em execucao."),
];

export default {
  async fetch(request, env) {
    if (!PATH.test(new URL(request.url).pathname)) {
      return new Response("Not found", { status: 404 });
    }
    const id = env.RELAY.idFromName("relay-" + env.INSTANCE);
    return env.RELAY.get(id).fetch(request);
  },
};

export class Relay extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.pending = new Map();
    this.counter = 0;
    if (typeof WebSocketRequestResponsePair !== "undefined") {
      ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
    }
  }

  async fetch(request) {
    const [, kind, token] = new URL(request.url).pathname.match(PATH);
    const saved = await this.ctx.storage.get("token");

    if (kind === "godot") {
      if (request.headers.get("Upgrade") !== "websocket") {
        return new Response("Upgrade required", { status: 426 });
      }
      // O primeiro Godot que conectar registra o segredo.
      if (saved && saved !== token) return new Response("Forbidden", { status: 403 });
      if (!saved) await this.ctx.storage.put("token", token);
      for (const old of this.ctx.getWebSockets()) old.close(1000, "substituido");
      const [client, server] = Object.values(new WebSocketPair());
      this.ctx.acceptWebSocket(server);
      return new Response(null, { status: 101, webSocket: client });
    }

    if (saved !== token) return new Response("Not found", { status: 404 });
    if (request.method !== "POST") return new Response("Method not allowed", { status: 405 });

    const body = await request.text();
    if (body.length > MAX_BODY) return new Response("Too large", { status: 413 });
    let msg;
    try {
      msg = JSON.parse(body);
    } catch {
      return new Response("Bad request", { status: 400 });
    }
    if (!msg || typeof msg !== "object" || Array.isArray(msg)) {
      return new Response("Bad request", { status: 400 });
    }
    if (msg.id === undefined) return new Response(null, { status: 202 });

    const reply = (data) => Response.json({ jsonrpc: "2.0", id: msg.id, ...data });
    const params = msg.params ?? {};

    switch (msg.method) {
      case "initialize":
        return reply({
          result: {
            protocolVersion: params.protocolVersion ?? "2025-06-18",
            capabilities: { tools: {} },
            serverInfo: { name: "godot-android", version: "0.2" },
          },
        });
      case "ping":
        return reply({ result: {} });
      case "tools/list":
        return reply({ result: { tools: TOOLS } });
      case "tools/call": {
        const out = await this.forward(params.name, params.arguments ?? {});
        return reply({
          result: { content: [{ type: "text", text: out.text }], isError: out.error },
        });
      }
      default:
        return reply({ error: { code: -32601, message: "Metodo desconhecido" } });
    }
  }

  forward(name, args) {
    const socket = this.ctx.getWebSockets().at(-1);
    const offline = { text: "O Godot nao esta conectado. Abra o projeto e deixe-o visivel.", error: true };
    if (!socket) return Promise.resolve(offline);
    const id = `${Date.now()}-${++this.counter}`;
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        resolve({ text: "O Godot nao respondeu. Deixe-o visivel na tela.", error: true });
      }, TIMEOUT_MS);
      this.pending.set(id, (out) => {
        clearTimeout(timer);
        this.pending.delete(id);
        resolve(out);
      });
      try {
        socket.send(JSON.stringify({ id, name, args }));
      } catch {
        this.pending.get(id)(offline);
      }
    });
  }

  webSocketMessage(socket, message) {
    let data;
    try {
      data = JSON.parse(message);
    } catch {
      return;
    }
    this.pending.get(data.id)?.({ text: String(data.text), error: Boolean(data.error) });
  }

  webSocketClose(socket) {
    try {
      socket.close(1000);
    } catch {}
  }
}
