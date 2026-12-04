extends Node
# P2 联机对局回环测试：同一进程造 host/guest 两个 NetPeer + 两个真实 Board，
# 走真实 ENet 回环验证权威落子、回合守卫、悔棋协商、重开、认输、结算视角与断线。
# 运行: godot --headless --path . res://tests/net_match_probe.tscn

var total := 0
var passed := 0
var failed := 0
var failed_names := []

const PORT := 17671

var host_peer: NetPeer = null
var guest_peer: NetPeer = null
var hb: Node = null   # 房主棋盘（执黑）
var gb: Node = null   # 客机棋盘（执白）


func _ready() -> void:
	print("=== NET MATCH PROBE START ===")
	await _setup()
	await _test_turn_and_move()
	await _test_guard()
	await _test_undo()
	await _test_restart()
	await _test_resign_and_result()
	await _test_disconnect()
	print("")
	print("=== MATCH SUMMARY: passed=%d / total=%d, failed=%d ===" % [passed, total, failed])
	for n in failed_names:
		print("  FAILED -> %s" % n)
	if host_peer != null:
		host_peer.close()
	if guest_peer != null:
		guest_peer.close()
	if hb != null and is_instance_valid(hb):
		hb.queue_free()
	if gb != null and is_instance_valid(gb):
		gb.queue_free()
	await get_tree().process_frame
	get_tree().quit(1 if failed > 0 else 0)


func check(name: String, cond: bool, detail: String = "") -> void:
	total += 1
	if cond:
		passed += 1
		print("  [PASS] %s" % name)
	else:
		failed += 1
		var line := name if detail == "" else "%s | %s" % [name, detail]
		failed_names.append(line)
		print("  [FAIL] %s" % line)


func check_eq(name: String, actual, expected) -> void:
	check(name, actual == expected, "expected=%s actual=%s" % [str(expected), str(actual)])


# 驱动两个连接实例若干帧；autoload Net 的 peer 是独立的，不会被这里影响
func spin(frames: int) -> void:
	for i in range(frames):
		if host_peer != null:
			host_peer.poll()
		if guest_peer != null:
			guest_peer.poll()
		await get_tree().process_frame


func _setup() -> void:
	print("[m1] 会话搭建与颜色分配")
	host_peer = NetPeer.new()
	guest_peer = NetPeer.new()
	check_eq("房主建服", host_peer.create_host(PORT, "房主"), OK)
	check_eq("客机入服", guest_peer.join_host("127.0.0.1", PORT, "客人"), OK)
	await spin(80)
	check("握手完成", host_peer.is_linked() and guest_peer.is_linked())

	var scene := load("res://scenes/board.tscn") as PackedScene
	hb = scene.instantiate()
	gb = scene.instantiate()
	hb.configure_online(host_peer, true, GameCore.BLACK)
	gb.configure_online(guest_peer, false, GameCore.WHITE)
	add_child(hb)
	add_child(gb)
	await get_tree().process_frame
	check("房主执黑先手", hb.is_host and hb.local_color == GameCore.BLACK)
	check("客机执白后手", not gb.is_host and gb.local_color == GameCore.WHITE)
	check("联机显示认输按钮", hb.get_node("%ResignButton").visible)
	check("联机模式标签带对手名", hb.get_node("%ModeLabel").text.contains("客人"),
		hb.get_node("%ModeLabel").text)
	check("联机侧栏无 AI 层数", hb.get_node("%DepthLabel").text == "—")
	check("联机不创建 AI", hb._ai_black == null and hb._ai_white == null)


