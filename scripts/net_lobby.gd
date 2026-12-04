# net_lobby.gd
# 联机大厅弹窗：填昵称/IP/端口，创建房间或加入房间，实时显示连接状态。
# 只负责"连上并展示状态"；连接成功后由上层决定何时进入对局（P2 阶段接入）。
extends Control

signal back_requested
signal session_ready(is_host: bool)

@onready var _name_edit: LineEdit = %NameEdit
@onready var _ip_edit: LineEdit = %IpEdit
@onready var _port_edit: LineEdit = %PortEdit
@onready var _host_btn: Button = %HostButton
@onready var _join_btn: Button = %JoinButton
@onready var _status: Label = %StatusLabel
@onready var _hint: Label = %HintLabel
@onready var _back_btn: Button = %BackButton

var _ready_fired := false


func _ready() -> void:
	visible = false
	theme = Ui.theme
	Ui.changed.connect(_on_skin_changed)
	_style_inputs()
	_host_btn.pressed.connect(_on_host)
	_join_btn.pressed.connect(_on_join)
	_back_btn.pressed.connect(_on_back)
	Net.status_changed.connect(_on_status)
	Net.connected.connect(_on_connected)
	Net.disconnected.connect(_on_disconnected)
	_refresh()


func _on_skin_changed() -> void:
	theme = Ui.theme
	_style_inputs()


# LineEdit 没有独立主题样式会用引擎默认深灰底、深灰字，在浅色主题卡片上几乎看不清。
# 用主题色给它铺一层与卡片协调的底和边框。
func _style_inputs() -> void:
	if not is_node_ready():
		return
	for edit in [_name_edit, _ip_edit, _port_edit]:
		if edit == null:
			continue
		for st in ["normal", "focus", "hover"]:
			var sb := StyleBoxFlat.new()
			sb.bg_color = Ui.color("surface")
			sb.set_corner_radius_all(int(Ui.palette.get("radius_btn", 10)))
			sb.set_border_width_all(2 if st == "focus" else 1)
			sb.border_color = Ui.color("accent") if st == "focus" else Ui.color("surface_border")
			sb.content_margin_left = 12
			sb.content_margin_right = 12
			sb.content_margin_top = 6
			sb.content_margin_bottom = 6
			edit.add_theme_stylebox_override(st, sb)
		edit.add_theme_color_override("font_color", Ui.color("text"))
		edit.add_theme_font_override("font", Ui.button_font())


func open() -> void:
	visible = true
	_ready_fired = false
	_refresh()
	move_to_front()
	_name_edit.grab_focus()


func close() -> void:
	visible = false


func _on_host() -> void:
	var port := _port_value()
	if port <= 0:
		_status.text = "端口需为 1-65535"
		return
	var err := Net.create_host(port, _name_value())
	if err != OK:
		_status.text = "创建失败：%s" % Net.peer.last_error
		return
	_refresh()


func _on_join() -> void:
	var ip := _ip_edit.text.strip_edges()
	if ip.is_empty():
		_status.text = "请输入房主 IP"
		return
	var port := _port_value()
	if port <= 0:
		_status.text = "端口需为 1-65535"
		return
	var err := Net.join_host(ip, port, _name_value())
	if err != OK:
		_status.text = "连接失败：%s" % Net.peer.last_error
		return
	_refresh()


func _on_connected(_peer_id: int, _peer_name: String) -> void:
	if not visible:
		return
	_refresh()
	if not _ready_fired:
		_ready_fired = true
		session_ready.emit(Net.peer.role == NetPeer.Role.HOST)


func _on_disconnected(reason: String) -> void:
	if not visible:
		return
	_status.text = "断开：%s" % reason
	_refresh()


func _on_status(_s: int) -> void:
	_refresh()


func _refresh() -> void:
	if not is_node_ready():
		return
	_status.text = Net.status_text() if Net.status_text() != "" else _status.text
	var busy := Net.is_active()
	_host_btn.disabled = busy
	_join_btn.disabled = busy
	_ip_edit.editable = not busy
	_port_edit.editable = not busy
	if Net.is_linked():
		_hint.text = "已连接，准备进入对局…"
	elif Net.peer.status == NetPeer.Status.HOSTING:
		_hint.text = "把 IP 和端口告诉对手，等他加入"
	elif Net.peer.status == NetPeer.Status.CONNECTING:
		_hint.text = "正在连接房主…"
	else:
		_hint.text = "房主创建房间，对手输入 IP 加入"


func _name_value() -> String:
	var s := _name_edit.text.strip_edges()
	return s if s != "" else "玩家"


func _port_value() -> int:
	var s := _port_edit.text.strip_edges()
	if s.is_empty():
		return NetPeer.DEFAULT_PORT
	return int(s) if s.is_valid_int() else -1


func _on_back() -> void:
	# 离开大厅就断开连接，别把房间挂在后台
	if Net.is_active():
		Net.send_bye("离开房间")
		Net.close()
	close()
	back_requested.emit()


func _unhandled_input(event: InputEvent) -> void:
	if visible and event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_on_back()
		accept_event()
