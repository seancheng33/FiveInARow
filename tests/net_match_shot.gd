extends Node
# 联机对局 GUI 验收：真实窗口渲染联机棋盘，检查布局、状态栏与结算层。
# 用两个回环 NetPeer 驱动真实 Board，房主棋盘可见、客机棋盘隐藏（仅做对手）。
const OUT_DIR := "res://tests/shots/"

var logf: FileAccess
var host_peer: NetPeer = null
var guest_peer: NetPeer = null
var hb: Node = null
var gb: Node = null


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	logf = FileAccess.open("res://tests/net_match_gui.log", FileAccess.WRITE)
	log_line("=== NET MATCH GUI START ===")
	log_line("viewport=%s" % str(get_viewport().get_visible_rect().size))

	host_peer = NetPeer.new()
	guest_peer = NetPeer.new()
	host_peer.create_host(17691, "房主")
	guest_peer.join_host("127.0.0.1", 17691, "客人")
	await spin(80)
	log_line("linked=%s/%s" % [str(host_peer.is_linked()), str(guest_peer.is_linked())])

	var sc := load("res://scenes/board.tscn") as PackedScene
	hb = sc.instantiate()
	gb = sc.instantiate()
	hb.configure_online(host_peer, true, GameCore.BLACK)
	gb.configure_online(guest_peer, false, GameCore.WHITE)
	add_child(hb)
	add_child(gb)
	gb.visible = false
	await get_tree().process_frame
	await get_tree().process_frame

	var vp := get_viewport().get_visible_rect()
	for path in ["%Canvas", "%ModeLabel", "%StatusLabel", "%TimeLabel", "%MoveLabel",
		"%ResignButton", "%UndoButton", "%RestartButton", "%ThemeButton", "%BackButton"]:
		var n := hb.get_node_or_null(path) as Control
		if n == null:
			log_line("MISSING %s" % path)
			continue
		var r := n.get_global_rect()
		var inside := r.position.x >= -1 and r.position.y >= -1 \
			and r.end.x <= vp.size.x + 1 and r.end.y <= vp.size.y + 1
		log_line("%s rect=%s inside=%s" % [path, str(r), str(inside)])

	# 走三手：黑(7,7) 白(8,8) 黑(6,6)
	hb._on_cell_clicked(Vector2i(7, 7))
	await spin(15)
	gb._on_cell_clicked(Vector2i(8, 8))
	await spin(15)
	hb._on_cell_clicked(Vector2i(6, 6))
	await spin(15)
	log_line("moves=%d/%d status=%s mode=%s resign=%s" % [
		hb.core.move_count(), gb.core.move_count(),
		hb.get_node("%StatusLabel").text, hb.get_node("%ModeLabel").text,
		str(hb.get_node("%ResignButton").visible)])
	await shot("m1_online_board")

	# 补齐黑方斜线五连：(3,3)(4,4)(5,5)(6,6)(7,7)
	var whites := [Vector2i(0, 0), Vector2i(0, 1), Vector2i(0, 2)]
	var blacks := [Vector2i(5, 5), Vector2i(4, 4), Vector2i(3, 3)]
	for i in range(3):
		gb._on_cell_clicked(whites[i])
		await spin(12)
		hb._on_cell_clicked(blacks[i])
		await spin(12)
	log_line("result hb=%d gb=%d big=%s title=%s" % [
		hb.core.state, gb.core.state, hb._big_char.text, hb._result_title.text])
	await shot("m2_online_result")
	await finish()


func spin(frames: int) -> void:
	for i in range(frames):
		if host_peer != null:
			host_peer.poll()
		if guest_peer != null:
			guest_peer.poll()
		await get_tree().process_frame


func shot(name: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(OUT_DIR + name + ".png")
	log_line("SHOT> %s %s" % [name, str(img.get_size())])


func log_line(s: String) -> void:
	print(s)
	if logf:
		logf.store_line(s)
		logf.flush()


func finish() -> void:
	log_line("=== NET MATCH GUI END ===")
	if logf:
		logf.close()
	host_peer.close()
	guest_peer.close()
	get_tree().quit(0)
