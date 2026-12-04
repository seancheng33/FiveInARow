# net.gd（自动加载单例 Net）
# 连接层门面：持有一个 NetPeer 实例，由 _process 驱动轮询，并把信号转发给场景。
# 真正的连接逻辑都在 NetPeer 里，这样测试可以绕开 autoload 直接造两个实例回环。
extends Node

signal status_changed(status: int)
signal connected(peer_id: int, peer_name: String)
signal disconnected(reason: String)
signal message_received(from_id: int, msg: Dictionary)

const Role = NetPeer.Role
const Status = NetPeer.Status

var peer := NetPeer.new()


func _ready() -> void:
	peer.status_changed.connect(_on_status)
	peer.connected.connect(_on_connected)
	peer.disconnected.connect(_on_disconnected)
	peer.message_received.connect(_on_message)


func _process(_delta: float) -> void:
	peer.poll()


func _on_status(s: int) -> void:
	status_changed.emit(s)


func _on_connected(id: int, name: String) -> void:
	connected.emit(id, name)


func _on_disconnected(reason: String) -> void:
	disconnected.emit(reason)


func _on_message(from_id: int, msg: Dictionary) -> void:
	message_received.emit(from_id, msg)


# ---------------- 门面 API ----------------

func create_host(port: int = NetPeer.DEFAULT_PORT, my_name: String = "房主") -> int:
	return peer.create_host(port, my_name)


func join_host(address: String, port: int = NetPeer.DEFAULT_PORT, my_name: String = "玩家") -> int:
	return peer.join_host(address, port, my_name)


func close() -> void:
	peer.close()


func send(msg: Dictionary) -> bool:
	return peer.send(msg)


func send_bye(reason: String = "离开房间") -> void:
	peer.send_bye(reason)


# 注意：不能叫 is_connected —— Object 基类已有同名方法（信号连接判断）
func is_linked() -> bool:
	return peer.is_linked()


func is_active() -> bool:
	return peer.is_active()


func status_text() -> String:
	return peer.status_text()
