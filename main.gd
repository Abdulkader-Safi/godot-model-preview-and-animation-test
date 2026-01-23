extends Control

@onready var model_name_label: Label = %ModelNameLabel
@onready var animation_list: ItemList = %AnimationList
@onready var play_button: Button = %PlayButton
@onready var pause_button: Button = %PauseButton
@onready var stop_button: Button = %StopButton
@onready var model_container: Node3D = %ModelContainer
@onready var file_dialog: FileDialog = %FileDialog
@onready var camera: Camera3D = %Camera3D
@onready var camera_pivot: Node3D = %CameraPivot
@onready var viewport_container: SubViewportContainer = %ViewportContainer
@onready var model_library_list: ItemList = %ModelLibraryList
@onready var import_model_button: Button = %ImportModelButton
@onready var remove_model_button: Button = %RemoveModelButton

var current_model: Node3D = null
var animation_player: AnimationPlayer = null
var animation_names: Array[String] = []
var selected_animation: String = ""
var model_skeleton: Skeleton3D = null
var root_bone_idx: int = -1
var root_bone_rest: Transform3D

# Model library
var library_model_paths: Array[String] = []
var selected_library_index: int = -1

const MODELS_DIR := "user://models/"
const LIBRARY_FILE := "user://model_library.cfg"

# Camera orbit controls
var camera_distance: float = 3.0
var camera_rotation: Vector2 = Vector2(-20, 0)  # pitch, yaw in degrees
var camera_pan_offset: Vector3 = Vector3.ZERO
var is_rotating: bool = false
var is_panning: bool = false
var last_mouse_pos: Vector2 = Vector2.ZERO

const ROTATION_SPEED: float = 0.3
const ZOOM_SPEED: float = 0.5
const PAN_SPEED: float = 0.005
const MIN_DISTANCE: float = 0.5
const MAX_DISTANCE: float = 50.0
const MIN_PITCH: float = -89.0
const MAX_PITCH: float = 89.0


func _ready() -> void:
	# Connect signals
	file_dialog.file_selected.connect(_on_file_selected)
	animation_list.item_selected.connect(_on_animation_selected)
	play_button.pressed.connect(_on_play_pressed)
	pause_button.pressed.connect(_on_pause_pressed)
	stop_button.pressed.connect(_on_stop_pressed)

	# Model library signals
	import_model_button.pressed.connect(_on_import_model_pressed)
	remove_model_button.pressed.connect(_on_remove_model_pressed)
	model_library_list.item_selected.connect(_on_library_item_selected)

	_ensure_models_directory()
	_load_library()
	_refresh_library_list()
	_update_camera_transform()


func _ensure_models_directory() -> void:
	var dir := DirAccess.open("user://")
	if dir and not dir.dir_exists("models"):
		dir.make_dir("models")


func _load_library() -> void:
	library_model_paths.clear()

	var config := ConfigFile.new()
	var error := config.load(LIBRARY_FILE)
	if error != OK:
		return

	var count := config.get_value("library", "count", 0) as int
	for i in count:
		var path := config.get_value("library", "model_%d" % i, "") as String
		if path != "" and FileAccess.file_exists(path):
			library_model_paths.append(path)

	# Re-save to clean up any missing files
	_save_library()


func _save_library() -> void:
	var config := ConfigFile.new()
	config.set_value("library", "count", library_model_paths.size())

	for i in library_model_paths.size():
		config.set_value("library", "model_%d" % i, library_model_paths[i])

	config.save(LIBRARY_FILE)


func _refresh_library_list() -> void:
	model_library_list.clear()
	selected_library_index = -1
	remove_model_button.disabled = true

	for path in library_model_paths:
		var file_name := path.get_file()
		model_library_list.add_item(file_name)


func _on_import_model_pressed() -> void:
	file_dialog.popup_centered()


func _on_file_selected(path: String) -> void:
	_import_model(path)


func _import_model(source_path: String) -> void:
	var file_name := source_path.get_file()
	var dest_path := MODELS_DIR + file_name

	# Handle duplicate filenames
	var counter := 1
	while FileAccess.file_exists(dest_path):
		var base_name := file_name.get_basename()
		var extension := file_name.get_extension()
		dest_path = MODELS_DIR + base_name + "_" + str(counter) + "." + extension
		counter += 1

	# Copy file to models directory
	var source_file := FileAccess.open(source_path, FileAccess.READ)
	if not source_file:
		push_error("Failed to open source file: " + source_path)
		return

	var content := source_file.get_buffer(source_file.get_length())
	source_file.close()

	var dest_file := FileAccess.open(dest_path, FileAccess.WRITE)
	if not dest_file:
		push_error("Failed to create destination file: " + dest_path)
		return

	dest_file.store_buffer(content)
	dest_file.close()

	# Add to library
	library_model_paths.append(dest_path)
	_save_library()
	_refresh_library_list()

	# Select and load the newly imported model
	var new_index := library_model_paths.size() - 1
	model_library_list.select(new_index)
	_on_library_item_selected(new_index)


