@tool
extends RefCounted

const PERF := preload("res://addons/better-tile-editor/Perf.gd")
const SupportLayers := preload("res://addons/better-tile-editor/SupportLayers.gd")

const ExemplarTerrain := preload("res://addons/better-tile-editor/ExemplarTerrain.gd")
const CliffData := preload("res://addons/better-tile-editor/CliffData.gd")
const CliffPattern := preload("res://addons/better-tile-editor/CliffPattern.gd")

const FACES_LAYER_NAME := "_CliffFaces"
const FACES_LAYER_SCRIPT := "res://addons/better-tile-editor/CliffFacesLayer.gd"


## Returns the explicit wall heighs, or -1 when unset.
static func explicit_rows(tm: TileMapLayer) -> int:
	var faces := SupportLayers.find_layer(tm, FACES_LAYER_NAME) if tm != null else null
	if faces == null:
		return -1
	var v = faces.get("cliffRows")
	return v if typeof(v) == TYPE_INT and v >= 0 else -1


static func rows_for(tm: TileMapLayer) -> int:
	var rows := explicit_rows(tm)
	return rows if rows >= 0 else level_of(tm)


## A negative value clears the height override.
static func set_rows_override(tm: TileMapLayer, rows: int) -> void:
	var faces := find_faces(tm)
	if faces == null:
		faces = faces_layer(tm, true)
	if faces != null:
		faces.set("cliffRows", rows)

## Reserve two z slots per level: ground above its faces and above the previous level.
const LEVEL_Z_BASE := 0
const LEVEL_Z_STRIDE := 2


static func z_for_level(level: int) -> int:
	return LEVEL_Z_BASE + level * LEVEL_Z_STRIDE


## A layer with this meta keeps the z index set on it; its level no longer moves it.
const FIXED_Z_META := &"_better_terrain_fixed_z"


static func z_fixed(tm: Node) -> bool:
	return tm != null and bool(tm.get_meta(FIXED_Z_META, false))


static func _terrain_indices(bt, ts: TileSet, name: String) -> Array:
	var out := []
	for i in bt.terrain_count(ts):
		if bt.get_terrain(ts, i).get("name", "") == name:
			out.append(i)
	return out


static func is_level(n: Node) -> bool:
	if n == null or not (n is TileMapLayer):
		return false
	# A map whose layers keep a hand-set z (the game's own layering) opts out of cliff levels.
	if n.get_parent() != null and bool(n.get_parent().get_meta(&"_better_terrain_no_levels", false)):
		return false
	if SupportLayers.find_layer(n, FACES_LAYER_NAME) != null:
		return true
	return _paints_cliff_terrain(n)


## Whether the Level control may act on this layer. A layer only takes part in the stack once it has a
## faces layer or paints cliff terrain, but setting its level is what creates that faces layer, so the
## control cannot wait for it.
static func can_set_level(n: Node) -> bool:
	if n == null or not (n is TileMapLayer) or str(n.name) == FACES_LAYER_NAME:
		return false
	return not (n.get_parent() != null and bool(n.get_parent().get_meta(&"_better_terrain_no_levels", false)))


## Per-layer answers of _paints_cliff_terrain while a rebuild pass runs (null outside one). Every layer's
## rebuild asks it for all its siblings, and each answer scans the whole layer.
static var _paints_cache = null


## Start caching _paints_cliff_terrain: the layers' own cells must not change until end_pass_cache.
static func begin_pass_cache() -> void:
	_paints_cache = {}


static func end_pass_cache() -> void:
	_paints_cache = null


static func _paints_cliff_terrain(tm: TileMapLayer) -> bool:
	if _paints_cache == null:
		return _scan_paints_cliff_terrain(tm)
	var id := tm.get_instance_id()
	if not _paints_cache.has(id):
		_paints_cache[id] = _scan_paints_cliff_terrain(tm)
	return _paints_cache[id]


static func _scan_paints_cliff_terrain(tm: TileMapLayer) -> bool:
	var t := PERF.begin()
	var r := _scan_paints_cliff_terrain_timed(tm)
	PERF.end("cliff.paints_scan", t, tm.name)
	return r


