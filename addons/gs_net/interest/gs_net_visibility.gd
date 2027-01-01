@tool
class_name GSNetVisibility
extends GSSimNetVisibility

## A map's PVS for snapshot interest: could anything in A's cluster see anything in B's (a BSP walk, ~20 plane tests, then one bit of a PVS row).
## [b]Conservative:[/b] only drops what no position in either cluster sees; solid, out of [member bounds] or no data answers true; doors count as open.
## Server-side only. Built by [method bake_bsp], [method from_gs_map_mesh] or [method from_cells]; read-only once built (worker safe); a resource.

## Per plane nx, ny, nz, d in metres and Godot axes: a point is in front when n.p - d >= 0.
@export var planes: PackedFloat32Array = PackedFloat32Array()
## Per node: plane, front child, back child. A child below 0 is leaf -1 - child.
@export var nodes: PackedInt32Array = PackedInt32Array()
## The root node.
@export var head: int = 0
## Per leaf: its cluster, -1 for solid.
@export var leaf_cluster: PackedInt32Array = PackedInt32Array()
## Per cluster, [member row_bytes] bytes: bit c of byte c / 8 set when it may see cluster c.
@export var rows: PackedByteArray = PackedByteArray()
@export var row_bytes: int = 0
## Clusters in the source map.
@export var clusters: int = 0
## Outside this box every point answers visible. Empty: no bound.
@export var bounds: AABB = AABB()

## Identifies this set's contents to the native core, which keeps its own copy: a new value per
## instance and per rebuild. Never saved.
var serial: int = 0

static var _serials: int = 0


func _init() -> void:
	_bump()


func _bump() -> void:
	_serials += 1
	serial = _serials


func describe() -> Dictionary:
	var seen := 0
	for b in rows:
		var v := b
		while v:
			seen += v & 1
			v >>= 1
	return {
		"clusters": clusters, "nodes": nodes.size() / 3, "leaves": leaf_cluster.size(),
		"seen_share": snappedf(float(seen) / float(maxi(1, clusters * clusters)), 0.001),
		"bytes": planes.size() * 4 + nodes.size() * 4 + leaf_cluster.size() * 4 + rows.size(),
	}


## Hand-made rooms on a grid: [param cell_cluster] per cell (x fastest, then y, then z; -1 solid), [param sees] per cluster the clusters it
## sees (Array or PackedInt32Array; itself always, made mutual). Builds a tree halving the grid's longest side down to cells; outside answers
## visible. For tests and games that lay out their own rooms.
static func from_cells(
	grid_origin: Vector3, size: float, grid_dims: Vector3i, cell_cluster: PackedInt32Array, sees: Array
) -> GSNetVisibility:
	var out := GSNetVisibility.new()
	var count := sees.size()
	out.clusters = count
	out.row_bytes = (count + 7) >> 3
	var blank := PackedByteArray()
	var _r := blank.resize(count * out.row_bytes)
	out.rows = blank
	for c in count:
		out._see(c, c)
		for other: int in sees[c]:
			if other >= 0 and other < count:
				out._see(c, other)
				out._see(other, c)
	out.leaf_cluster = cell_cluster.duplicate()
	out.bounds = AABB(grid_origin, Vector3(grid_dims) * size)
	out.head = 0
	out._split(grid_origin, size, grid_dims, Vector3i.ZERO, grid_dims)
	out._bump()
	return out


func _see(from: int, to: int) -> void:
	rows[from * row_bytes + (to >> 3)] |= 1 << (to & 7)


