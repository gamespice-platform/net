@tool
class_name GSNetSpawner
extends GSSimNetSpawner

## Creates networked entities from a prefab table, on every peer. [b]The prefab table is an allow-list,
## and that is the point.[/b] A spawn message names a prefab id, never a scene path.

const CHANNEL := "net.spawn"

## Emitted after an entity is created locally, on every peer.
signal spawned(identity: GSNetIdentity)

## Emitted before one is removed.
signal despawned(net_id: int)

@export_group("Wiring")

## Where spawned entities are added. Defaults to a child of this node. Point it at the game's own
## container so networked entities land where the game expects them rather than under an addon node.
@export var container_ref: GSNodeRef = null

## Free the node when an entity despawns. Off lets a game keep the node — for a death animation, a
## ragdoll, a pooled instance.
@export var free_on_despawn: bool = true

@export_group("Prefabs")

## Prefabs declared in the inspector, as [code]id -> PackedScene[/code].
@export var prefabs: Dictionary = {}

var registry: GSNetRegistry = null
var config: GSNetConfig = null

## id -> PackedScene
var _prefabs: Dictionary = {}

## id -> Callable factory
var _factories: Dictionary = {}

var _container: Node = null
var _spawn_result: Script = GSResult


func _ready() -> void:
	if Engine.is_editor_hint():
		return

	if container_ref == null:
		container_ref = GSNodeRef.of_created(&"Entities", Node)

	_container = container_ref.resolve_or_null(self, CHANNEL)

	for id in prefabs:
		var scene: Variant = prefabs[id]
		if not (scene is PackedScene):
			GSLog.error(
				CHANNEL,
				"a declared prefab is not a scene and was not registered",
				{"id": str(id), "was": type_string(typeof(scene))}
			)
			continue

		# register_prefab's contract is that a prefab with no identity is a startup error rather than a
		# spawn that silently produces a non-networked object.
		var registered := register_prefab(StringName(str(id)), scene as PackedScene)
		if not registered.ok:
			GSLog.error(
				CHANNEL,
				"a declared prefab was refused",
				{"id": str(id), "why": str(registered.error)}
			)


func setup(p_registry: GSNetRegistry, p_config: GSNetConfig) -> void:
	registry = p_registry
	config = p_config


## Adds a prefab. The scene must contain a [GSNetIdentity] somewhere in it; that is checked at
## registration rather than at spawn time, so a mistake is a startup error rather than a spawn that
## silently produces a non-networked object.
func register_prefab(id: StringName, scene: PackedScene) -> GSResult:
	if id == &"":
		return GSResult.fail(GSError.CODE_INVALID, "A prefab needs an id.")

	if scene == null:
		return GSResult.fail(
			GSError.CODE_INVALID, "Prefab '%s' has no scene." % id
		)

	if _prefabs.has(id) or _factories.has(id):
		return GSResult.fail(
			GSError.CODE_STATE, "Prefab '%s' is already registered." % id
		)

	var state := scene.get_state()
	if not _state_has_identity(state):
		return GSResult.fail(
			GSError.CODE_INVALID,
			"Prefab '%s' contains no GSNetIdentity." % id,
			"add one as a child of the entity root"
		)

	_prefabs[id] = scene
	GSLog.debug(CHANNEL, "prefab registered", {"id": String(id)})

	return GSResult.success(id)


## Checks a packed scene for a [GSNetIdentity] without instantiating it. Reading the scene state
## rather than instantiating avoids paying for every prefab at startup, which matters when there are
## hundreds.
static func _state_has_identity(state: SceneState) -> bool:
	for i in range(state.get_node_count()):
		var type := state.get_node_type(i)
		if type == &"GSNetIdentity":
			return true

		# A scene saved with a script rather than a registered type reports its base
		# class, so the script path is the fallback check.
		for p in range(state.get_node_property_count(i)):
			if state.get_node_property_name(i, p) == &"script":
				var script: Variant = state.get_node_property_value(i, p)
				if script is Script:
					var global_name := (script as Script).get_global_name()
					if global_name == &"GSNetIdentity":
						return true

	return false


## Registers a factory instead of a scene. Signature: [code]func(context: Dictionary) -> Node[/code].
func register_factory(id: StringName, factory: Callable) -> GSResult:
	if _prefabs.has(id) or _factories.has(id):
		return GSResult.fail(
			GSError.CODE_STATE, "Prefab '%s' is already registered." % id
		)

	_factories[id] = factory
	GSLog.debug(CHANNEL, "factory registered", {"id": String(id)})

	return GSResult.success(id)


func describe() -> Dictionary:
	return {
		"prefabs": Array(prefab_ids()),
		"scenes": _prefabs.size(),
		"factories": _factories.size(),
		"container": _container.name if _container != null else "<none>",
	}