static func _scan_paints_cliff_terrain_timed(tm: TileMapLayer) -> bool:
	var ts := tm.tile_set
	if ts == null:
		return false
	var tc := PERF.begin()
	var names: Array = CliffData.all_configs(ts).keys()
	PERF.end("cliff.all_configs", tc)
	if names.is_empty():
		return false
	var meta: Dictionary = ts.get_meta(&"_better_terrain", {})
	var terrains: Array = meta.get("terrains", [])
	var wanted := {}
	for i in terrains.size():
		if str(terrains[i][0]) in names:
			wanted[i] = true
	if wanted.is_empty():
		return false
	for c in tm.get_used_cells():
		if not ts.has_source(tm.get_cell_source_id(c)):
			continue
		var td: TileData = tm.get_cell_tile_data(c)
		if td == null or not td.has_meta(&"_better_terrain"):
			continue
		var m = td.get_meta(&"_better_terrain")
		if m is Dictionary and wanted.has(int(m.get("type", -1))):
			return true
	return false


static func explicit_level(n: Node) -> int:
	var faces := SupportLayers.find_layer(n, FACES_LAYER_NAME)
	if faces == null:
		return -1
	var v = faces.get("cliffLevel")
	return v if typeof(v) == TYPE_INT and v >= 0 else -1


static func level_of(tm: Node) -> int:
	if not is_level(tm):
		return 0
	var parent := tm.get_parent()
	if parent == null:
		return max(0, explicit_level(tm))
	var level := -1
	for c in parent.get_children():
		if not is_level(c):
			continue
		var e := explicit_level(c)
		if e >= 0:
			level = e
		else:
			level += 1
		if c == tm:
			return level
	return 0


## Read-only lookup; faces_layer may create, migrate or reposition nodes.
static func find_faces(tm: TileMapLayer) -> TileMapLayer:
	if tm == null:
		return null
	return SupportLayers.find_layer(tm, FACES_LAYER_NAME)


## Mutates the scene tree; use find_faces during drawing or selection changes.
static func faces_layer(tm: TileMapLayer, create := false) -> TileMapLayer:
	if tm == null:
		return null

	var parent := tm.get_parent()
	if parent != null:
		var stray := parent.get_node_or_null(NodePath("%s%s" % [tm.name, FACES_LAYER_NAME]))
		if stray is TileMapLayer:
			parent.remove_child(stray)
			stray.queue_free()

	var existing := SupportLayers.find_layer(tm, FACES_LAYER_NAME)
	if existing != null:
		SupportLayers.prepare(existing)
		if existing.get_script() == null:
			existing.set_script(load(FACES_LAYER_SCRIPT))
		_place_behind(existing)
		return existing
	if not create:
		return null

	var l := TileMapLayer.new()
	l.set_script(load(FACES_LAYER_SCRIPT))
	l.name = FACES_LAYER_NAME
	SupportLayers.prepare(l)
	l.tile_set = tm.tile_set
	l.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	tm.add_child(l)
	if tm.owner != null:
		l.owner = tm.owner
	_place_behind(l)
	return l


static func _place_behind(l: TileMapLayer) -> void:
	if not l.z_as_relative:
		l.z_as_relative = true
	if l.z_index != -1:
		l.z_index = -1
	if l.show_behind_parent:
		l.show_behind_parent = false


static func _layers_above(tm: Node, level: int) -> Array:
	var out := []
	var parent := tm.get_parent()
	if parent == null:
		return out
	var levels := _levels(parent)
	for c: Node in levels:
		if c != tm and levels[c] > level:
			out.append(c)
	return out


## Every level layer's level in one pass, as level_of counts them: asking level_of for each
## sibling walks the siblings again for each.
static func _levels(parent: Node) -> Dictionary:
	var out := {}
	var level := -1
	for c in parent.get_children():
		if not is_level(c):
			continue
		var e := explicit_level(c)
		level = e if e >= 0 else level + 1
		out[c] = level
	return out


