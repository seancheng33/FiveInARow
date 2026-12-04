extends Node
# 连接层回环测试：同一进程造 host/guest 两个 NetPeer，走真实 ENet 回环。
# 运行: godot --headless --path . res://tests/net_probe.tscn
# 覆盖：建服、握手、昵称交换、双向消息、PING/PONG、BYE 断开、超时、端口冲突、坏包免疫。

var total := 0
var passed := 0
var failed := 0
var failed_names := []

const PORT := 17661
const PORT_BUSY := 17662
const PORT_TIMEOUT := 17663


func _ready() -> void:
	print("=== NET PROBE START ===")
	_test_messages()
	await _test_handshake_and_chat()
	await _test_bye()
	await _test_bad_address_timeout()
	_test_port_conflict()
	_test_parse_resilience()
	print("")
	print("=== NET SUMMARY: passed=%d / total=%d, failed=%d ===" % [passed, total, failed])
	for n in failed_names:
		print("  FAILED -> %s" % n)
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


# 驱动两个实例若干帧
func spin(a: NetPeer, b: NetPeer, frames: int) -> void:
	for i in range(frames):
		a.poll()
		b.poll()
		OS.delay_msec(8)


func spin_one(p: NetPeer, frames: int) -> void:
	for i in range(frames):
		p.poll()
		OS.delay_msec(8)


# ---------------- 1. 消息编解码 ----------------
func _test_messages() -> void:
	print("[net1] 消息协议")
	var m := NetMsg.make(NetMsg.MOVE, {"x": 7, "y": 8})
	check("make 带类型", NetMsg.type_of(m) == NetMsg.MOVE)
	check("make 带协议版本", NetMsg.is_protocol_ok(m))
	var buf := NetMsg.encode(m)
	var back: Dictionary = NetMsg.decode(buf)
	check_eq("解码后类型一致", NetMsg.type_of(back), NetMsg.MOVE)
	check_eq("解码后字段一致", int(back.get("x", -1)), 7)
	check("协议版本不符被拒", not NetMsg.is_protocol_ok({"t": "x", "v": 99}))
	check("空包解码为空字典", NetMsg.decode(PackedByteArray()).is_empty())


# ---------------- 2. 握手 + 双向消息 + 心跳 ----------------
func _test_handshake_and_chat() -> void:
	print("[net2] 回环握手与消息")
	var host := NetPeer.new()
	var guest := NetPeer.new()
	host.ping_interval_ms = 100
	guest.ping_interval_ms = 100

	check_eq("房主建服成功", host.create_host(PORT, "房主"), OK)
	check_eq("房主状态 HOSTING", host.status, NetPeer.Status.HOSTING)
	check_eq("客机发起连接成功", guest.join_host("127.0.0.1", PORT, "客人"), OK)
	check_eq("客机状态 CONNECTING", guest.status, NetPeer.Status.CONNECTING)

	var hc := [0]
	var gc := [0]
	host.connected.connect(func(_id, _n): hc[0] += 1)
	guest.connected.connect(func(_id, _n): gc[0] += 1)

	spin(host, guest, 80)
	check("握手后房主 CONNECTED", host.status == NetPeer.Status.CONNECTED,
		"status=%d err=%s" % [host.status, host.last_error])
	check("握手后客机 CONNECTED", guest.status == NetPeer.Status.CONNECTED,
		"status=%d err=%s" % [guest.status, guest.last_error])
	check_eq("房主收到一次 connected", hc[0], 1)
	check_eq("客机收到一次 connected", gc[0], 1)
	check_eq("房主读到客机昵称", host.remote_name, "客人")
	check_eq("客机读到房主昵称", guest.remote_name, "房主")
	check("房主 is_connected", host.is_linked())
	check("客机 is_connected", guest.is_linked())

	# 双向对局消息
	var host_got := []
	var guest_got := []
	host.message_received.connect(func(_id, msg): host_got.append(msg))
	guest.message_received.connect(func(_id, msg): guest_got.append(msg))

	var mv := NetMsg.make(NetMsg.MOVE_REQ, {"x": 7, "y": 8, "seq": 1})
	check("客机发消息成功", guest.send(mv))
	spin(host, guest, 20)
	check_eq("房主收到客机消息", host_got.size(), 1)
	if host_got.size() > 0:
		check_eq("房主收到坐标 x", int(host_got[0].get("x", -1)), 7)

	var mv2 := NetMsg.make(NetMsg.MOVE, {"x": 7, "y": 7, "seq": 1})
	check("房主发消息成功", host.send(mv2))
	spin(host, guest, 20)
	check_eq("客机收到房主消息", guest_got.size(), 1)
	if guest_got.size() > 0:
		check_eq("客机收到坐标 y", int(guest_got[0].get("y", -1)), 7)

	# 心跳期间保持连接（多跑几十帧，PING/PONG 是内部消息不应透传到上层）
	var before := host_got.size() + guest_got.size()
	spin(host, guest, 60)
	check_eq("心跳不透传到对局层", host_got.size() + guest_got.size(), before)
	check("心跳后仍未断开", host.is_linked() and guest.is_linked())

	host.close()
	guest.close()