func _test_turn_and_move() -> void:
	print("[m2] 主机权威落子")
	# 房主先手 (7,7)，必须同步到客机
	hb._on_cell_clicked(Vector2i(7, 7))
	await spin(20)
	check_eq("房主首手落子", hb.core.move_count(), 1)
	check_eq("客机收到首手", gb.core.move_count(), 1)
	check_eq("首手颜色为黑", gb.core.at(7, 7), GameCore.BLACK)
	check("首手后轮到白", hb.core.turn == GameCore.WHITE and gb.core.turn == GameCore.WHITE)

	# 客机提交落子意图，主机裁定后广播
	gb._on_cell_clicked(Vector2i(8, 8))
	await spin(20)
	check_eq("客机次手生效", gb.core.move_count(), 2)
	check_eq("主机确认次手", hb.core.move_count(), 2)
	check_eq("次手颜色为白", hb.core.at(8, 8), GameCore.WHITE)
	check("两端回合一致", hb.core.turn == gb.core.turn)


func _test_guard() -> void:
	print("[m3] 回合守卫与连点")
	# 现在轮到黑（房主），客机点击必须无效
	gb._on_cell_clicked(Vector2i(9, 9))
	await spin(10)
	check_eq("非己方回合点击无效", gb.core.move_count(), 2)

	# 房主连点两次，回合守卫保证只落一子
	hb._on_cell_clicked(Vector2i(6, 6))
	hb._on_cell_clicked(Vector2i(5, 5))
	await spin(20)
	check_eq("房主连点只落一子", hb.core.move_count(), 3)
	check_eq("客机同步第三手", gb.core.move_count(), 3)

	# 客机在自己回合连点两次，_awaiting_ack 挡住第二次
	gb._on_cell_clicked(Vector2i(9, 9))
	gb._on_cell_clicked(Vector2i(10, 10))
	await spin(20)
	check_eq("客机连点只落一子", gb.core.move_count(), 4)
	check_eq("主机确认客机一手", hb.core.move_count(), 4)
	check_eq("两端棋盘完全一致", hb.core.cells, gb.core.cells)


func _test_undo() -> void:
	print("[m4] 悔棋协商")
	# 4 手：B(7,7) W(8,8) B(6,6) W(9,9)，轮到黑。
	# 客机请求悔棋（最后一步是自己的白子）→ 主机同意 → 撤 1 步。
	gb._on_undo()
	await spin(10)
	check("主机收到悔棋请求", hb._confirm != null and hb._confirm.visible)
	hb._on_confirm_yes("undo", GameCore.WHITE)
	await spin(20)
	check_eq("客机请求撤 1 步", hb.core.move_count(), 3)
	check_eq("客机同步 3 手", gb.core.move_count(), 3)
	check("撤后轮到客机", hb.core.turn == GameCore.WHITE)
	check("两端悔棋后一致", hb.core.cells == gb.core.cells)

	# 客机再落一手，主机请求悔棋（最后一步是客机的白子）→ 撤 2 步
	gb._on_cell_clicked(Vector2i(10, 10))
	await spin(20)
	check_eq("恢复 4 手", hb.core.move_count(), 4)
	hb._on_undo()
	await spin(10)
	check("客机收到悔棋请求", gb._confirm != null and gb._confirm.visible)
	gb._on_confirm_yes("undo", GameCore.BLACK)
	await spin(20)
	check_eq("主机请求撤 2 步", hb.core.move_count(), 2)
	check_eq("客机同步 2 手", gb.core.move_count(), 2)
	check("撤后轮到主机", hb.core.turn == GameCore.BLACK)

	# 对方拒绝悔棋 → 棋盘不动，请求方收到提示
	gb._on_undo()
	await spin(10)
	hb._on_confirm_no("undo", GameCore.BLACK)
	await spin(20)
	check_eq("拒绝悔棋后棋盘不变", hb.core.move_count(), 2)
	check("拒绝提示透传", gb._notice.contains("拒绝"), gb._notice)


func _test_restart() -> void:
	print("[m5] 重开协商")
	hb._on_cell_clicked(Vector2i(7, 7))
	await spin(15)
	gb._on_cell_clicked(Vector2i(8, 8))
	await spin(15)
	check_eq("重开前 2 手", hb.core.move_count(), 2)

	gb._on_restart()
	await spin(10)
	check("主机收到重开请求", hb._confirm != null)
	hb._on_confirm_yes("restart", GameCore.WHITE)
	await spin(20)
	check_eq("重开后主机空盘", hb.core.move_count(), 0)
	check_eq("重开后客机空盘", gb.core.move_count(), 0)
	check("重开后黑先手", hb.core.turn == GameCore.BLACK)
	check("重开收起结算面板", hb._result.visible == false and gb._result.visible == false)