## A node splitting cells [param lo] .. [param hi] (exclusive) at the middle of its longest side,
## returning its child reference: a node index, or -1 - cell for a single cell.
func _split(grid_origin: Vector3, size: float, grid_dims: Vector3i, lo: Vector3i, hi: Vector3i) -> int:
	var span := hi - lo
	if span.x <= 1 and span.y <= 1 and span.z <= 1:
		return -1 - (lo.x + grid_dims.x * (lo.y + grid_dims.y * lo.z))
	var axis := 0 if span.x >= span.y and span.x >= span.z else (1 if span.y >= span.z else 2)
	var mid := lo[axis] + span[axis] / 2
	var index := nodes.size() / 3
	var plane := planes.size() / 4
	var normal := Vector3.ZERO
	normal[axis] = 1.0
	planes.append_array(PackedFloat32Array([normal.x, normal.y, normal.z, grid_origin[axis] + float(mid) * size]))
	nodes.append_array(PackedInt32Array([plane, 0, 0]))
	var upper_lo := lo
	upper_lo[axis] = mid
	var lower_hi := hi
	lower_hi[axis] = mid
	var front := _split(grid_origin, size, grid_dims, upper_lo, hi)
	var back := _split(grid_origin, size, grid_dims, lo, lower_hi)
	nodes[index * 3 + 1] = front
	nodes[index * 3 + 2] = back
	return index


## From a BSP's visibility, the arrays of [code]GSMapBspMesh[/code]'s [code]vis[/code] record (metres, Godot axes): [param map_planes] nx ny nz d,
## [param map_nodes] plane front back, [param map_leaf_cluster] per leaf, [param pvs] Quake-compressed rows at [param pvs_offsets] (-1 sees all),
## [param map_head] the root. Milliseconds: rows decoded once, nothing baked per position.
# hot-script: rules runs when maps are listed, built, baked or loaded. Per-tick work here: WRITE IT IN RUST.
static func bake_bsp(
	map_planes: PackedFloat32Array, map_nodes: PackedInt32Array, map_leaf_cluster: PackedInt32Array,
	cluster_count: int, pvs_offsets: PackedInt32Array, pvs: PackedByteArray, map_head: int,
	map_bounds: AABB = AABB()
) -> GSNetVisibility:
	var out := GSNetVisibility.new()
	out.planes = map_planes
	out.nodes = map_nodes
	out.leaf_cluster = map_leaf_cluster
	out.head = map_head
	out.bounds = map_bounds
	out.clusters = cluster_count
	out.row_bytes = (cluster_count + 7) >> 3
	var decoded := PackedByteArray()
	for c in cluster_count:
		var row := decode_row(pvs, pvs_offsets[c] if c < pvs_offsets.size() else -1, out.row_bytes)
		row[c >> 3] |= 1 << (c & 7)
		decoded.append_array(row)
	out.rows = decoded
	out._bump()
	return out


## [method bake_bsp] from a [code]GSMapBspMesh[/code] (duck-typed: GameSpice Net does not depend on
## GameSpice Map) whose manifest has a [code]vis[/code] record. Null when it has none.
static func from_gs_map_mesh(mesh: Object, map_bounds: AABB = AABB()) -> GSNetVisibility:
	var info: Dictionary = (mesh.get("manifest") as Dictionary).get("vis", {})
	if int(info.get("clusters", 0)) <= 0:
		return null
	return bake_bsp(
		(mesh.call("vis_bytes", "planes", 16) as PackedByteArray).to_float32_array(),
		(mesh.call("vis_bytes", "nodes", 12) as PackedByteArray).to_int32_array(),
		(mesh.call("vis_bytes", "leaf_cluster") as PackedByteArray).to_int32_array(),
		int(info["clusters"]),
		(mesh.call("vis_bytes", "pvs_offsets") as PackedByteArray).to_int32_array(),
		mesh.call("vis_bytes", "pvs", 1),
		int(info.get("head", 0)), map_bounds
	)


## One cluster's PVS row, [param bytes] long, from Quake-compressed [param pvs] at [param offset]
## (-1, or past the end: every bit set).
static func decode_row(pvs: PackedByteArray, offset: int, bytes: int) -> PackedByteArray:
	var out := PackedByteArray()
	var _r := out.resize(bytes)
	if offset < 0 or offset >= pvs.size():
		out.fill(0xFF)
		return out
	var p := offset
	var o := 0
	while o < bytes and p < pvs.size():
		var b := pvs[p]
		if b != 0:
			out[o] = b
			o += 1
			p += 1
		else:
			o += pvs[p + 1] if p + 1 < pvs.size() else bytes
			p += 2
	return out
