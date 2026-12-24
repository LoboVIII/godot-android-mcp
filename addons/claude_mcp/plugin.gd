@tool
extends EditorPlugin

const PORT := 8765
const MAX_REQUEST := 2 * 1024 * 1024
const MAX_READ := 200 * 1024
const TOKEN_FILE := "user://claude_mcp_token.txt"

var server := TCPServer.new()
var clients: Array = []
var token := ""


func _enter_tree() -> void:
	token = _load_token()
	var err := server.listen(PORT, "127.0.0.1")
	if err != OK:
		push_error("Claude MCP: nao abriu a porta %d (erro %d)" % [PORT, err])
		return
	print("Claude MCP ativo na porta %d" % PORT)
	print("Caminho secreto (nao compartilhe): /mcp/%s" % token)
	set_process(true)


func _exit_tree() -> void:
	for c in clients:
		c.peer.disconnect_from_host()
	clients.clear()
	server.stop()


func _load_token() -> String:
	if FileAccess.file_exists(TOKEN_FILE):
		var saved := FileAccess.get_file_as_string(TOKEN_FILE).strip_edges()
		if saved.length() == 48:
			return saved
	var fresh := Crypto.new().generate_random_bytes(24).hex_encode()
	var f := FileAccess.open(TOKEN_FILE, FileAccess.WRITE)
	if f:
		f.store_string(fresh)
	return fresh


# ---------- HTTP ----------

func _process(_delta: float) -> void:
	while server.is_connection_available():
		clients.append({
			"peer": server.take_connection(),
			"data": PackedByteArray(),
			"start": Time.get_ticks_msec(),
		})

	for c in clients.duplicate():
		var peer: StreamPeerTCP = c.peer
		peer.poll()
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			clients.erase(c)
			continue
		var n := peer.get_available_bytes()
		if n > 0:
			var chunk: Array = peer.get_partial_data(n)
			if chunk[0] == OK:
				c.data.append_array(chunk[1])
		var done := _try_handle(peer, c.data)
		var expired: bool = Time.get_ticks_msec() - c.start > 30000
		if done or expired or c.data.size() > MAX_REQUEST:
			peer.disconnect_from_host()
			clients.erase(c)


func _header_end(data: PackedByteArray) -> int:
	for i in range(0, data.size() - 3):
		if data[i] == 13 and data[i + 1] == 10 and data[i + 2] == 13 and data[i + 3] == 10:
			return i
	return -1


# Retorna true quando a requisicao ja foi respondida.
func _try_handle(peer: StreamPeerTCP, data: PackedByteArray) -> bool:
	var end := _header_end(data)
	if end < 0:
		return false

	var lines := data.slice(0, end).get_string_from_ascii().split("\r\n")
	var request := lines[0].split(" ")
	if request.size() < 2:
		_send(peer, "400 Bad Request")
		return true

	if request[1] != "/mcp/" + token:
		_send(peer, "404 Not Found")
		return true
	if request[0] != "POST":
		_send(peer, "405 Method Not Allowed")
		return true

	var length := -1
	var chunked := false
	for line in lines:
		var lower := line.to_lower()
		if lower.begins_with("content-length:"):
			length = lower.get_slice(":", 1).strip_edges().to_int()
		elif lower.begins_with("transfer-encoding:") and lower.contains("chunked"):
			chunked = true

	var body := data.slice(end + 4)
	if chunked:
		var decoded = _decode_chunked(body)
		if decoded == null:
			return false
		body = decoded
	else:
		if length < 0:
			_send(peer, "411 Length Required")
			return true
		if body.size() < length:
			return false
		body = body.slice(0, length)

	var msg = JSON.parse_string(body.get_string_from_utf8())
	if typeof(msg) != TYPE_DICTIONARY:
		_send(peer, "400 Bad Request")
		return true

	if not msg.has("id"):
		_send(peer, "202 Accepted")
		return true

	_send(peer, "200 OK", JSON.stringify(_rpc(msg)))
	return true


# null = corpo ainda incompleto.
func _decode_chunked(raw: PackedByteArray) -> Variant:
	var out := PackedByteArray()
	var pos := 0
	while true:
		var eol := pos
		while eol + 1 < raw.size() and not (raw[eol] == 13 and raw[eol + 1] == 10):
			eol += 1
		if eol + 1 >= raw.size():
			return null
		var size := raw.slice(pos, eol).get_string_from_ascii().get_slice(";", 0).strip_edges().hex_to_int()
		if size <= 0:
			return out
		pos = eol + 2
		if pos + size + 2 > raw.size():
			return null
		out.append_array(raw.slice(pos, pos + size))
		pos += size + 2
	return null


