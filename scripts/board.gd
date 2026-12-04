# board.gd
# 对局控制器：持有 GameCore、负责输入守卫、AI 调度（后台线程）、计时与界面刷新。
# 联机模式下主机持有唯一权威 GameCore，客机只提交落子意图、收权威确认后重放。
extends Control

signal return_to_menu

enum Mode { PVP, PVE, EVE, ONLINE }

const AI_MIN_THINK_MS := 360

@onready var _bg: TextureRect = %Bg
@onready var _canvas: BoardCanvas = %Canvas
@onready var _mode_label: Label = %ModeLabel
@onready var _status_label: Label = %StatusLabel
@onready var _time_label: Label = %TimeLabel
@onready var _move_label: Label = %MoveLabel
@onready var _depth_label: Label = %DepthLabel
@onready var _undo_btn: Button = %UndoButton
@onready var _restart_btn: Button = %RestartButton
@onready var _theme_btn: Button = %ThemeButton
@onready var _back_btn: Button = %BackButton
@onready var _hint: Label = %HintLabel
@onready var _result: Control = %Result
@onready var _dim: ColorRect = %Dim
@onready var _big_char: Label = %BigChar
@onready var _result_title: Label = %ResultTitle
@onready var _result_detail: Label = %ResultDetail
@onready var _again_btn: Button = %AgainButton
@onready var _result_undo_btn: Button = %ResultUndoButton
@onready var _result_theme_btn: Button = %ResultThemeButton
@onready var _result_back_btn: Button = %ResultBackButton
@onready var _picker: Control = %ThemePicker
@onready var _resign_btn: Button = %ResignButton

var core := GameCore.new()

var mode: int = Mode.PVP
var difficulty: int = Difficulty.DEFAULT
var ai_is_black := false
var search_depth := 3
var ai_time_budget_ms := 500
var min_think_ms := AI_MIN_THINK_MS

var _ai_black: AIBase = null
var _ai_white: AIBase = null

var _thread: Thread = null
var _thread_move := Vector2i(-1, -1)
var _thinking := false
var _think_start := 0
var _think_ready_at := 0
var _dots := 0
var _dot_timer := 0.0
var _last_ai_depth := 0

# 计时：从第一手落下开始，分出胜负时停表
var _clock_running := false
var _clock_start_ms := 0
var _elapsed_ms := 0
var _shown_sec := -1

# ---------------- 联机状态 ----------------
# _net 可注入 NetPeer 实例：正式游戏注入 autoload Net.peer，测试注入独立回环实例。
var _net: NetPeer = null
var _net_bound := false
var is_host := false
var local_color: int = GameCore.BLACK
var remote_label: String = "对手"
var _awaiting_ack := false          # 客机已发 move_req，确认前拒绝连点
var _seq := 0                        # 落子序号，主机分配、客机去重
var _last_applied_seq := 0
var _peer_clock_ms := 0              # 主机下发的时间，客机显示这个值
var _disconnect_reason := ""
var _notice := ""                     # 一次性提示（落子被拒 / 对方拒绝请求）
var _confirm: ConfirmationDialog = null


func _ready() -> void:
	Ui.changed.connect(_on_skin_changed)
	_on_skin_changed()
	_canvas.set_core(core)
	_canvas.resized.connect(_update_big_char_font)
	_canvas.cell_clicked.connect(_on_cell_clicked)
	_canvas.cell_hovered.connect(_on_cell_hovered)
	_undo_btn.pressed.connect(_on_undo)
	_restart_btn.pressed.connect(_on_restart)
	_resign_btn.pressed.connect(_on_resign)
	_theme_btn.pressed.connect(_open_theme_picker)
	_back_btn.pressed.connect(_on_back)
	_again_btn.pressed.connect(_on_restart)
	_result_undo_btn.pressed.connect(_on_undo)
	_result_theme_btn.pressed.connect(_open_theme_picker)
	_result_back_btn.pressed.connect(_on_back)
	_set_result_visible(false)
	_bind_net()
	_apply_setup()


func _on_skin_changed() -> void:
	theme = Ui.theme
	_bg.texture = Ui.bg_texture()
	if is_instance_valid(_dim):
		_dim.color = Ui.color("scrim")
	if is_instance_valid(_big_char) and _big_char.text != "":
		_big_char.add_theme_color_override("font_color", _big_char_color())


