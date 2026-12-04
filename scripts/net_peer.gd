# net_peer.gd
# 连接层核心：基于 ENetMultiplayerPeer 的主机-客机连接、握手、心跳与消息收发。
# 设计成 RefCounted 而非 autoload，是为了能在同一进程里造两个实例做回环测试。
# 本类只管"连没连上、消息能不能送达"，不碰棋盘规则、AI、计时——那些留在 board.gd。
class_name NetPeer
extends RefCounted

signal status_changed(status: int)
signal connected(peer_id: int, peer_name: String)
signal disconnected(reason: String)
signal message_received(from_id: int, msg: Dictionary)

enum Role { NONE, HOST, GUEST }
enum Status { OFFLINE, HOSTING, CONNECTING, CONNECTED, ERROR }

const DEFAULT_PORT := 7654
const PING_INTERVAL_MS := 2000
const PEER_TIMEOUT_MS := 6000
const CONNECT_TIMEOUT_MS := 6000

var role: int = Role.NONE
var status: int = Status.OFFLINE
var local_name: String = ""
var remote_name: String = ""
var local_id: int = 0
var remote_id: int = 0
var last_error: String = ""

# 时间参数公开，测试可缩短以便快速验证
var ping_interval_ms: int = PING_INTERVAL_MS
var peer_timeout_ms: int = PEER_TIMEOUT_MS
var connect_timeout_ms: int = CONNECT_TIMEOUT_MS

var _peer: ENetMultiplayerPeer = null
var _last_send_ms: int = 0
var _last_recv_ms: int = 0
var _connect_start_ms: int = 0
var _greeted: bool = false


# ---------------- 建服 / 入服 ----------------

# 返回 OK 或 Godot Error 码。端口被占用时 create_server 会直接报错。
func create_host(port: int = DEFAULT_PORT, my_name: String = "房主") -> int:
	close()
	local_name = my_name
	var p := ENetMultiplayerPeer.new()
	var err := p.create_server(port, 2)
	if err != OK:
		last_error = "创建房间失败（端口可能被占用）: %d" % err
		return err
	_peer = p
	role = Role.HOST
	local_id = p.get_unique_id()
	_set_status(Status.HOSTING)
	_mark_recv()
	return OK


# 返回 OK 表示已发起连接；真正连上要等 poll() 收到 HELLO_ACK。
func join_host(address: String, port: int = DEFAULT_PORT, my_name: String = "玩家") -> int:
	close()
	var addr := address.strip_edges()
	if addr.is_empty():
		last_error = "IP 地址不能为空"
		return ERR_INVALID_PARAMETER
	local_name = my_name
	var p := ENetMultiplayerPeer.new()
	var err := p.create_client(addr, port)
	if err != OK:
		last_error = "连接失败: %d" % err
		return err
	_peer = p
	role = Role.GUEST
	local_id = p.get_unique_id()
	remote_id = MultiplayerPeer.TARGET_PEER_SERVER  # server 恒为 1
	_connect_start_ms = Time.get_ticks_msec()
	_greeted = false
	_set_status(Status.CONNECTING)
	_mark_recv()
	return OK


func close() -> void:
	if _peer != null:
		_peer.close()
		_peer = null
	role = Role.NONE
	remote_id = 0
	remote_name = ""
	_greeted = false
	last_error = ""
	_set_status(Status.OFFLINE)


func is_active() -> bool:
	return _peer != null and (status == Status.HOSTING or status == Status.CONNECTING or status == Status.CONNECTED)


# 不叫 is_connected：Object 基类已有同名方法（信号连接判断）
func is_linked() -> bool:
	return _peer != null and status == Status.CONNECTED


func status_text() -> String:
	match status:
		Status.OFFLINE: return "未连接"
		Status.HOSTING: return "等待对手加入"
		Status.CONNECTING: return "正在连接…"
		Status.CONNECTED: return "已连接 · %s" % remote_name
		Status.ERROR: return "连接错误"
	return ""


# ---------------- 每帧轮询 ----------------

# 由 autoload 的 _process 驱动；测试里手动调用。
func poll() -> void:
	if _peer == null:
		return
	_peer.poll()
	# 底层链路断了就立刻清理，别再往下走心跳发包——否则 ENet 会对着失效连接发包刷错误
	if status == Status.CONNECTED and _peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		_fire_disconnected("连接已断开")
		return
	_drain_packets()
	_check_heartbeat()


func _drain_packets() -> void:
	var guard := 0
	while _peer != null and _peer.get_available_packet_count() > 0 and guard < 64:
		guard += 1
		var buf := _peer.get_packet()
		var msg := NetMsg.decode(buf)
		if msg.is_empty():
			continue
		_mark_recv()
		_handle(msg)