func _send(peer: StreamPeerTCP, status: String, body: String = "") -> void:
	var bytes := body.to_utf8_buffer()
	var head := "HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % [status, bytes.size()]
	var out := head.to_ascii_buffer()
	out.append_array(bytes)
	peer.put_data(out)


# ---------- MCP ----------

func _rpc(msg: Dictionary) -> Dictionary:
	var reply := {"jsonrpc": "2.0", "id": msg.id}
	if typeof(msg.id) == TYPE_FLOAT:
		reply.id = int(msg.id)
	var params: Dictionary = msg.get("params", {})

	match msg.get("method", ""):
		"initialize":
			reply.result = {
				"protocolVersion": params.get("protocolVersion", "2025-06-18"),
				"capabilities": {"tools": {}},
				"serverInfo": {"name": "godot-android", "version": "0.1"},
			}
		"ping":
			reply.result = {}
		"tools/list":
			reply.result = {"tools": _tools()}
		"tools/call":
			var result := _call(params.get("name", ""), params.get("arguments", {}))
			reply.result = {
				"content": [{"type": "text", "text": result.text}],
				"isError": result.error,
			}
		_:
			reply.error = {"code": -32601, "message": "Metodo desconhecido"}
	return reply


func _tool(tool_name: String, description: String, props: Dictionary = {}, required: Array = []) -> Dictionary:
	return {
		"name": tool_name,
		"description": description,
		"inputSchema": {"type": "object", "properties": props, "required": required},
	}


func _tools() -> Array:
	var text := {"type": "string"}
	return [
		_tool("project_info", "Nome do projeto, versao do Godot e cena principal."),
		_tool("list_files", "Lista arquivos de uma pasta res://, incluindo subpastas.", {"path": text}),
		_tool("read_file", "Le um arquivo de texto do projeto.", {"path": text}, ["path"]),
		_tool("write_file", "Cria ou substitui um arquivo de texto (.gd, .tscn etc.). Guarda copia .bak do anterior.", {"path": text, "content": text}, ["path", "content"]),
		_tool("open_scene", "Abre uma cena no editor.", {"path": text}, ["path"]),
		_tool("run_project", "Roda a cena principal."),
		_tool("stop_project", "Para o jogo em execucao."),
	]


func _ok(text: String) -> Dictionary:
	return {"text": text, "error": false}


func _fail(text: String) -> Dictionary:
	return {"text": text, "error": true}


func _safe(path: String) -> bool:
	return path.begins_with("res://") and not path.contains("..") and not path.contains("\\")


func _call(tool_name: String, args: Dictionary) -> Dictionary:
	match tool_name:
		"project_info":
			return _ok(JSON.stringify({
				"nome": ProjectSettings.get_setting("application/config/name", ""),
				"godot": Engine.get_version_info().string,
				"cena_principal": ProjectSettings.get_setting("application/run/main_scene", ""),
			}))
		"run_project":
			if str(ProjectSettings.get_setting("application/run/main_scene", "")).is_empty():
				return _fail("Defina a cena principal no projeto.")
			EditorInterface.play_main_scene()
			return _ok("Jogo iniciado.")
		"stop_project":
			EditorInterface.stop_playing_scene()
			return _ok("Jogo parado.")

	var path: String = str(args.get("path", "res://"))
	if not _safe(path):
		return _fail("Caminho invalido. Use res://...")

	match tool_name:
		"list_files":
			var found: Array = []
			_scan(path, found)
			return _ok("\n".join(found))
		"read_file":
			var f := FileAccess.open(path, FileAccess.READ)
			if f == null:
				return _fail("Nao foi possivel abrir " + path)
			if f.get_length() > MAX_READ:
				return _fail("Arquivo grande demais.")
			return _ok(f.get_as_text())
		"write_file":
			return _write(path, str(args.get("content", "")))
		"open_scene":
			if not FileAccess.file_exists(path):
				return _fail("Cena nao encontrada.")
			EditorInterface.open_scene_from_path(path)
			return _ok("Cena aberta.")
	return _fail("Ferramenta desconhecida.")


func _write(path: String, content: String) -> Dictionary:
	# Protege o proprio plugin contra alteracao remota.
	if path.simplify_path().to_lower().begins_with("res://addons/claude_mcp"):
		return _fail("O plugin nao pode alterar a si mesmo.")
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	if FileAccess.file_exists(path):
		DirAccess.copy_absolute(path, path + ".bak")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return _fail("Nao foi possivel gravar " + path)
	f.store_string(content)
	f.close()
	EditorInterface.get_resource_filesystem().scan()
	return _ok("Gravado: " + path)


func _scan(path: String, found: Array) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file in dir.get_files():
		if found.size() >= 500:
			return
		found.append(path.path_join(file))
	for sub in dir.get_directories():
		if not sub.begins_with("."):
			_scan(path.path_join(sub), found)