# 主菜单在 add_child 之前调用；若已经在场景树里则立即生效
func configure(m: int, diff: int, ai_first: bool) -> void:
	mode = m
	difficulty = diff
	ai_is_black = ai_first
	_net = null
	is_host = false
	local_color = GameCore.BLACK
	if is_node_ready():
		_apply_setup()


# 联机入口：注入连接实例与本机颜色（房主黑先手、客机白后手）。
func configure_online(net: NetPeer, host: bool, my_color: int = GameCore.BLACK) -> void:
	mode = Mode.ONLINE
	_net = net
	is_host = host
	local_color = my_color
	remote_label = net.remote_name if net != null and net.remote_name != "" else "对手"
	_disconnect_reason = ""
	_bind_net()
	if is_node_ready():
		_apply_setup()


func _bind_net() -> void:
	if _net == null or _net_bound:
		return
	_net_bound = true
	_net.message_received.connect(_on_net_message)
	_net.disconnected.connect(_on_net_disconnected)


func _apply_setup() -> void:
	_stop_ai()
	_ai_black = null
	_ai_white = null
	match mode:
		Mode.PVE:
			if ai_is_black:
				_ai_black = _make_ai()
			else:
				_ai_white = _make_ai()
		Mode.EVE:
			_ai_black = _make_ai()
			_ai_white = _make_ai()
		Mode.ONLINE:
			# 主机权威，两边都不跑 AI
			pass
	core.reset()
	_reset_clock()
	_last_ai_depth = 0
	_awaiting_ack = false
	_seq = 0
	_last_applied_seq = 0
	_peer_clock_ms = 0
	_disconnect_reason = ""
	_set_result_visible(false)
	_canvas.queue_redraw()
	_update_ui()
	_maybe_start_ai()


# 五档难度共用同一个引擎，只有搜索层数与时间预算不同：
# 入门 1 层 ≈ 纯棋型评估，专家 5 层 = 迭代加深到五层。
func _make_ai() -> AIBase:
	var ai := AdvancedAI.new()
	ai.search_depth = maxi(1, search_depth)
	ai.time_budget_ms = ai_time_budget_ms
	return ai


# ---------------- 计时 ----------------

func _reset_clock() -> void:
	_clock_running = false
	_clock_start_ms = 0
	_elapsed_ms = 0
	_shown_sec = -1


func _clock_start() -> void:
	if _clock_running:
		return
	_clock_running = true
	_clock_start_ms = Time.get_ticks_msec() - _elapsed_ms


func _clock_stop() -> void:
	if mode == Mode.ONLINE:
		# 联机时间以主机下发的值为准；客机别拿自己的单调钟覆盖
		_clock_running = false
		return
	if not _clock_running:
		return
	_elapsed_ms = Time.get_ticks_msec() - _clock_start_ms
	_clock_running = false


func elapsed_text() -> String:
	var total := int(_elapsed_ms / 1000)
	return "%02d:%02d" % [total / 60, total % 60]


# ---------------- 回合判断 ----------------

func human_color() -> int:
	if mode == Mode.ONLINE:
		return local_color
	return GameCore.WHITE if ai_is_black else GameCore.BLACK


func is_human_turn() -> bool:
	if not core.is_playing():
		return false
	match mode:
		Mode.PVP:
			return true
		Mode.PVE, Mode.ONLINE:
			return core.turn == human_color()
	return false


# 人类这一下能不能落：游戏在跑 + 轮到自己 + AI 不在思考 + 没有等待网络确认
func can_human_play() -> bool:
	if not is_human_turn():
		return false
	if _thinking or _thread != null:
		return false
	# 联机多一道闸：请求发出后到收到权威确认前拒绝连点，断线后也不再接受落子
	if mode == Mode.ONLINE:
		if _awaiting_ack or _net == null or not _net.is_linked():
			return false
	return true


func ai_color_name() -> String:
	return "黑" if ai_is_black else "白"


# ---------------- 输入 ----------------

func _on_cell_clicked(cell: Vector2i) -> void:
	if not can_human_play():
		return
	if not core.can_place(cell.x, cell.y):
		return
	if mode == Mode.ONLINE:
		_request_online_move(cell)
		return
	if core.history.is_empty():
		_clock_start()
	core.place(cell.x, cell.y)
	_after_move()


