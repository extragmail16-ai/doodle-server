extends Node

func _ready() -> void:
	Engine.max_fps = 30  # easy on the free server's small processor
	var port := OS.get_environment("PORT").to_int()  # the host picks this
	if port <= 0:
		port = Net.DEFAULT_PORT
	var error := Net.start_server(port)
	if error != OK:
		push_error("Could not open port %d: %s" % [port, error_string(error)])
		get_tree().quit(1)
		return
	print("Doodle Valley server listening on port ", port)