func _handle(msg: Dictionary) -> void:
	var t := NetMsg.type_of(msg)
	if not NetMsg.is_protocol_ok(msg):
		return
	match t:
		NetMsg.HELLO:
			_on_hello(msg)
		NetMsg.HELLO_ACK:
			_on_hello_ack(msg)
		NetMsg.PING:
			_send_to(_remote_target(), NetMsg.make(NetMsg.PONG))
		NetMsg.PONG:
			pass
		NetMsg.BYE:
			_fire_disconnected(str(msg.get("reason", "对方离开")))
		_:
			# 对局消息交给上层（P2）；连接层只做透传
			message_received.emit(remote_id, msg)


func _on_hello(msg: Dictionary) -> void:
	if role != Role.HOST:
		return
	# 不用 get_packet_peer()：包已经被 get_packet() 取出，再问发送方会触发引擎错误；
	# 且 Godot 4.2 下 host 侧该值可能回 1（server 自身）。回包统一走 broadcast，房间只有一个 client。
	remote_id = int(msg.get("peer_id", 2))
	remote_name = str(msg.get("name", "对手"))
	# 回包给这一个 client；只有一个位置，broadcast 也等价于它
	_send_to(MultiplayerPeer.TARGET_PEER_BROADCAST,
		NetMsg.make(NetMsg.HELLO_ACK, {"name": local_name, "peer_id": local_id}))
	_set_status(Status.CONNECTED)
	connected.emit(remote_id, remote_name)


func _on_hello_ack(msg: Dictionary) -> void:
	if role != Role.GUEST or status != Status.CONNECTING:
		return
	remote_name = str(msg.get("name", "房主"))
	remote_id = int(msg.get("peer_id", MultiplayerPeer.TARGET_PEER_SERVER))
	_set_status(Status.CONNECTED)
	connected.emit(remote_id, remote_name)


func _check_heartbeat() -> void:
	var now := Time.get_ticks_msec()
	if status == Status.CONNECTING:
		# 客机只要底层链路通了就发 HELLO 握手；不等到 CONNECTED（那要靠 HELLO_ACK 才置位）
		if _peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED and not _greeted:
			_greeted = true
			_send_to(_remote_target(), NetMsg.make(NetMsg.HELLO,
				{"name": local_name, "peer_id": local_id}))
		if now - _connect_start_ms > connect_timeout_ms:
			_fire_disconnected("连接超时，请确认房主已创建房间")
		return
	if status != Status.CONNECTED:
		return
	if now - _last_send_ms >= ping_interval_ms:
		_send_to(_remote_target(), NetMsg.make(NetMsg.PING))
	if now - _last_recv_ms > peer_timeout_ms:
		_fire_disconnected("对手长时间无响应")


func _fire_disconnected(reason: String) -> void:
	if status == Status.OFFLINE or status == Status.ERROR:
		return
	# 先通知上层，再清理；这样上层还能读到最后的 remote_name
	close()
	disconnected.emit(reason)


# ---------------- 消息收发 ----------------

# 上层发对局消息用这个；连接未建立时返回 false，绝不静默丢包。
func send(msg: Dictionary) -> bool:
	if not is_linked():
		return false
	return _send_to(_remote_target(), msg)


func _remote_target() -> int:
	# 房主侧无论 remote_id 是多少都走 broadcast：房间只有唯一 client，broadcast 等价于定向，
	# 又能避开 Godot 4.2 下 get_packet_peer() 返回 server 自身 id 的坑。
	if role == Role.GUEST:
		return MultiplayerPeer.TARGET_PEER_SERVER
	return MultiplayerPeer.TARGET_PEER_BROADCAST


func _send_to(target: int, msg: Dictionary) -> bool:
	if _peer == null or _peer.get_connection_status() != MultiplayerPeer.CONNECTION_CONNECTED:
		return false
	var buf := NetMsg.encode(msg)
	if buf.size() > NetMsg.MAX_PACKET_BYTES:
		last_error = "消息过大"
		return false
	_peer.set_target_peer(target)
	var err := _peer.put_packet(buf)
	if err != OK:
		last_error = "发包失败: %d" % err
		return false
	_last_send_ms = Time.get_ticks_msec()
	return true


# 主动礼貌告别，让对方立刻收到断开而不是等心跳超时
func send_bye(reason: String = "离开房间") -> void:
	if is_linked():
		_send_to(_remote_target(), NetMsg.make(NetMsg.BYE, {"reason": reason}))


# ---------------- 内部小工具 ----------------

func _mark_recv() -> void:
	_last_recv_ms = Time.get_ticks_msec()


func _set_status(s: int) -> void:
	if status == s:
		return
	status = s
	status_changed.emit(s)