# 联机落子意图：主机自己落并广播，客机只发请求、等主机权威确认后才落。
func _request_online_move(cell: Vector2i) -> void:
	_seq += 1
	if is_host:
		if core.history.is_empty():
			_clock_start()
		core.place(cell.x, cell.y)
		_broadcast_move(cell, local_color, _seq)
		_after_move()
	else:
		_awaiting_ack = true
		_net.send(NetMsg.make(NetMsg.MOVE_REQ,
			{"x": cell.x, "y": cell.y, "seq": _seq}))
		_update_ui()


func _broadcast_move(cell: Vector2i, by: int, seq: int) -> void:
	if _net == null:
		return
	_net.send(NetMsg.make(NetMsg.MOVE, {
		"x": cell.x, "y": cell.y, "seq": seq,
		"by": by, "clock_ms": _elapsed_ms,
	}))


func _on_cell_hovered(_cell: Vector2i) -> void:
	_canvas.show_hover = can_human_play()


func _unhandled_input(event: InputEvent) -> void:
	if _picker != null and _picker.visible:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_R:
				_on_restart()
			KEY_U:
				_on_undo()
			KEY_ESCAPE:
				_on_back()


func _after_move(silent := false) -> void:
	_notice = ""
	if not silent:
		_play_move_sound()
	_canvas.queue_redraw()
	_update_ui()
	if not core.is_playing():
		_show_result()
	else:
		_maybe_start_ai()


# 黑子低沉、白子清亮，音高不同，闭着眼也听得出谁下的
func _play_move_sound() -> void:
	if core.history.is_empty():
		return
	var last := core.last_move()
	Sfx.play("place_black" if core.at(last.x, last.y) == GameCore.BLACK else "place_white")


# ---------------- AI 调度 ----------------

func _maybe_start_ai() -> void:
	if not core.is_playing():
		return
	if _thinking or _thread != null:
		return
	if mode == Mode.PVP or mode == Mode.ONLINE:
		return
	var is_ai := true
	if mode == Mode.PVE:
		is_ai = core.turn != human_color()
	if not is_ai:
		return
	var ai: AIBase = _ai_black if core.turn == GameCore.BLACK else _ai_white
	if ai == null:
		return

	if core.history.is_empty():
		_clock_start()
	_thinking = true
	_dots = 0
	_dot_timer = 0.0
	_think_start = Time.get_ticks_msec()
	_think_ready_at = 0
	_thread_move = Vector2i(-1, -1)
	_thread = Thread.new()
	_thread.start(_ai_worker.bind(ai, core.snapshot(), core.turn))
	_update_ui()


func _ai_worker(ai: AIBase, snapshot: Array, player: int) -> void:
	_thread_move = ai.get_next_move(snapshot, player)


func _process(delta: float) -> void:
	if _clock_running:
		_elapsed_ms = Time.get_ticks_msec() - _clock_start_ms
		var sec := int(_elapsed_ms / 1000)
		if sec != _shown_sec:
			_shown_sec = sec
			if is_instance_valid(_time_label):
				_time_label.text = elapsed_text()

	if _thread != null and not _thread.is_alive():
		_thread.wait_to_finish()
		_thread = null
		_think_ready_at = maxi(Time.get_ticks_msec(), _think_start + min_think_ms)

	if _thinking:
		if _thread == null and Time.get_ticks_msec() >= _think_ready_at:
			_apply_ai_move()
		else:
			_dot_timer += delta
			if _dot_timer >= 0.25:
				_dot_timer = 0.0
				_dots = (_dots + 1) % 4
				_update_ui()
		return

	_maybe_start_ai()


func _apply_ai_move() -> void:
	_thinking = false
	_dots = 0
	var mv := _thread_move
	var ai: AIBase = _ai_black if core.turn == GameCore.BLACK else _ai_white
	if ai is AdvancedAI:
		_last_ai_depth = (ai as AdvancedAI).last_depth
	if core.can_place(mv.x, mv.y):
		core.place(mv.x, mv.y)
	else:
		# 兜底：AI 没给出合法点也不能让对局卡死
		var fb := _first_empty()
		if fb.x >= 0:
			core.place(fb.x, fb.y)
	_after_move()


func _first_empty() -> Vector2i:
	for y in range(core.size):
		for x in range(core.size):
			if core.at(x, y) == GameCore.EMPTY:
				return Vector2i(x, y)
	return Vector2i(-1, -1)


