# net_messages.gd
# 联机消息协议常量与编解码。Dictionary 走 JSON，便于调试和跨版本兼容。
# 连接层用 HELLO / PING / PONG；对局层用 MOVE_* / UNDO_* / RESTART_* / SYNC_STATE。
class_name NetMsg
extends RefCounted

const PROTOCOL := 1

# ---- 连接层 ----
const HELLO := "hello"            # {name, protocol}
const HELLO_ACK := "hello_ack"    # {name, protocol, peer_id}
const PING := "ping"              # {t}
const PONG := "pong"              # {t}
const BYE := "bye"                # {reason}

# ---- 对局层 ----
const MOVE_REQ := "move_req"       # {x, y, seq}           客机 → 主机
const MOVE := "move"               # {x, y, seq, by, clock_ms}  主机 → 客机，权威确认
const MOVE_REJECT := "move_reject" # {seq, reason}        主机 → 客机
const UNDO_REQ := "undo_req"       # {by}                 任意 → 对方，请求悔棋
const UNDO_ACK := "undo_ack"       # {agree, by}          对方 → 请求方
const RESTART_REQ := "restart_req" # {by}                 任意 → 对方，请求重开
const RESTART_ACK := "restart_ack" # {agree, by}
const RESIGN := "resign"           # {by}                 任意 → 主机，认输
const SYNC_STATE := "sync_state"   # 主机 → 客机，全量状态（悔棋/重开/重连后强制对齐）

const MAX_PACKET_BYTES := 4096


# 造一条带类型与协议版本的消息
static func make(type: String, data: Dictionary = {}) -> Dictionary:
	var d := data.duplicate()
	d["t"] = type
	d["v"] = PROTOCOL
	return d


static func type_of(msg: Dictionary) -> String:
	return str(msg.get("t", ""))


static func encode(msg: Dictionary) -> PackedByteArray:
	return JSON.stringify(msg).to_utf8_buffer()


# 返回空字典表示非法包（调用方应忽略，绝不能让坏包崩掉主循环）
static func decode(buf: PackedByteArray) -> Dictionary:
	if buf.is_empty() or buf.size() > MAX_PACKET_BYTES:
		return {}
	var text := buf.get_string_from_utf8()
	if text.is_empty():
		return {}
	var parsed: Variant = JSON.parse_string(text)
	if parsed is Dictionary:
		return parsed
	return {}


static func is_protocol_ok(msg: Dictionary) -> bool:
	return int(msg.get("v", -1)) == PROTOCOL
