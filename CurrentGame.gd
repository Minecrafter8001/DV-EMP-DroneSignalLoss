extends "res://CurrentGame.gd"

const _MOD_NAME = "EMP Drone Signal Loss"

# ── EMP THRESHOLDS ──────────────────────────────────────────────────────────────
const THRESHOLD_CORRUPTING  = 0.08   # EMP level where codec errors begin
const THRESHOLD_SEVERE      = 0.20   # EMP level where frame drops become visible
const THRESHOLD_NO_SIGNAL   = 0.35   # sustained EMP level that loses the feed
const THRESHOLD_RECOVER     = 0.12   # EMP must fall below this before recovery begins
const HYSTERESIS_TIME       = 0.40   # seconds sustained above NO_SIGNAL before loss
const RECOVERY_DURATION     = 3.50   # seconds of recovery glitches after signal returns

# ── CODEC FRAME SIMULATION ──────────────────────────────────────────────────────
const CODEC_FPS   = 24.0
const CODEC_FRAME = 1.0 / CODEC_FPS

# ── FEED STATE MACHINE ──────────────────────────────────────────────────────────
enum FeedState { NORMAL, CORRUPTING, SEVERE, NO_SIGNAL, RECOVERING }

var _state           = FeedState.NORMAL
var _hysteresisAccum = 0.0   # accumulates time above NO_SIGNAL threshold
var _recoveryTimer   = 0.0   # counts down from RECOVERY_DURATION

# ── SHADER / CODEC STATE ────────────────────────────────────────────────────────
var _empStrength = 0.0   # smoothed corruption intensity sent to shader
var _shaderTime  = 0.0   # only advances when a codec frame is delivered
var _codecAccum  = 0.0   # accumulates real delta toward next codec frame tick

# ── SCENE NODES ─────────────────────────────────────────────────────────────────
var _trackedShip   = null
var _empLayer      = null   # CanvasLayer at 5
var _empOverlay    = null   # ColorRect — live distortion shader
var _frozenRect    = null   # TextureRect — captured last frame during NO_SIGNAL
var _noSignalRoot  = null   # Container for NO SIGNAL indicator
var _noSignalBox   = null   # Black box + label (blinks together)
var _noSignalLabel = null
var _noSignalFlash = 0.0    # timer driving label flash

var _logTimer    = 0.0
const LOG_INTERVAL = 1.0


# ── INITIALISATION ──────────────────────────────────────────────────────────────

func _ready():
	._ready()
	connect("playerShipChanged", self, "_on_playerShipChanged")
	_buildOverlayLayer()
	_log("ready")

func _on_playerShipChanged():
	_trackedShip = getPlayerShip()
	_log("player ship: %s" % [_trackedShip])

# Retrieve the shader preloaded by ModMain before take_over_path changed resource_path.
func _findShader() -> Shader:
	for child in ModLoader.get_children():
		if child.get("MOD_NAME") == "EMP Drone Signal Loss":
			var saved = child.get("_savedObjects")
			if saved is Array:
				for obj in saved:
					if obj is Shader:
						return obj
	return null