func _stop_ai() -> void:
	if _thread != null:
		_thread.wait_to_finish()
		_thread = null
	_thinking = false
	_dots = 0


# ---------------- 按钮 ----------------

func _on_undo() -> void:
	if mode == Mode.ONLINE:
		_request_undo()
		return
	_stop_ai()
	_set_result_visible(false)
	if not core.undo():
		_update_ui()
		return
	# 人机模式：撤到"轮到人类"为止（通常撤两步）
	if mode == Mode.PVE and core.turn != human_color():
		core.undo()
	if core.is_playing() and _elapsed_ms > 0:
		_clock_start()
	_canvas.queue_redraw()
	_update_ui()


func _on_restart() -> void:
	if mode == Mode.ONLINE:
		_request_restart()
		return
	_stop_ai()
	core.reset()
	_reset_clock()
	_last_ai_depth = 0
	_set_result_visible(false)
	_canvas.queue_redraw()
	_update_ui()
	_maybe_start_ai()


func _on_back() -> void:
	if _picker != null and _picker.visible:
		_picker.close()
		return
	if _confirm != null and _confirm.visible:
		_confirm.hide()
	_stop_ai()
	_clock_stop()
	if mode == Mode.ONLINE and _net != null:
		_net.send_bye("离开对局")
		_net.poll()   # 立刻把 BYE 刷出去，再关连接
		_net.close()
	return_to_menu.emit()


func _on_resign() -> void:
	if mode != Mode.ONLINE or _net == null or not _net.is_linked():
		return
	if not core.is_playing():
		return
	_net.send(NetMsg.make(NetMsg.RESIGN, {"by": local_color}))



# ================= 联机权威同步 =================
# 主机是唯一裁判：落子由主机验证后广播，客机收确认重放；
# 悔棋/重开需对方同意，同意后由主机执行并广播全量状态。

func _on_net_message(_from_id: int, msg: Dictionary) -> void:
	if mode != Mode.ONLINE:
		return
	match NetMsg.type_of(msg):
		NetMsg.MOVE_REQ: _handle_move_req(msg)
		NetMsg.MOVE: _handle_move(msg)
		NetMsg.MOVE_REJECT: _handle_move_reject(msg)
		NetMsg.UNDO_REQ: _handle_undo_req(msg)
		NetMsg.UNDO_ACK: _handle_undo_ack(msg)
		NetMsg.RESTART_REQ: _handle_restart_req(msg)
		NetMsg.RESTART_ACK: _handle_restart_ack(msg)
		NetMsg.RESIGN: _handle_resign(msg)
		NetMsg.SYNC_STATE: _handle_sync_state(msg)


func _on_net_disconnected(reason: String) -> void:
	if mode != Mode.ONLINE:
		return
	_disconnect_reason = reason
	_awaiting_ack = false
	_clock_stop()
	_update_ui()


# 主机裁定客机的落子意图
func _handle_move_req(msg: Dictionary) -> void:
	if not is_host or _net == null:
		return
	var x := int(msg.get("x", -1))
	var y := int(msg.get("y", -1))
	var seq := int(msg.get("seq", -1))
	var guest_color := GameCore.opponent(local_color)
	if not core.is_playing() or core.turn != guest_color:
		_reject_move(seq, "现在不是你的回合")
		return
	if not core.can_place(x, y):
		_reject_move(seq, "该位置不能落子")
		return
	if core.history.is_empty():
		_clock_start()
	core.place(x, y)
	# 序号只能由主机分配：客机请求里的 seq 只是请求标识，不能拿来当权威序号，
	# 否则两端各自从 1 起算，客机收完首手后会把主机下发的同号次手当重复包丢掉。
	_seq += 1
	_broadcast_move(Vector2i(x, y), guest_color, _seq)
	_after_move()


func _reject_move(seq: int, reason: String) -> void:
	if _net != null:
		_net.send(NetMsg.make(NetMsg.MOVE_REJECT, {"seq": seq, "reason": reason}))


# 客机收到权威确认后重放；序号去重，失步则请求全量同步
func _handle_move(msg: Dictionary) -> void:
	if is_host:
		return
	var x := int(msg.get("x", -1))
	var y := int(msg.get("y", -1))
	var seq := int(msg.get("seq", -1))
	if seq <= _last_applied_seq:
		return
	if not core.can_place(x, y):
		_net.send(NetMsg.make(NetMsg.SYNC_STATE, {"request": true}))
		return
	_last_applied_seq = seq
	_awaiting_ack = false
	_peer_clock_ms = int(msg.get("clock_ms", _elapsed_ms))
	_elapsed_ms = _peer_clock_ms
	_clock_start()   # 用主机时间校准后继续走，避免两端单调钟长期漂移
	core.place(x, y)
	_after_move()


