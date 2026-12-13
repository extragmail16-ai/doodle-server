extends Node
## Autoload "Net". The same script runs on the server and in the game, because
## Godot RPCs must sit at the same node path on both ends.
## The server only sorts players into rooms and passes messages inside a room.

signal changed                                  ## room or connection changed
signal entered_room
signal member_joined(id: int, info: Dictionary)
signal member_left(id: int)
signal member_info(id: int, info: Dictionary)
signal member_pose(id: int, data: PackedByteArray)

## Where the game finds the server. After you deploy it, change this to your
## address with wss:// in front, e.g. "wss://doodle-valley.onrender.com"
const SERVER_URL := "ws://127.0.0.1:24570"
const DEFAULT_PORT := 24570
const ROOM_SIZE := 10
const POSE_BYTES := 44
const RETRY_SECONDS := 5.0
const WAKE_SECONDS := 75.0    ## a sleeping free server needs about a minute
const PING_SECONDS := 5.0
const SILENT_LIMIT_MS := 20000

var online := false
var room_label := "OFFLINE"   ## "PUBLIC 1", "CODE ABCD" or "OFFLINE"
var notice := ""              ## short message such as "ROOM FULL"
var members := {}             ## other players in your room: id -> info
var profile := {"name": "DOODLE", "rgb": [9, 9, 9]}

var _wanted_code := ""        ## "" means a public lobby
var _url := SERVER_URL
var _ping := 0.0
var _is_client := false
var _retry := 0.0
# Server only
var _rooms := {}              ## key -> Array of ids
var _room_of := {}            ## id -> key
var _info_of := {}            ## id -> info
var _seen := {}               ## id -> last time we heard from them


# ---------------------------------------------------------------- client side

func connect_to_server(url := SERVER_URL) -> void:
	if _is_client:
		return
	_is_client = true
	_url = url
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_on_lost)
	multiplayer.server_disconnected.connect(_on_lost)
	_dial()


func _dial() -> void:
	var peer := WebSocketMultiplayerPeer.new()
	peer.handshake_timeout = WAKE_SECONDS
	if peer.create_client(_url) != OK:
		_on_lost()
		return
	multiplayer.multiplayer_peer = peer


func _on_connected() -> void:
	online = true
	notice = ""
	_ask_to_join()


func _on_lost() -> void:
	online = false
	room_label = "OFFLINE"
	for id: int in members.keys():
		member_left.emit(id)
	members.clear()
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	_retry = RETRY_SECONDS
	changed.emit()


func _process(delta: float) -> void:
	if _is_client:
		if online:
			# Tells the server we are still here, and keeps a free server awake.
			_ping -= delta
			if _ping <= 0.0:
				_ping = PING_SECONDS
				_request_ping.rpc_id(1)
		elif _retry > 0.0:
			_retry -= delta
			if _retry <= 0.0:
				_dial()
	elif not _seen.is_empty():
		# Drop headsets that went to sleep or lost Wi-Fi without saying goodbye.
		for id: int in _seen.keys():
			if Time.get_ticks_msec() - _seen[id] > SILENT_LIMIT_MS:
				multiplayer.multiplayer_peer.disconnect_peer(id)
				_leave(id)


## Four letters joins (or creates) that room. An empty code means public.
func join(code: String) -> void:
	_wanted_code = code
	notice = ""
	if online:
		_ask_to_join()
	changed.emit()


func _ask_to_join() -> void:
	_request_join.rpc_id(1, _wanted_code, profile)


func set_profile(player_name: String, rgb: Array) -> void:
	profile = {"name": player_name, "rgb": rgb.duplicate()}
	if online:
		_request_info.rpc_id(1, profile)


func send_pose(data: PackedByteArray) -> void:
	if online and not members.is_empty():
		_request_pose.rpc_id(1, data)


@rpc("authority", "call_remote", "reliable")
func _joined(label: String, others: Dictionary) -> void:
	for id: int in members.keys():
		member_left.emit(id)
	members = others
	room_label = label
	notice = ""
	entered_room.emit()
	for id: int in members:
		member_joined.emit(id, members[id])
	changed.emit()


@rpc("authority", "call_remote", "reliable")
func _refused(reason: String) -> void:
	notice = reason
	_wanted_code = ""
	if room_label == "OFFLINE":
		_ask_to_join()  # still need somewhere to be
	changed.emit()


@rpc("authority", "call_remote", "reliable")
func _peer_entered(id: int, info: Dictionary) -> void:
	members[id] = info
	member_joined.emit(id, info)
	changed.emit()