func _buildOverlayLayer():
	_empLayer = CanvasLayer.new()
	_empLayer.name = "EmpDroneSignalLayer"
	_empLayer.layer = 5

	# BackBufferCopy must render before the ColorRect to populate SCREEN_TEXTURE.
	var bbc = BackBufferCopy.new()
	bbc.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	_empLayer.add_child(bbc)

	# Live distortion overlay (visible during CORRUPTING / SEVERE / RECOVERING).
	_empOverlay = ColorRect.new()
	_empOverlay.name = "EmpDroneSignalOverlay"
	_empOverlay.color = Color(0, 0, 0, 0)
	_empOverlay.anchor_left = 0.0;  _empOverlay.anchor_top    = 0.0
	_empOverlay.anchor_right = 1.0; _empOverlay.anchor_bottom = 1.0
	_empOverlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sh = _findShader()
	if sh:
		var mat = ShaderMaterial.new()
		mat.shader = sh
		_empOverlay.material = mat
		_log("shader assigned")
	else:
		_log("WARN: shader not found via ModMain — overlay will be transparent")
	_empLayer.add_child(_empOverlay)

	# Frozen-frame display (visible only during NO_SIGNAL).
	_frozenRect = TextureRect.new()
	_frozenRect.name = "EmpFrozenFrame"
	_frozenRect.expand = true
	_frozenRect.stretch_mode = TextureRect.STRETCH_SCALE
	_frozenRect.anchor_left = 0.0;  _frozenRect.anchor_top    = 0.0
	_frozenRect.anchor_right = 1.0; _frozenRect.anchor_bottom = 1.0
	_frozenRect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_frozenRect.hide()
	_empLayer.add_child(_frozenRect)

	# NO SIGNAL indicator — sits above the frozen frame.
	_noSignalRoot = Control.new()
	_noSignalRoot.name = "EmpNoSignalRoot"
	_noSignalRoot.anchor_left = 0.0;  _noSignalRoot.anchor_top    = 0.0
	_noSignalRoot.anchor_right = 1.0; _noSignalRoot.anchor_bottom = 1.0
	_noSignalRoot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_noSignalRoot.hide()

	# Slight dark tint over the frozen frame to separate it from the label.
	var dim = ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.0, 0.30)
	dim.anchor_left = 0.0;  dim.anchor_top    = 0.0
	dim.anchor_right = 1.0; dim.anchor_bottom = 1.0
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_noSignalRoot.add_child(dim)

	# CenterContainer fills the screen and auto-centers its child; this is what blinks.
	_noSignalBox = CenterContainer.new()
	_noSignalBox.name = "EmpNoSignalBox"
	_noSignalBox.anchor_left = 0.0;  _noSignalBox.anchor_top    = 0.0
	_noSignalBox.anchor_right = 1.0; _noSignalBox.anchor_bottom = 1.0
	_noSignalBox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_noSignalRoot.add_child(_noSignalBox)

	# PanelContainer auto-sizes to content and provides the black background.
	var panel = PanelContainer.new()
	var style = StyleBoxFlat.new()
	style.bg_color = Color(0.0, 0.0, 0.0, 0.90)
	panel.add_stylebox_override("panel", style)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_noSignalBox.add_child(panel)

	var margin = MarginContainer.new()
	margin.add_constant_override("margin_left",  24)
	margin.add_constant_override("margin_right", 24)
	margin.add_constant_override("margin_top",   12)
	margin.add_constant_override("margin_bottom",12)
	margin.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(margin)

	_noSignalLabel = Label.new()
	_noSignalLabel.text = "NO SIGNAL"
	_noSignalLabel.align = Label.ALIGN_CENTER
	_noSignalLabel.add_color_override("font_color", Color(1.0, 0.95, 0.8, 1.0))
	margin.add_child(_noSignalLabel)

	# Scale the font ~25% if the theme uses a DynamicFont.
	var bigFont = _makeScaledFont(1.25)
	if bigFont:
		_noSignalLabel.add_font_override("font", bigFont)

	_empLayer.add_child(_noSignalRoot)

	get_tree().get_root().call_deferred("add_child", _empLayer)
	_log("overlay layer queued at CanvasLayer 5")


# ── STATE MACHINE ───────────────────────────────────────────────────────────────

func _updateStateMachine(empLevel: float, delta: float):
	match _state:
		FeedState.NORMAL:
			if empLevel >= THRESHOLD_CORRUPTING:
				_transitionTo(FeedState.CORRUPTING)

		FeedState.CORRUPTING:
			if empLevel < THRESHOLD_CORRUPTING:
				_transitionTo(FeedState.NORMAL)
			elif empLevel >= THRESHOLD_SEVERE:
				_transitionTo(FeedState.SEVERE)

		FeedState.SEVERE:
			if empLevel < THRESHOLD_CORRUPTING:
				_transitionTo(FeedState.NORMAL)
			elif empLevel < THRESHOLD_SEVERE:
				_transitionTo(FeedState.CORRUPTING)
			elif empLevel >= THRESHOLD_NO_SIGNAL:
				_hysteresisAccum += delta
				if _hysteresisAccum >= HYSTERESIS_TIME:
					_transitionTo(FeedState.NO_SIGNAL)
			else:
				# Drain hysteresis if EMP dips back below NO_SIGNAL threshold.
				_hysteresisAccum = max(0.0, _hysteresisAccum - delta * 2.0)

		FeedState.NO_SIGNAL:
			if empLevel < THRESHOLD_RECOVER:
				_transitionTo(FeedState.RECOVERING)

		FeedState.RECOVERING:
			_recoveryTimer -= delta
			if empLevel >= THRESHOLD_NO_SIGNAL:
				_transitionTo(FeedState.NO_SIGNAL)
			elif _recoveryTimer <= 0.0:
				_transitionTo(FeedState.NORMAL)

func _transitionTo(newState: int):
	_log("feed: %s -> %s" % [FeedState.keys()[_state], FeedState.keys()[newState]])

	match newState:
		FeedState.NORMAL:
			_hysteresisAccum = 0.0
			_empStrength     = 0.0
			if _frozenRect:    _frozenRect.hide()
			if _noSignalRoot:  _noSignalRoot.hide()
			if _empOverlay:    _empOverlay.show()

		FeedState.CORRUPTING, FeedState.SEVERE:
			_hysteresisAccum = 0.0
			if _frozenRect:    _frozenRect.hide()
			if _noSignalRoot:  _noSignalRoot.hide()
			if _empOverlay:    _empOverlay.show()

		FeedState.NO_SIGNAL:
			# Capture while the overlay is still showing corrupted frames.
			_captureFrame()
			if _empOverlay:  _empOverlay.hide()
			if _frozenRect:  _frozenRect.show()
			if _noSignalRoot:
				_noSignalRoot.show()
				_noSignalFlash = 0.0

		FeedState.RECOVERING:
			_recoveryTimer = RECOVERY_DURATION
			_empStrength   = 0.55   # begin recovery visibly corrupted
			_codecAccum    = 0.0
			if _frozenRect:    _frozenRect.hide()
			if _noSignalRoot:  _noSignalRoot.hide()
			if _empOverlay:    _empOverlay.show()

	_state = newState


