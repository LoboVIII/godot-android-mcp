@tool
extends EditorPlugin

const MAX_READ := 200 * 1024
const BUFFER := 4 * 1024 * 1024
const MENU := "Claude MCP"

var socket: WebSocketPeer
var relay_url := ""
var token := ""
var retry_at := 0
var ping_at := 0
var was_open := false
var dialog: ConfirmationDialog
var url_field: LineEdit


func _enter_tree() -> void:
	_load_config()
	_build_dialog()
	add_tool_menu_item(MENU, _show_dialog)
	set_process(true)
	if relay_url.is_empty():
		_show_dialog.call_deferred()


func _exit_tree() -> void:
	remove_tool_menu_item(MENU)
	if socket:
		socket.close()
	if dialog:
		dialog.queue_free()


# ---------- Configuracao (vale para todos os projetos) ----------

func _config_path() -> String:
	return EditorInterface.get_editor_paths().get_config_dir().path_join("claude_mcp.cfg")


func _load_config() -> void:
	var cfg := ConfigFile.new()
	cfg.load(_config_path())
	relay_url = cfg.get_value("mcp", "url", "")
	token = cfg.get_value("mcp", "token", "")
	if token.length() != 48:
		token = Crypto.new().generate_random_bytes(24).hex_encode()
		_save_config()


func _save_config() -> void:
	var cfg := ConfigFile.new()
	cfg.set_value("mcp", "url", relay_url)
	cfg.set_value("mcp", "token", token)
	if cfg.save(_config_path()) != OK:
		push_error("Claude MCP: nao foi possivel salvar a configuracao.")


func _build_dialog() -> void:
	dialog = ConfirmationDialog.new()
	dialog.title = MENU
	dialog.ok_button_text = "Conectar"
	var box := VBoxContainer.new()
	var label := Label.new()
	label.text = "Endereco do Worker (https://....workers.dev)"
	box.add_child(label)
	url_field = LineEdit.new()
	url_field.custom_minimum_size.x = 420
	box.add_child(url_field)
	var copy := Button.new()
	copy.text = "Copiar endereco do conector"
	copy.pressed.connect(_copy_connector_url)
	box.add_child(copy)
	dialog.add_child(box)
	dialog.confirmed.connect(_apply_url)
	EditorInterface.get_base_control().add_child(dialog)


func _show_dialog() -> void:
	url_field.text = relay_url
	dialog.popup_centered()


func _clean_url(text: String) -> String:
	var url := text.strip_edges().trim_suffix("/")
	if url.is_empty():
		return ""
	if not url.contains("://"):
		url = "https://" + url
	if not url.begins_with("https://"):
		push_error("Claude MCP: use um endereco https://")
		return ""
	return url


func _apply_url() -> void:
	relay_url = _clean_url(url_field.text)
	_save_config()
	if socket:
		socket.close()
	socket = null
	was_open = false
	retry_at = 0


func _copy_connector_url() -> void:
	var url := _clean_url(url_field.text)
	if url.is_empty():
		push_warning("Claude MCP: preencha o endereco do Worker primeiro.")
		return
	DisplayServer.clipboard_set(url + "/mcp/" + token)
	print("Claude MCP: endereco do conector copiado. Nao compartilhe.")


# ---------- Conexao ----------

func _process(_delta: float) -> void:
	if relay_url.is_empty():
		return
	var now := Time.get_ticks_msec()
	if socket == null:
		if now >= retry_at:
			_connect()
		return

	socket.poll()
	match socket.get_ready_state():
		WebSocketPeer.STATE_OPEN:
			if not was_open:
				was_open = true
				print("Claude MCP: conectado.")
			if now >= ping_at:
				socket.send_text("ping")
				ping_at = now + 30000
			while socket.get_available_packet_count() > 0:
				_handle(socket.get_packet().get_string_from_utf8())
		WebSocketPeer.STATE_CLOSED:
			if was_open:
				print("Claude MCP: desconectado, tentando de novo.")
			was_open = false
			socket = null
			retry_at = now + 5000


func _connect() -> void:
	socket = WebSocketPeer.new()
	socket.inbound_buffer_size = BUFFER
	socket.outbound_buffer_size = BUFFER
	var url := "wss://" + relay_url.trim_prefix("https://") + "/godot/" + token
	if socket.connect_to_url(url) != OK:
		socket = null
		retry_at = Time.get_ticks_msec() + 5000


func _handle(raw: String) -> void:
	if raw == "pong":
		return
	var msg = JSON.parse_string(raw)
	if typeof(msg) != TYPE_DICTIONARY or not msg.has("id"):
		return
	var args = msg.get("args", {})
	if typeof(args) != TYPE_DICTIONARY:
		args = {}
	var result := _call(str(msg.get("name", "")), args)
	socket.send_text(JSON.stringify({"id": msg.id, "text": result.text, "error": result.error}))


# ---------- Ferramentas ----------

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