@rpc("authority", "call_remote", "reliable")
func _peer_left(id: int) -> void:
	members.erase(id)
	member_left.emit(id)
	changed.emit()


@rpc("authority", "call_remote", "reliable")
func _peer_info(id: int, info: Dictionary) -> void:
	if members.has(id):
		members[id] = info
		member_info.emit(id, info)


@rpc("authority", "call_remote", "unreliable_ordered", 1)
func _peer_pose(id: int, data: PackedByteArray) -> void:
	if members.has(id):
		member_pose.emit(id, data)


# ---------------------------------------------------------------- server side

func start_server(port := DEFAULT_PORT) -> Error:
	var peer := WebSocketMultiplayerPeer.new()
	var error := peer.create_server(port)
	if error != OK:
		return error
	(multiplayer as SceneMultiplayer).server_relay = false  # no cross-room traffic
	multiplayer.multiplayer_peer = peer
	multiplayer.peer_connected.connect(func(id: int) -> void: _seen[id] = Time.get_ticks_msec())
	multiplayer.peer_disconnected.connect(_leave)
	return OK


@rpc("any_peer", "call_remote", "reliable")
func _request_ping() -> void:
	if multiplayer.is_server():
		_seen[multiplayer.get_remote_sender_id()] = Time.get_ticks_msec()


@rpc("any_peer", "call_remote", "reliable")
func _request_join(code: String, info: Dictionary) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	var key := ""
	if code.is_empty():
		var n := 1
		while _rooms.get("P%d" % n, []).size() >= ROOM_SIZE and _room_of.get(id, "") != "P%d" % n:
			n += 1
		key = "P%d" % n
	elif _is_code(code):
		key = "C" + code
	else:
		return
	_info_of[id] = _clean(info)
	if _room_of.get(id, "") != key:
		if _rooms.get(key, []).size() >= ROOM_SIZE:
			_refused.rpc_id(id, "ROOM FULL")
			return
		_leave(id, false)
	var others := {}
	for other: int in _rooms.get_or_add(key, []):
		if other != id:
			others[other] = _info_of[other]
	if not _rooms[key].has(id):
		_rooms[key].append(id)  # first one in creates the room
		_room_of[id] = key
		for other: int in others:
			_peer_entered.rpc_id(other, id, _info_of[id])
	var label := ("PUBLIC " if key.begins_with("P") else "CODE ") + key.substr(1)
	_joined.rpc_id(id, label, others)
	print("player ", id, " -> ", label, " (", _rooms[key].size(), ")")


@rpc("any_peer", "call_remote", "reliable")
func _request_info(info: Dictionary) -> void:
	var id := multiplayer.get_remote_sender_id()
	if not multiplayer.is_server() or not _room_of.has(id):
		return
	_info_of[id] = _clean(info)
	for other: int in _rooms[_room_of[id]]:
		if other != id:
			_peer_info.rpc_id(other, id, _info_of[id])


@rpc("any_peer", "call_remote", "unreliable_ordered", 1)
func _request_pose(data: PackedByteArray) -> void:
	var id := multiplayer.get_remote_sender_id()
	if not multiplayer.is_server() or data.size() != POSE_BYTES or not _room_of.has(id):
		return
	for other: int in _rooms[_room_of[id]]:
		if other != id:
			_peer_pose.rpc_id(other, id, data)


func _leave(id: int, forget := true) -> void:
	var key: String = _room_of.get(id, "")
	if not key.is_empty():
		_rooms[key].erase(id)
		_room_of.erase(id)
		for other: int in _rooms[key]:
			_peer_left.rpc_id(other, id)
		if _rooms[key].is_empty():
			_rooms.erase(key)
	if forget:
		_info_of.erase(id)
		_seen.erase(id)


static func _is_code(code: String) -> bool:
	if code.length() != 4:
		return false
	for letter in code:
		if letter < "A" or letter > "Z":
			return false
	return true


## Never trust what a game sends: keep names and colours in range.
static func _clean(info: Dictionary) -> Dictionary:
	var text := ""
	for letter in str(info.get("name", "")).left(12):
		if (letter >= "A" and letter <= "Z") or (letter >= "0" and letter <= "9"):
			text += letter
	var rgb := [9, 9, 9]
	var sent: Variant = info.get("rgb")
	if sent is Array and sent.size() == 3:
		for i in 3:
			rgb[i] = clampi(int(sent[i]), 0, 9) if sent[i] is int else 9
	return {"name": text if not text.is_empty() else "DOODLE", "rgb": rgb}