func _test_resign_and_result() -> void:
	print("[m6] 五连结算与认输视角")
	var blacks := [Vector2i(3, 7), Vector2i(4, 7), Vector2i(5, 7), Vector2i(6, 7), Vector2i(7, 7)]
	var whites := [Vector2i(0, 0), Vector2i(0, 1), Vector2i(0, 2), Vector2i(0, 3)]
	for i in range(5):
		hb._on_cell_clicked(blacks[i])
		await spin(12)
		if i < 4:
			gb._on_cell_clicked(whites[i])
			await spin(12)
	check_eq("房主五连判胜", hb.core.state, GameCore.State.BLACK_WIN)
	check_eq("客机同步胜负", gb.core.state, GameCore.State.BLACK_WIN)
	check("两端结算面板弹出", hb._result.visible and gb._result.visible)
	check_eq("房主大字胜", hb._big_char.text, "胜")
	check_eq("客机大字负", gb._big_char.text, "负")
	check("房主标题带你赢了", hb._result_title.text.contains("你赢了"), hb._result_title.text)
	check("客机标题带你输了", gb._result_title.text.contains("你输了"), gb._result_title.text)
	check("结算详情含用时", hb._result_detail.text.contains("用时"))

	# 协商重开后，客机认输 → 两端都应判白胜
	gb._on_restart()
	await spin(10)
	hb._on_confirm_yes("restart", GameCore.WHITE)
	await spin(20)
	# 先落两手，让认输结算后 history 非空，才能验证"胜后悔棋"路径
	hb._on_cell_clicked(Vector2i(2, 2))
	await spin(12)
	gb._on_cell_clicked(Vector2i(3, 3))
	await spin(12)
	gb._on_resign()
	await spin(20)
	# 客机执白认输 → 执黑的房主获胜（BLACK_WIN）
	check_eq("认输后主机判黑胜", hb.core.state, GameCore.State.BLACK_WIN)
	check_eq("认输后客机同步", gb.core.state, GameCore.State.BLACK_WIN)
	check_eq("认输方大字负", gb._big_char.text, "负")
	check_eq("对方大字胜", hb._big_char.text, "胜")

	# 回归：结算后悔棋，胜负弹窗 / 遮罩 / 大字都必须收起（主机与客机两端）
	# 用认输后的结算态直接验：主机请求悔棋 → 客机同意 → 撤子回到 PLAYING。
	check("悔棋前两端结算面板可见", hb._result.visible and gb._result.visible)
	hb._on_undo()
	await spin(10)
	check("客机收到结算后悔棋请求", gb._confirm != null and gb._confirm.visible)
	gb._on_confirm_yes("undo", GameCore.BLACK)
	await spin(20)
	check("结算后悔棋恢复对局", hb.core.is_playing() and gb.core.is_playing())
	check("主机结算面板收起", hb._result.visible == false)
	check("客机结算面板收起", gb._result.visible == false)
	check("主机大字收起", hb._big_char.visible == false)
	check("客机大字收起", gb._big_char.visible == false)
	check("主机遮罩收起", hb._dim.visible == false)
	check("客机遮罩收起", gb._dim.visible == false)


func _test_disconnect() -> void:
	print("[m7] 断线处理")
	host_peer.send_bye("测试断开")
	await spin(20)
	check("客机检测到断线", gb._disconnect_reason != "", gb._disconnect_reason)
	check("断线状态有提示", gb.get_node("%StatusLabel").text.contains("断开"),
		gb.get_node("%StatusLabel").text)
	check("断线后拒绝落子", not gb.can_human_play())