func _handle_move_reject(msg: Dictionary) -> void:
	if is_host:
		return
	_awaiting_ack = false
	_notice = "落子被拒：%s" % str(msg.get("reason", "未知原因"))
	_update_ui()


func _request_undo() -> void:
	if _net == null or not _net.is_linked() or core.history.is_empty():
		return
	_net.send(NetMsg.make(NetMsg.UNDO_REQ, {"by": local_color}))


func _request_restart() -> void:
	if _net == null or not _net.is_linked():
		return
	_net.send(NetMsg.make(NetMsg.RESTART_REQ, {"by": local_color}))


func _handle_undo_req(msg: Dictionary) -> void:
	var by := int(msg.get("by", 0))
	_ask_confirm("悔棋请求", "%s 请求悔棋，是否同意？" % _color_name(by), "undo", by)


func _handle_undo_ack(msg: Dictionary) -> void:
	if not bool(msg.get("agree", false)):
		_notice = "对方拒绝悔棋"
		_update_ui()
		return
	if is_host:
		# 主机是请求方，同意方回执后由主机执行并广播
		_execute_undo(local_color)
	# 客机不私自改盘，等主机的 SYNC_STATE


func _handle_restart_req(msg: Dictionary) -> void:
	var by := int(msg.get("by", 0))
	_ask_confirm("重开请求", "%s 请求重新开始，是否同意？" % _color_name(by), "restart", by)


func _handle_restart_ack(msg: Dictionary) -> void:
	if not bool(msg.get("agree", false)):
		_notice = "对方拒绝重开"
		_update_ui()
		return
	if is_host:
		_execute_restart()


# 认输交给主机裁定；主机直接改 state 并广播，不走落子音效
func _handle_resign(msg: Dictionary) -> void:
	if not is_host:
		return
	var by := int(msg.get("by", 0))
	var winner := GameCore.opponent(by)
	core.state = GameCore.State.BLACK_WIN if winner == GameCore.BLACK else GameCore.State.WHITE_WIN
	_broadcast_sync_state()
	_after_sync()


func _handle_sync_state(msg: Dictionary) -> void:
	if is_host:
		return
	if bool(msg.get("request", false)):
		return
	_apply_sync_payload(msg)
	_after_sync()


func _ask_confirm(title: String, text: String, action: String, by: int) -> void:
	if _confirm != null and is_instance_valid(_confirm):
		_confirm.hide()   # 先释放 exclusive 窗口，否则同进程两个棋盘会互相顶掉
		_confirm.queue_free()
	_confirm = ConfirmationDialog.new()
	_confirm.theme = Ui.theme
	_confirm.title = title
	_confirm.dialog_text = text
	add_child(_confirm)
	_confirm.confirmed.connect(_on_confirm_yes.bind(action, by))
	_confirm.canceled.connect(_on_confirm_no.bind(action, by))
	_confirm.popup_centered()


func _on_confirm_yes(action: String, by: int) -> void:
	if _confirm != null and is_instance_valid(_confirm):
		_confirm.hide()
	if _net == null:
		return
	if action == "undo":
		_net.send(NetMsg.make(NetMsg.UNDO_ACK, {"agree": true, "by": local_color}))
		if is_host:
			_execute_undo(by)   # by 是请求方，撤到他那一回合
	elif action == "restart":
		_net.send(NetMsg.make(NetMsg.RESTART_ACK, {"agree": true, "by": local_color}))
		if is_host:
			_execute_restart()


func _on_confirm_no(action: String, by: int) -> void:
	if _confirm != null and is_instance_valid(_confirm):
		_confirm.hide()
	if _net == null:
		return
	var kind := NetMsg.UNDO_ACK if action == "undo" else NetMsg.RESTART_ACK
	_net.send(NetMsg.make(kind, {"agree": false, "by": local_color}))