# ---------------- 3. BYE 主动断开 ----------------
func _test_bye() -> void:
	print("[net3] 主动告别断开")
	var host := NetPeer.new()
	var guest := NetPeer.new()
	host.ping_interval_ms = 100
	guest.ping_interval_ms = 100
	host.create_host(PORT + 5, "房主")
	guest.join_host("127.0.0.1", PORT + 5, "客人")
	spin(host, guest, 80)
	check("BYE 测试前置：已连上", host.is_linked() and guest.is_linked())

	var host_disc := [""]
	host.disconnected.connect(func(reason): host_disc[0] = reason)
	guest.send_bye("我先走了")
	spin(host, guest, 30)
	check("房主收到 BYE 后断开", not host.is_linked(), "reason=%s" % host_disc[0])
	check("断开原因透传", host_disc[0] == "我先走了", "reason=%s" % host_disc[0])
	host.close()
	guest.close()


# ---------------- 4. 连不上时超时 ----------------
func _test_bad_address_timeout() -> void:
	print("[net4] 连接超时")
	var guest := NetPeer.new()
	guest.connect_timeout_ms = 500
	guest.join_host("127.0.0.1", PORT_TIMEOUT, "客人")  # 无人监听
	var disc := [""]
	guest.disconnected.connect(func(reason): disc[0] = reason)
	spin_one(guest, 120)
	check("连不上会超时断开", guest.status == NetPeer.Status.OFFLINE, "status=%d" % guest.status)
	check("超时原因有提示", disc[0].contains("超时"), "reason=%s" % disc[0])
	guest.close()


# ---------------- 5. 端口冲突 ----------------
func _test_port_conflict() -> void:
	print("[net5] 端口冲突")
	var a := NetPeer.new()
	var b := NetPeer.new()
	check_eq("第一个房主占用端口", a.create_host(PORT_BUSY, "A"), OK)
	var err := b.create_host(PORT_BUSY, "B")
	check("第二个房主同端口失败", err != OK, "err=%d" % err)
	check("失败时状态回 OFFLINE", b.status == NetPeer.Status.OFFLINE)
	a.close()
	b.close()


# ---------------- 6. 坏包免疫 ----------------
func _test_parse_resilience() -> void:
	print("[net6] 非法输入免疫")
	var huge := PackedByteArray()
	huge.resize(NetMsg.MAX_PACKET_BYTES + 1)
	check("超长包解码为空", NetMsg.decode(huge).is_empty())
	check("非 JSON 解码为空", NetMsg.decode("not json{{{".to_utf8_buffer()).is_empty())
	check("空昵称回退", NetPeer.new().local_name == "")