## Only higher levels suppress face cells; ground on this level may cover them visually.
static func _covering_layers(tm: Node, level: int) -> Array:
	return _layers_above(tm, level)


static func _covered_from_above(above: Array, coord: Vector2i) -> bool:
	for l in above:
		if l.get_cell_source_id(coord) != -1:
			return true
	return false


## Erases the face cells a rebuild did not write.
static func _erase_stale(tm: TileMapLayer, touched: Dictionary, dry_run: bool) -> void:
	var faces := faces_layer(tm, false)
	if faces == null or dry_run:
		return
	for c in faces.get_used_cells():
		if not touched.has(c):
			faces.erase_cell(c)


static func _drop_if_empty(tm: TileMapLayer, dry_run: bool) -> void:
	if dry_run:
		return
	var l := SupportLayers.find_layer(tm, FACES_LAYER_NAME)
	if l == null or not l.get_used_cells().is_empty():
		return
	# Keep empty nodes with explicit settings, including a zero wall height.
	var rows = l.get("cliffRows")
	var level = l.get("cliffLevel")
	if (rows != null and int(rows) >= 0) or (level != null and int(level) >= 0):
		return
	tm.remove_child(l)
	l.queue_free()


static func rebuild(tm: TileMapLayer, bt, dry_run := false) -> Dictionary:
	var report := {"written": 0, "cleared": 0, "conflicts": [], "missing": {}, "covered": 0}
	var ts := tm.tile_set if tm else null
	if ts == null:
		return report

	var tp := PERF.begin()
	var faces := faces_layer(tm, false)
	PERF.end("cliff.faces_layer", tp)
	tp = PERF.begin()
	var previous: int = faces.get_used_cells().size() if faces != null else 0
	PERF.end("cliff.used_cells_prev", tp, "%d" % previous)

	tp = PERF.begin()
	var level := level_of(tm)
	PERF.end("cliff.level_of", tp)
	tp = PERF.begin()
	var covering := _covering_layers(tm, level)
	PERF.end("cliff.covering", tp)
	var rows := rows_for(tm)

	if not dry_run and is_level(tm) and not z_fixed(tm):
		var ground_z := z_for_level(level)
		if ground_z > 9:
			push_warning("[BetterTerrain] %s is level %d, which puts its ground at z=%d, outside the 0-9 band (it holds 5 levels). Wall height is the terrain's cliff height, not the level." % [tm.name, level, ground_z])
		if tm.z_index != ground_z or not tm.z_as_relative:
			tm.z_as_relative = true
			tm.z_index = ground_z

	if SupportLayers.is_frozen(faces):
		report["frozen"] = true
		return report

	if level <= 0 and explicit_rows(tm) <= 0:
		if faces != null and not dry_run:
			faces.clear()
		report.cleared = previous
		_drop_if_empty(tm, dry_run)
		return report

	# Faces are overwritten in place and only the stale ones erased: clearing and rewriting
	# them all fires the layer's changed signal on every rebuild, even when nothing moved.
	var touched := {}

	tp = PERF.begin()
	var wanted := {}
	for terrain_name in CliffData.all_configs(ts).keys():
		for index in _terrain_indices(bt, ts, terrain_name):
			wanted[index] = terrain_name
	PERF.end("cliff.wanted", tp)
	if wanted.is_empty():
		_erase_stale(tm, touched, dry_run)
		_drop_if_empty(tm, dry_run)
		return report
	var by_terrain := {}
	# Exemplar rims extend the plateau, so their cells also start cliff faces.
	var sources: Array = [tm]
	var edges := SupportLayers.find_layer(tm, ExemplarTerrain.EDGES_LAYER_NAME)
	if edges != null:
		sources.append(edges)
	# Seams are no plateau and take no face: the wall breaks there.
	var seams: Dictionary = bt.seams(tm)
	var seen := seams.duplicate()
	tp = PERF.begin()
	for layer in sources:
		for c in layer.get_used_cells():
			if seen.has(c):
				continue
			var t: int = bt.get_cell(layer, c)
			if wanted.has(t):
				seen[c] = true
				if not by_terrain.has(t):
					by_terrain[t] = []
				by_terrain[t].append(c)

	PERF.end("cliff.scan_cells", tp)
	tp = PERF.begin()
	for index in by_terrain:
		var terrain_name: String = wanted[index]
		var cfg := CliffData.config_of(ts, terrain_name)
		var cells: Array = by_terrain[index]

		var plateau := {}
		for c in cells:
			plateau[c] = true
		var face_map := CliffData.face_map(cells, rows)
		_drop_seam_walls(face_map, seams)
		if CliffPattern.is_pattern(cfg):
			_write_pattern(tm, ts, cfg, plateau, face_map, rows, covering, report, dry_run, touched)
			continue
		var runs := CliffData.slot_runs(plateau, face_map)

		for f in face_map.keys():
			if _covered_from_above(covering, f):
				report.covered += 1
				continue
			var row: String = face_map[f].row
			var case_name: String = runs[f].case
			var tile := CliffData.resolve_tile(cfg, row, case_name)
			if tile.is_empty():
				var k := CliffData.slot_key(row, case_name)
				report.missing[k] = report.missing.get(k, 0) + 1
				continue

			if tm.get_cell_source_id(f) != -1:
				report.conflicts.append(f)

			var from_bottom: bool = bool(cfg.get("from_bottom", false))
			# Measure from the matrix bottom without clamping, or its last row repeats twice.
			var vphase: int = int(face_map[f].rise) - CliffData.matrix_foot(tile, row) if from_bottom else int(face_map[f].band)
			var coord := CliffData.block_coord(tile, int(runs[f].phase), vphase, from_bottom)
			var src := ts.get_source(int(tile.source_id)) as TileSetAtlasSource
			if src != null and not src.has_tile(coord):
				coord = tile.coord
			if not dry_run:
				if faces == null:
					faces = faces_layer(tm, true)
				faces.set_cell(f, int(tile.source_id), coord)
				touched[f] = true
			report.written += 1

	PERF.end("cliff.write_faces", tp)
	report.cleared = maxi(0, previous - report.written)
	tp = PERF.begin()
	_erase_stale(tm, touched, dry_run)
	_drop_if_empty(tm, dry_run)
	PERF.end("cliff.drop_if_empty", tp)
	return report