# 悔棋：撤掉对方最后一手和自己最后一手（各一步），让请求方重新落子
func _execute_undo(requester: int) -> void:
	if core.history.is_empty():
		return
	var last_rec: Dictionary = core.history.back()
	var last_stone := int(last_rec["stone"])
	var steps := 2 if last_stone != requester and core.history.size() >= 2 else 1
	for i in range(steps):
		core.undo()
	_broadcast_sync_state()
	_after_sync()


func _execute_restart() -> void:
	core.reset()
	_reset_clock()
	_seq = 0
	_last_applied_seq = 0
	_peer_clock_ms = 0
	_awaiting_ack = false
	_notice = ""
	_set_result_visible(false)
	_broadcast_sync_state()
	_after_sync()


func _broadcast_sync_state() -> void:
	if _net == null:
		return
	var cells: Array = []
	for v in core.flat_snapshot():
		cells.append(int(v))
	var hist: Array = []
	for rec in core.history:
		hist.append({
			"idx": int(rec["idx"]), "x": int(rec["x"]), "y": int(rec["y"]),
			"stone": int(rec["stone"]), "state_before": int(rec["state_before"]),
		})
	var wl: Array = []
	for p in core.win_line:
		wl.append([int(p.x), int(p.y)])
	_net.send(NetMsg.make(NetMsg.SYNC_STATE, {
		"cells": cells, "turn": core.turn, "state": core.state,
		"history": hist, "win_line": wl,
		"seq": _seq, "clock_ms": _elapsed_ms,
	}))


func _apply_sync_payload(msg: Dictionary) -> void:
	var cells: Array = msg.get("cells", [])
	if cells.size() != core.size * core.size:
		return
	core.cells = PackedByteArray()
	core.cells.resize(cells.size())
	for i in range(cells.size()):
		core.cells[i] = int(cells[i])
	var hist: Array = []
	for r in msg.get("history", []):
		if r is Dictionary:
			hist.append({
				"idx": int(r.get("idx", 0)), "x": int(r.get("x", 0)),
				"y": int(r.get("y", 0)), "stone": int(r.get("stone", 1)),
				"state_before": int(r.get("state_before", 0)),
			})
	core.history = hist
	core.turn = int(msg.get("turn", GameCore.BLACK))
	core.state = int(msg.get("state", GameCore.State.PLAYING))
	var wl: Array = []
	for p in msg.get("win_line", []):
		if p is Array and p.size() >= 2:
			wl.append(Vector2i(int(p[0]), int(p[1])))
	core.win_line = wl
	_seq = int(msg.get("seq", _seq))
	_last_applied_seq = _seq
	_awaiting_ack = false
	_peer_clock_ms = int(msg.get("clock_ms", _elapsed_ms))
	_elapsed_ms = _peer_clock_ms
	_clock_start()


func _after_sync() -> void:
	_notice = ""
	_canvas.queue_redraw()
	_update_ui()
	if core.is_playing():
		# 悔棋 / 重开把状态从结算拉回对局时，必须收起结算层、遮罩和大字，
		# 否则主机与客机都会残留上一局的胜负弹窗（重开虽在 _execute_restart 里关过，
		# 悔棋路径没有，统一在这里收口）。
		_set_result_visible(false)
	else:
		_show_result()


func _color_name(c: int) -> String:
	return "黑方" if c == GameCore.BLACK else "白方"


func _open_theme_picker() -> void:
	if _picker != null:
		_picker.open()


func _exit_tree() -> void:
	_stop_ai()


# ---------------- 界面刷新 ----------------

func _update_ui() -> void:
	_mode_label.text = _mode_text()
	_status_label.text = _status_text()
	_time_label.text = elapsed_text()
	_move_label.text = "%d 手" % core.move_count()
	_depth_label.text = _depth_text()
	_undo_btn.disabled = core.history.is_empty() or _thinking or (mode == Mode.ONLINE and _awaiting_ack)
	_restart_btn.disabled = mode == Mode.ONLINE and _awaiting_ack
	if is_instance_valid(_resign_btn):
		_resign_btn.visible = mode == Mode.ONLINE
		_resign_btn.disabled = not core.is_playing() or (mode == Mode.ONLINE and
			(_net == null or not _net.is_linked()))
	if mode == Mode.ONLINE:
		if _disconnect_reason != "":
			_hint.text = "连接已断开：%s。可返回菜单。" % _disconnect_reason
		elif _awaiting_ack:
			_hint.text = "已落子，等待对方确认…"
		else:
			_hint.text = "联机对战：R 请求重开、U 请求悔棋、Esc 返回。"
	else:
		_hint.text = "点棋盘落子。R 重开、U 悔棋、Esc 返回菜单。"


