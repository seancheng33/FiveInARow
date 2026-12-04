extends Node
# 联机大厅 GUI 截图验收：真实窗口渲染大厅，检查布局不越界、控件齐全。
# 键盘/代码驱动，不依赖鼠标命中。

const OUT_DIR := "res://tests/shots/"

var logf: FileAccess


func _ready() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUT_DIR))
	logf = FileAccess.open("res://tests/lobby_gui.log", FileAccess.WRITE)
	log_line("=== LOBBY GUI START ===")
	log_line("viewport=%s" % str(get_viewport().get_visible_rect().size))
	var scene: Node = load("res://main_scene.tscn").instantiate()
	add_child(scene)
	await get_tree().process_frame
	await get_tree().process_frame
	var menu = scene.get_node("MainMenu")

	# 打开联机大厅
	menu._on_pvp()
	await get_tree().process_frame
	var lobby: Control = menu._lobby
	log_line("lobby visible=%s" % str(lobby != null and lobby.visible))
	if lobby == null:
		log_line("FATAL: lobby null")
		await finish()
		return

	# 记录关键控件的全局矩形，检查是否在视口内
	var vp := get_viewport().get_visible_rect()
	for path in ["%NameEdit", "%IpEdit", "%PortEdit", "%HostButton", "%JoinButton",
		"%StatusLabel", "%HintLabel", "%BackButton"]:
		var n := lobby.get_node_or_null(path) as Control
		if n == null:
			log_line("MISSING %s" % path)
			continue
		var r := n.get_global_rect()
		var inside := r.position.x >= -1 and r.position.y >= -1 \
			and r.end.x <= vp.size.x + 1 and r.end.y <= vp.size.y + 1
		log_line("%s rect=%s inside=%s" % [path, str(r), str(inside)])

	await shot("l1_lobby")

	# 模拟填 IP 并点加入（连一个必然失败的地址，验证状态提示与按钮锁定）
	lobby._ip_edit.text = "127.0.0.1"
	lobby._port_edit.text = "17699"
	lobby._on_join()
	await get_tree().process_frame
	log_line("after join: status=%s host_disabled=%s join_disabled=%s" % [
		lobby._status.text, str(lobby._host_btn.disabled), str(lobby._join_btn.disabled)])
	await shot("l2_connecting")

	# 返回
	lobby._on_back()
	await get_tree().process_frame
	log_line("after back: menu_visible=%s lobby=%s" % [
		str(menu._menu_box.visible), str(menu._lobby == null)])
	await shot("l3_back")
	await finish()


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
	log_line("=== LOBBY GUI END ===")
	if logf:
		logf.close()
	get_tree().quit(0)