func _on_library_item_selected(index: int) -> void:
	selected_library_index = index
	remove_model_button.disabled = false

	if index >= 0 and index < library_model_paths.size():
		load_model(library_model_paths[index])


func _on_remove_model_pressed() -> void:
	if selected_library_index < 0 or selected_library_index >= library_model_paths.size():
		return

	var path_to_remove := library_model_paths[selected_library_index]

	# Delete the file
	var dir := DirAccess.open("user://")
	if dir:
		# Get relative path from user://
		var relative_path := path_to_remove.replace("user://", "")
		dir.remove(relative_path)

	# Remove from library
	library_model_paths.remove_at(selected_library_index)
	_save_library()
	_refresh_library_list()

	# Clear current model if it was the removed one
	if current_model:
		current_model.queue_free()
		current_model = null
		animation_player = null
		model_name_label.text = "No model loaded"
		animation_list.clear()
		animation_names.clear()
		_update_controls_state(false)


func _input(event: InputEvent) -> void:
	# Only handle input when mouse is over the viewport
	if not _is_mouse_over_viewport():
		is_rotating = false
		is_panning = false
		return

	if event is InputEventMouseButton:
		var mouse_event := event as InputEventMouseButton
		if mouse_event.button_index == MOUSE_BUTTON_LEFT:
			is_rotating = mouse_event.pressed
			if is_rotating:
				last_mouse_pos = mouse_event.position
		elif mouse_event.button_index == MOUSE_BUTTON_RIGHT:
			is_panning = mouse_event.pressed
			if is_panning:
				last_mouse_pos = mouse_event.position
		elif mouse_event.button_index == MOUSE_BUTTON_WHEEL_UP:
			# Zoom in - scale by current distance for smooth zooming
			var zoom_amount := camera_distance * 0.1
			camera_distance = clampf(camera_distance - zoom_amount, MIN_DISTANCE, MAX_DISTANCE)
			_update_camera_transform()
		elif mouse_event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			# Zoom out - scale by current distance for smooth zooming
			var zoom_amount := camera_distance * 0.1
			camera_distance = clampf(camera_distance + zoom_amount, MIN_DISTANCE, MAX_DISTANCE)
			_update_camera_transform()

	elif event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		var delta := motion.position - last_mouse_pos
		last_mouse_pos = motion.position

		if is_rotating:
			camera_rotation.y -= delta.x * ROTATION_SPEED  # yaw
			camera_rotation.x -= delta.y * ROTATION_SPEED  # pitch
			camera_rotation.x = clampf(camera_rotation.x, MIN_PITCH, MAX_PITCH)
			_update_camera_transform()

		elif is_panning:
			# Pan camera - move in screen space relative to camera orientation
			var pan_amount := PAN_SPEED * camera_distance
			var right := camera_pivot.global_transform.basis.x
			var up := camera_pivot.global_transform.basis.y
			camera_pan_offset -= right * delta.x * pan_amount
			camera_pan_offset += up * delta.y * pan_amount
			_update_camera_transform()


func _is_mouse_over_viewport() -> bool:
	var mouse_pos := get_global_mouse_position()
	var vp_rect := viewport_container.get_global_rect()
	return vp_rect.has_point(mouse_pos)


func _update_camera_transform() -> void:
	if not camera_pivot or not camera:
		return

	# Apply rotation to pivot
	camera_pivot.rotation_degrees = Vector3(camera_rotation.x, camera_rotation.y, 0)

	# Apply pan offset to pivot position
	camera_pivot.position = camera_pan_offset

	# Set camera distance
	camera.position = Vector3(0, 0, camera_distance)