# ── FRAME CAPTURE ───────────────────────────────────────────────────────────────

func _captureFrame():
	if not _frozenRect:
		return
	# Reads the last rendered frame (the previous _process cycle's output).
	var img = get_tree().get_root().get_texture().get_data()
	img.flip_y()
	var tex = ImageTexture.new()
	tex.create_from_image(img)
	_frozenRect.texture = tex
	_log("frame captured for NO_SIGNAL")


# ── CODEC FRAME TICK ─────────────────────────────────────────────────────────────
# Controls how many codec frames are "delivered" each real-time second.
# Undelivered frames hold _shaderTime constant → same corruption pattern.

func _dropProbability(empLevel: float) -> float:
	if _state == FeedState.RECOVERING:
		var t = 1.0 - clamp(_recoveryTimer / RECOVERY_DURATION, 0.0, 1.0)
		return lerp(0.50, 0.0, t)
	if empLevel < THRESHOLD_CORRUPTING:
		return 0.0
	if empLevel < THRESHOLD_SEVERE:
		return lerp(0.0, 0.30,
			clamp((empLevel - THRESHOLD_CORRUPTING) / (THRESHOLD_SEVERE - THRESHOLD_CORRUPTING), 0.0, 1.0))
	return lerp(0.30, 0.65,
		clamp((empLevel - THRESHOLD_SEVERE) / (THRESHOLD_NO_SIGNAL - THRESHOLD_SEVERE), 0.0, 1.0))

func _tickCodecFrames(delta: float, empLevel: float):
	_codecAccum += delta
	while _codecAccum >= CODEC_FRAME:
		_codecAccum -= CODEC_FRAME
		if randf() >= _dropProbability(empLevel):
			_shaderTime += CODEC_FRAME   # frame delivered: advance codec clock


# ── MAIN UPDATE ──────────────────────────────────────────────────────────────────

func _process(delta):
	._process(delta)
	_updateFeed(delta)

func _updateFeed(delta: float):
	var empLevel = 0.0
	if _trackedShip and is_instance_valid(_trackedShip):
		empLevel = _trackedShip.get("empLevel") if "empLevel" in _trackedShip else 0.0

	_updateStateMachine(empLevel, delta)

	# NO_SIGNAL: only flash the label, nothing else to drive.
	if _state == FeedState.NO_SIGNAL:
		_noSignalFlash += delta
		if _noSignalBox:
			# 0.75 s visible, 0.40 s hidden, period = 1.15 s
			_noSignalBox.visible = fmod(_noSignalFlash, 1.15) < 0.75
		return

	# Advance the codec clock (may drop frames based on state / empLevel).
	_tickCodecFrames(delta, empLevel)

	# Compute target corruption intensity for current state.
	var targetStr = 0.0
	match _state:
		FeedState.CORRUPTING:
			var t = clamp(
				(empLevel - THRESHOLD_CORRUPTING) / (THRESHOLD_SEVERE - THRESHOLD_CORRUPTING),
				0.0, 1.0)
			targetStr = pow(t, 0.6) * 0.55
		FeedState.SEVERE:
			var t = clamp(
				(empLevel - THRESHOLD_SEVERE) / (THRESHOLD_NO_SIGNAL - THRESHOLD_SEVERE),
				0.0, 1.0)
			targetStr = 0.55 + t * 0.45
		FeedState.RECOVERING:
			targetStr = clamp(_recoveryTimer / RECOVERY_DURATION, 0.0, 1.0) * 0.55
		FeedState.NORMAL:
			targetStr = 0.0

	var rate = 4.0 if targetStr > _empStrength else 1.5
	_empStrength = move_toward(_empStrength, targetStr, rate * delta)

	# Periodic log (only while EMP is active or shader is winding down).
	if empLevel > 0.0 or _empStrength > 0.001:
		_logTimer -= delta
		if _logTimer <= 0.0:
			_logTimer = LOG_INTERVAL
			_log("state=%s emp=%.3f strength=%.3f" % [FeedState.keys()[_state], empLevel, _empStrength])
	else:
		_logTimer = 0.0

	# Push uniforms.
	if _empOverlay and is_instance_valid(_empOverlay):
		var mat = _empOverlay.material as ShaderMaterial
		if mat:
			mat.set_shader_param("emp_strength", _empStrength)
			mat.set_shader_param("t", _shaderTime)

func _makeScaledFont(scale: float) -> Font:
	var tmp = Label.new()
	var base = tmp.get_font("font")
	tmp.free()
	if base is DynamicFont:
		var big = DynamicFont.new()
		big.font_data = base.font_data
		big.size = int(base.size * scale)
		return big
	return null

func _log(msg: String):
	Debug.l("[%s]: %s" % [_MOD_NAME, msg])
