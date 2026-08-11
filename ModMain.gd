extends Node

const MOD_PRIORITY = INF
const MOD_NAME = "EMP Drone Signal Loss"

var modPath: String = get_script().resource_path.get_base_dir() + "/"
var _savedObjects = []

func _init(_modLoader = ModLoader):
	l("Initializing")
	loadDLC()
	installScriptExtension("CurrentGame.gd")
	# Preload shader here while modPath is still correct (take_over_path changes resource_path).
	var sh = ResourceLoader.load(modPath + "emp_corruption.shader")
	if sh:
		_savedObjects.append(sh)
		l("Shader preloaded")
	else:
		l("WARN: emp_corruption.shader not found at %s" % modPath)

func _ready():
	l("Ready")

func installScriptExtension(path: String):
	var childPath: String = str(modPath + path)
	var childScript: Script = ResourceLoader.load(childPath)
	if childScript == null:
		l("Failed to load extension script: %s" % childPath)
		return
	childScript.new()

	var parentScript: Script = childScript.get_base_script()
	if parentScript == null:
		l("Failed to resolve parent script for: %s" % childPath)
		return
	var parentPath: String = parentScript.resource_path

	l("Installing script extension: %s <- %s" % [parentPath, childPath])
	childScript.take_over_path(parentPath)

	var resolvedScript: Script = ResourceLoader.load(parentPath)
	if resolvedScript == childScript:
		l("Override active for %s" % parentPath)
	else:
		l("Override may be superseded for %s" % parentPath)

func loadDLC():
	l("Preloading DLC as workaround")
	var DLCLoader: Settings = preload("res://Settings.gd").new()
	DLCLoader.loadDLC()
	DLCLoader.queue_free()
	l("Finished loading DLC")

func l(msg: String, title: String = MOD_NAME):
	Debug.l("[%s]: %s" % [title, msg])