func _depth_text() -> String:
	if mode == Mode.PVP or mode == Mode.ONLINE:
		return "—"
	return "%d 层" % _last_ai_depth if _last_ai_depth > 0 else "—"


func _mode_text() -> String:
	var diff_name := Difficulty.name_of(difficulty)
	match mode:
		Mode.PVP:
			return "双人对战"
		Mode.PVE:
			var who := "黑" if not ai_is_black else "白"
			return "人机对战 · 你执%s · %s" % [who, diff_name]
		Mode.EVE:
			return "AI 对战 · %s" % diff_name
		Mode.ONLINE:
			return "联机对战 · 你执%s · 对手 %s" % [_color_name(local_color), remote_label]
	return ""


func _status_text() -> String:
	if mode == Mode.ONLINE:
		if _disconnect_reason != "":
			return "连接已断开"
		if _notice != "":
			return _notice
		if not core.is_playing():
			return "对局结束"
		if _awaiting_ack:
			return "等待对方落子…"
		if core.turn == local_color:
			return "轮到你（%s）" % _color_name(local_color)
		return "等待对方（%s）落子" % _color_name(core.turn)
	if not core.is_playing():
		return "对局结束"
	if _thinking:
		return "AI 思考中" + ".".repeat(_dots)
	if mode == Mode.PVP:
		return "轮到%s方" % ("黑" if core.turn == GameCore.BLACK else "白")
	if mode == Mode.EVE:
		return "AI 对战中"
	return "轮到你（%s）" % ("黑" if core.turn == GameCore.BLACK else "白")


func _set_result_visible(v: bool) -> void:
	_result.visible = v
	if is_instance_valid(_dim):
		_dim.visible = v
	if is_instance_valid(_big_char):
		_big_char.visible = v and _big_char.text != ""


# 结算大字：从玩家角度给一个字。观战/双人没有"我方"，用"胜"表示有人赢了
func _big_char_text() -> String:
	if core.state == GameCore.State.DRAW:
		return "平"
	if core.state != GameCore.State.BLACK_WIN and core.state != GameCore.State.WHITE_WIN:
		return ""
	if mode != Mode.PVE and mode != Mode.ONLINE:
		return "胜"
	var winner := GameCore.BLACK if core.state == GameCore.State.BLACK_WIN else GameCore.WHITE
	return "胜" if winner == human_color() else "负"


func _big_char_color() -> Color:
	match _big_char.text:
		"胜":
			return Ui.color("accent")
		"负":
			return Ui.color("muted")
	return Ui.color("text")


# 字号按格算：行书字形在 em 方框里偏小（约占 0.67），9.2 格字号 → 字面约 6.2 格高、7 格宽，正好卡在要求内
func _update_big_char_font() -> void:
	if not is_instance_valid(_big_char):
		return
	var c: float = _canvas.cell_size()
	if c <= 1.0:
		c = 40.0
	_big_char.add_theme_font_size_override("font_size", int(c * 9.2))


func _show_result() -> void:
	_clock_stop()
	var who := ""
	match core.state:
		GameCore.State.BLACK_WIN:
			who = "黑方获胜"
		GameCore.State.WHITE_WIN:
			who = "白方获胜"
		GameCore.State.DRAW:
			who = "平局"
	if (mode == Mode.PVE or mode == Mode.ONLINE) and (core.state == GameCore.State.BLACK_WIN or core.state == GameCore.State.WHITE_WIN):
		var winner_color := GameCore.BLACK if core.state == GameCore.State.BLACK_WIN else GameCore.WHITE
		var you_won := winner_color == human_color()
		if mode == Mode.PVE:
			who += "（%s）" % ("你赢了" if you_won else "AI 赢了")
		else:
			who += "（%s）" % ("你赢了" if you_won else "你输了")
	_result_title.text = who
	_result_detail.text = "共 %d 手 · 用时 %s" % [core.move_count(), elapsed_text()]
	_big_char.text = _big_char_text()
	_big_char.add_theme_color_override("font_color", _big_char_color())
	_update_big_char_font()
	match _big_char.text:
		"胜":
			Sfx.play("win")
		"负":
			Sfx.play("lose")
		"平":
			Sfx.play("draw")
	_set_result_visible(true)
	_update_ui()