func load_model(path: String) -> void:
	# Clear existing model
	if current_model:
		current_model.queue_free()
		current_model = null
		animation_player = null
		model_skeleton = null
		root_bone_idx = -1

	# Clear animation list
	animation_list.clear()
	animation_names.clear()
	selected_animation = ""
	_update_controls_state(false)

	# Load the GLTF file
	var gltf_document := GLTFDocument.new()
	var gltf_state := GLTFState.new()

	var error := gltf_document.append_from_file(path, gltf_state)
	if error != OK:
		model_name_label.text = "Error loading model"
		push_error("Failed to load GLTF: " + path)
		return

	current_model = gltf_document.generate_scene(gltf_state)
	if current_model == null:
		model_name_label.text = "Error generating scene"
		push_error("Failed to generate scene from GLTF")
		return

	model_container.add_child(current_model)

	# Update model name label
	var file_name := path.get_file()
	model_name_label.text = file_name

	# Find Skeleton3D for root motion locking
	model_skeleton = _find_skeleton(current_model)
	if model_skeleton:
		_setup_root_bone_lock()

	# Find AnimationPlayer in the loaded model
	animation_player = _find_animation_player(current_model)

	if animation_player:
		_populate_animation_list()
		_update_controls_state(true)

	# Auto-fit camera to model
	_fit_camera_to_model()


func _find_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node

	for child in node.get_children():
		var result := _find_skeleton(child)
		if result:
			return result

	return null


func _setup_root_bone_lock() -> void:
	if not model_skeleton:
		return

	# Find root bone (usually index 0 or named "Root", "Hips", etc.)
	for i in model_skeleton.get_bone_count():
		var parent_idx := model_skeleton.get_bone_parent(i)
		if parent_idx == -1:  # No parent = root bone
			root_bone_idx = i
			root_bone_rest = model_skeleton.get_bone_rest(i)
			break


func _process(_delta: float) -> void:
	_lock_root_motion()


func _lock_root_motion() -> void:
	if not model_skeleton or root_bone_idx == -1:
		return

	if not animation_player or not animation_player.is_playing():
		return

	# Get current bone pose and lock XZ position
	var current_pose := model_skeleton.get_bone_pose(root_bone_idx)
	var locked_origin := current_pose.origin
	locked_origin.x = root_bone_rest.origin.x
	locked_origin.z = root_bone_rest.origin.z

	current_pose.origin = locked_origin
	model_skeleton.set_bone_pose(root_bone_idx, current_pose)


func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node

	for child in node.get_children():
		var result := _find_animation_player(child)
		if result:
			return result

	return null


func _populate_animation_list() -> void:
	animation_list.clear()
	animation_names.clear()

	if not animation_player:
		return

	var anim_list := animation_player.get_animation_list()
	for anim_name in anim_list:
		# Skip the RESET animation if present
		if anim_name == "RESET":
			continue
		animation_names.append(anim_name)
		animation_list.add_item(anim_name)


func _on_animation_selected(index: int) -> void:
	if index >= 0 and index < animation_names.size():
		selected_animation = animation_names[index]


func _on_play_pressed() -> void:
	if animation_player and selected_animation != "":
		animation_player.play(selected_animation)


func _on_pause_pressed() -> void:
	if animation_player:
		animation_player.pause()


func _on_stop_pressed() -> void:
	if animation_player:
		animation_player.stop()


func _update_controls_state(enabled: bool) -> void:
	play_button.disabled = not enabled
	pause_button.disabled = not enabled
	stop_button.disabled = not enabled


func _fit_camera_to_model() -> void:
	if not current_model:
		return

	# Calculate the AABB of the model
	var aabb := _get_combined_aabb(current_model)
	if aabb.size == Vector3.ZERO:
		return

	var center := aabb.get_center()
	var size := aabb.size.length()

	# Set pan offset to model center
	camera_pan_offset = center

	# Set camera distance based on model size
	camera_distance = size * 1.5
	camera_distance = clampf(camera_distance, MIN_DISTANCE, MAX_DISTANCE)

	# Reset rotation
	camera_rotation = Vector2(-15, 0)

	_update_camera_transform()


func _get_combined_aabb(node: Node) -> AABB:
	var combined_aabb := AABB()
	var first := true

	if node is VisualInstance3D:
		var visual_node := node as VisualInstance3D
		var node_aabb: AABB = visual_node.get_aabb()
		if node_aabb.size != Vector3.ZERO:
			node_aabb = visual_node.global_transform * node_aabb
			if first:
				combined_aabb = node_aabb
				first = false
			else:
				combined_aabb = combined_aabb.merge(node_aabb)

	for child in node.get_children():
		var child_aabb := _get_combined_aabb(child)
		if child_aabb.size != Vector3.ZERO:
			if first:
				combined_aabb = child_aabb
				first = false
			else:
				combined_aabb = combined_aabb.merge(child_aabb)

	return combined_aabb