## A wall that would run through a seam is left out whole, not cut short around the seam.
static func _drop_seam_walls(face_map: Dictionary, seams: Dictionary) -> void:
	if seams.is_empty():
		return
	var walls := {}
	for f in seams:
		if face_map.has(f):
			walls[Vector2i(f.x, int(face_map[f].edge))] = true
	if walls.is_empty():
		return
	for f in face_map.keys():
		if walls.has(Vector2i(f.x, int(face_map[f].edge))):
			face_map.erase(f)


static func _write_pattern(tm: TileMapLayer, ts: TileSet, cfg: Dictionary, plateau: Dictionary, face_map: Dictionary, rows: int, covering: Array, report: Dictionary, dry_run: bool, touched: Dictionary) -> void:
	var runs := CliffPattern.runs_of(plateau, face_map)
	var faces := faces_layer(tm, false)
	for f in face_map.keys():
		if _covered_from_above(covering, f):
			report.covered += 1
			continue
		var rise: int = int(face_map[f].rise)
		var tile := CliffPattern.tile_for(cfg, runs[f], rows - 1 - rise, rise, rows)
		if tile.is_empty():
			report.missing["pattern/body"] = report.missing.get("pattern/body", 0) + 1
			continue
		var src := ts.get_source(int(tile.source_id)) as TileSetAtlasSource
		if src != null and not src.has_tile(tile.coord):
			report.missing["pattern/outside the atlas"] = report.missing.get("pattern/outside the atlas", 0) + 1
			continue
		if tm.get_cell_source_id(f) != -1:
			report.conflicts.append(f)
		if not dry_run:
			if faces == null:
				faces = faces_layer(tm, true)
			faces.set_cell(f, int(tile.source_id), tile.coord)
			touched[f] = true
		report.written += 1
