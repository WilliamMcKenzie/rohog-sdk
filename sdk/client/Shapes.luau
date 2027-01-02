--!strict
-- The shapes of models. Each is read or measured once per game, and only sent when the server asks for it.
local AssetService = game:GetService("AssetService")
local EncodingService = game:GetService("EncodingService")

local Common = require(script.Parent.Common)
local hub, remote, MESH_POINTS, SLICE, SLICE_WAIT, SCAN_HOME, r2 = Common.hub, Common.remote, Common.MESH_POINTS, Common.SLICE, Common.SLICE_WAIT, Common.SCAN_HOME, Common.r2
local r3, hex, want, trouble, newId, clean, place = Common.r3, Common.hex, Common.want, Common.trouble, Common.newId, Common.clean, Common.place
local RUSH = Common.RUSH
local pack, spent, askNow = Common.pack, Common.spent, Common.ask -- wantScan has an ask of its own

-- Shapes go by a key made from their content, so every session and every player agrees on it.
-- The server keeps a list of the keys it has, and asks a player only for the ones that are new.
type Shape = { content: any, part: BasePart?, data: buffer?, rank: number?, id: string? }
local shapes: { [string]: Shape } = {}
local allUses: { any } = {}
local function use(id: any, key: string)
	table.insert(hub.batch.uses, { id, key })
	table.insert(allUses, { id, key })
end
local function hash(text: string): string
	local raw = EncodingService:ComputeStringHash(text, Enum.HashAlgorithm.Sha256)
	return (string.gsub(string.sub(raw, 1, 12), ".", function(c)
		return string.format("%02x", string.byte(c))
	end))
end
local meshSent: { [any]: number } = {}
local function wantMesh(id: any): any
	if id and id ~= "other" and hub.rank < (meshSent[id] or math.huge) / 4 then
		meshSent[id] = hub.rank
		want(id)
	end
	return id
end

-- Models a game builds in code have no asset ID, so their shape is read once and saved.
-- Copies share the same content, which is how they are told apart.
local built: { [string]: { { content: any, id: string, kept: boolean?, idle: boolean? } } } = {} -- kept: also shown in the UI
local readQueue: { { id: string, content: any, rank: number, part: BasePart?, score: number? } } = {}
local function builtMesh(part: any): string
	local ok, size = pcall(function()
		return tostring(part.MeshSize)
	end)
	local shelf = if ok then size else ""
	built[shelf] = built[shelf] or {}
	for _, one in built[shelf] do
		if one.content == part.MeshContent then
			one.kept, one.idle = one.kept or not part:IsDescendantOf(workspace), nil
			return one.id
		end
	end
	local id = "m" .. newId()
	table.insert(built[shelf], { content = part.MeshContent, id = id, kept = not part:IsDescendantOf(workspace) })
	table.insert(readQueue, { id = id, content = part.MeshContent, rank = hub.rank, part = part })
	return id
end

-- Long reads are spread over frames.
local function openMesh(content: any): any
	if content.SourceType == Enum.ContentSourceType.Object then
		return content.Object or error("this model is gone")
	end
	hub.opening += 1
	local ok, mesh = pcall(function()
		return AssetService:CreateEditableMeshAsync(content)
	end)
	hub.opening -= 1
	return ok and mesh or error(if ok then "no memory for this model" else mesh, 0)
end
local function closeMesh(mesh: any, content: any)
	if content.SourceType ~= Enum.ContentSourceType.Object then
		mesh:Destroy()
	end
end

-- A short summary of a model: its counts, plus points and colours picked evenly from all over it.
-- Enough to tell models apart without reading every point.
local function meshKey(mesh: any): string
	local PICKS = 64
	local vertices, faces = mesh:GetVertices(), mesh:GetFaces()
	if #vertices == 0 or #vertices > MESH_POINTS then
		error("too many points")
	end
	local out: { any } = { #vertices, #faces, #mesh:GetBones() }
	for i = 1, #vertices, math.max(1, #vertices // PICKS) do
		local p = mesh:GetPosition(vertices[i])
		for _, value in { p.X, p.Y, p.Z } do
			table.insert(out, string.format("%d", math.floor(value * 1000 + 0.5)))
		end
	end
	for i = 1, #faces, math.max(1, #faces // PICKS) do
		local color = mesh:GetFaceColors(faces[i])[1]
		table.insert(out, if color then hex(mesh:GetColor(color) or Color3.new(1, 1, 1)) else "-")
	end
	return "m" .. hash(table.concat(out, ","))
end

-- Reads many points, colors or corners of a model in one go. A Roblox that can't do that yet reads them one by one.
local function readAll(mesh: any, ids: { number }, rest: () -> (), one: (id: number) -> any): ({ any }, { any }?)
	local out, others = {}, nil :: { any }?
	Common.handfuls(ids, rest, function(some)
		local ok, values, more = pcall(mesh.BatchGetValues, mesh, some)
		if ok and values then
			table.move(values, 1, #values, #out + 1, out)
			if more then
				others = others or {}
				table.move(more, 1, #more, #others + 1, others)
			end
			return
		end
		for _, id in some do
			table.insert(out, one(id))
		end
	end)
	return out, others
end
local function readCorners(mesh: any, kind: string, faces: { number }, rest: () -> (), one: (face: number) -> any): { any }
	local out = {}
	Common.handfuls(faces, rest, function(some)
		local ok, corners = pcall(function()
			return mesh:BatchGetFaceAttributes((Enum :: any).MeshAttribute[kind], some)
		end)
		if ok and corners then
			table.move(corners, 1, #corners, #out + 1, out)
			return
		end
		for _, face in some do
			table.insert(out, one(face))
		end
	end)
	return out
end
local function readMesh(mesh: any, rest: () -> ()): any
	local vertices = mesh:GetVertices()
	local out: any = { points = {}, faces = {} }
	local index, palette, colorAt, faceColors = {}, {}, {}, {}
	local colorName: { [number]: string } = {}
	local ids = mesh:GetColors()
	local shades, alphas = readAll(mesh, ids, rest, function(id)
		return mesh:GetColor(id)
	end)
	for i, id in ids do
		local alpha = (if alphas then alphas[i] else mesh:GetColorAlpha(id)) or 1
		colorName[id] = hex(shades[i] or Color3.new(1, 1, 1)) .. if alpha < 0.995 then string.format("%02x", math.round(alpha * 255)) else ""
		rest()
	end
	local function colorIndex(color: number?): number
		local text = if color then colorName[color] or "#ffffff" else "#ffffff"
		if not colorAt[text] then
			table.insert(palette, text)
			colorAt[text] = #palette - 1
		end
		return colorAt[text]
	end
	local places = readAll(mesh, vertices, rest, function(id)
		return mesh:GetPosition(id)
	end)
	for i, vertex in vertices do
		index[vertex] = i - 1
		local p = places[i]
		table.insert(out.points, r3(p.X))
		table.insert(out.points, r3(p.Y))
		table.insert(out.points, r3(p.Z))
		rest()
	end
	local list = mesh:GetFaces()
	local corners = readCorners(mesh, "Vertex", list, rest, function(face)
		return mesh:GetFaceVertices(face)
	end)
	local tints = readCorners(mesh, "Color", list, rest, function(face)
		return mesh:GetFaceColors(face)
	end)
	for at, around in corners do
		local colors = tints[at] or {}
		for i = 2, #around - 1 do
			for _, corner in { 1, i, i + 1 } do
				table.insert(out.faces, index[around[corner]])
				table.insert(faceColors, colorIndex(colors[corner]))
			end
		end
		rest()
	end
	if #palette > 1 or palette[1] ~= "#ffffff" then
		out.palette, out.faceColors = palette, faceColors
	end
	local bones = mesh:GetBones()
	if #bones > 0 then
		local order = {}
		out.bones, out.joints, out.weights = {}, {}, {}
		for i, bone in bones do
			order[bone] = i - 1
			table.insert(out.bones, { name = clean(mesh:GetBoneName(bone)), at = place(mesh:GetBoneCFrame(bone)) })
		end
		for _, vertex in vertices do
			local joints, weights = mesh:GetVertexBones(vertex), mesh:GetVertexBoneWeights(vertex)
			for k = 1, 4 do
				table.insert(out.joints, if joints[k] then order[joints[k]] or 0 else 0)
				table.insert(out.weights, if joints[k] then r2(weights[k] or 0) else 0)
			end
			rest()
		end
	end
	return out
end

-- Many models can't be read, so their shape is measured: rays from six sides, once per model,
-- against a hidden copy. Every ray gives a depth, and the replay rebuilds a solid from them.
local SCAN = 20 -- rays along each edge
local scanIds: { [string]: number } = {}
local AXES = { { "X", "Y", "Z" }, { "Y", "X", "Z" }, { "Z", "X", "Y" } }

local function bonesOf(part: Instance): { Bone }
	local list: { Bone } = {}
	for _, object in part:GetDescendants() do
		if object:IsA("Bone") then
			table.insert(list, object)
		end
	end
	return list
end

-- With `soon` false, the measuring waits until reading the real shape has failed.
local spare: { [string]: () -> () } = {}
local function wantScan(part: any, mesh: string?, soon: boolean): number?
	local s = part.Size
	local key = mesh or string.format("%s %.1f %.1f %.1f", part.Name, s.X, s.Y, s.Z)
	if not scanIds[key] then
		scanIds[key] = newId()
		local rank = hub.rank
		local function ask()
			-- Models without an ID can change when the game is updated, so the version is part of the key.
			local own = if mesh and string.sub(mesh, 1, 1) ~= "m"
				then mesh
				else string.format("%d %s %.3f %.3f %.3f", game.PlaceVersion, part.Name, s.X, s.Y, s.Z)
			local shape = "s" .. hash(own)
			shapes[shape] = { content = nil, part = part }
			use(scanIds[key], shape)
			-- The server only asks for this if it can't read the real shape itself.
			want(if own == mesh then shape .. "|" .. mesh else shape, rank)
		end
		if soon then
			ask()
		else
			spare[key] = ask
		end
	end
	return scanIds[key]
end

local function scanShape(copy: BasePart): any
	-- The copy gets exact collisions, whatever the game chose. Works for meshes built in code too.
	if copy:IsA("MeshPart") and copy.CollisionFidelity ~= Enum.CollisionFidelity.PreciseConvexDecomposition then
		local ok, exact = pcall(function()
			return AssetService:CreateMeshPartAsync(copy.MeshContent, {
				CollisionFidelity = Enum.CollisionFidelity.PreciseConvexDecomposition,
			})
		end)
		if ok then
			exact.Size = copy.Size
			copy:Destroy()
			copy = exact
		end
	end
	if (copy :: any).CollisionFidelity == Enum.CollisionFidelity.Box then
		copy:Destroy()
		error("a plain box")
	end
	local room = Instance.new("WorldModel")
	room.Name, copy.Transparency = "RohogScan", 1
	copy.Anchored, copy.CanQuery, copy.CanCollide, copy.CFrame = true, true, true, CFrame.identity
	copy.Parent = room
	room.Parent = SCAN_HOME
	local size, out, hits, began = copy.Size, table.create(SCAN * SCAN * 6), 0, os.clock()
	for _, axis in AXES do
		for _, side in { -1, 1 } do
			for row = 0, SCAN - 1 do
				if os.clock() - began > 0.001 then
					task.wait()
					began = os.clock()
				end
				for column = 0, SCAN - 1 do
					local at: any, way: any = { X = 0, Y = 0, Z = 0 }, { X = 0, Y = 0, Z = 0 }
					local depth = (size :: any)[axis[1]]
					at[axis[1]], way[axis[1]] = side * (depth / 2 + 0.05), -side * (depth + 0.1)
					at[axis[2]] = ((row + 0.5) / SCAN - 0.5) * (size :: any)[axis[2]]
					at[axis[3]] = ((column + 0.5) / SCAN - 0.5) * (size :: any)[axis[3]]
					local hit = room:Raycast(Vector3.new(at.X, at.Y, at.Z), Vector3.new(way.X, way.Y, way.Z))
					local value = 4095 -- nothing there
					if hit then
						hits += 1
						value = math.clamp(math.round((hit.Distance - 0.05) / depth * 4000), 0, 4000)
					end
					table.insert(out, string.char(48 + value // 64, 48 + value % 64))
				end
			end
		end
	end
	room:Destroy()
	if hits == 0 then
		error("nothing to measure")
	end
	return { n = SCAN, depth = table.concat(out) }
end

-- Opening a model takes Roblox a frame or more, so in a rush several are opened at the same time.
local HANDS = if RUSH then 6 else 1
local function work(job: () -> ())
	for _ = 1, HANDS do
		task.spawn(job)
	end
end

-- Names each new model, the largest on screen first. To tell models apart they have to be opened, and the time Roblox takes for
-- that comes on top of ours and can't be measured here: about 0.3 ms on a fast computer, several times that on a phone. So one a
-- frame. While the device can't keep up, Rohog can ask for a larger gap (modelGap). That is easier on a phone, but somebody who
-- leaves early then has grey boxes in the replay. What stands out on screen never waits longer than every other frame.
-- In a rush, as many as fit in a few milliseconds. In Roblox's menu nobody plays and the player may be about to leave, so there
-- MENU_AT_ONCE are opened at the same time.
local STANDS_OUT = -1 -- a score: in front of the camera, and a quarter as large as it is far away
local MENU_AT_ONCE = 6
local lastScore = 0
-- The camera moves on while they wait, such as in an intro, so their order is worked out again twice a second: how large each one
-- is from here, and what is in front of the camera first.
local sortedAt = 0
local function sortQueue()
	local camera = workspace.CurrentCamera
	if not camera or os.clock() - sortedAt < 0.5 then
		return
	end
	sortedAt = os.clock()
	local eye, look = camera.CFrame.Position, camera.CFrame.LookVector
	for _, one in readQueue do
		local part = one.part
		if part and part:IsDescendantOf(workspace) then
			local away, size = part.Position - eye, part.Size.Magnitude
			one.score = if one.rank <= 1 then -math.huge else -size / (away.Magnitude + 5) * (if away:Dot(look) > -size then 4 else 1)
		else
			one.score = nil
		end
	end
	spent("sort", os.clock() - sortedAt)
end
local function nameOne(): boolean
	sortQueue()
	local first, best = 1, math.huge
	for index, one in readQueue do
		local score = one.score or (if one.rank <= 1 then -math.huge else -1 / one.rank) -- the player's own things and the UI come first
		if score < best then
			first, best = index, score
		end
	end
	lastScore = best
	local read = table.remove(readQueue, first)
	if not read then
		return false
	end
	local ok, problem = pcall(function()
		local mesh = openMesh(read.content)
		local before = os.clock()
		local fine, key = pcall(meshKey, mesh)
		spent("names", os.clock() - before)
		closeMesh(mesh, read.content)
		if not fine then
			error(key, 0)
		end
		shapes[key] = { content = read.content, part = nil, rank = read.rank, id = read.id }
		use(read.id, key)
		want(key, read.rank)
		if read.rank < 6 or RUSH and #readQueue % 20 == 0 then -- fills much of the view, so it doesn't wait for the next batch: the player may leave
			askNow()
		end
	end)
	if not ok then
		if spare[read.id] then
			spare[read.id]()
		end
		trouble("model", problem)
	end
	spare[read.id] = nil
	return true
end
work(function()
	local began = os.clock()
	while true do
		if hub.menuOpen and not RUSH then
			for _ = 2, math.min(MENU_AT_ONCE, #readQueue) do
				task.spawn(nameOne)
			end
		end
		local read = nameOne()
		if not RUSH or not read or os.clock() - began > hub.slice then
			if not read then
				task.wait(0.1)
			elseif hub.menuOpen then
				task.wait()
			else
				Common.breather()
				for _ = 2, if not hub.slow then 1 elseif lastScore < STANDS_OUT then math.min(2, hub.modelGap) else math.max(hub.gap, hub.modelGap) do
					task.wait()
					if hub.menuOpen or not hub.slow then
						break
					end
				end
			end
			began = os.clock()
		end
	end
end)

-- Sends the shapes the server asked for in small slices, slowly unless in a rush.
local asked: { string } = {}
remote.OnClientEvent:Connect(function(what: string, key: any)
	if what == "send" and shapes[key] then
		table.insert(asked, key)
	elseif what == "send" then
		remote:FireServer("shape", key, 0) -- gone from the game since. Without an answer the server would hold its place for two minutes
	end
end)
work(function()
	local began = os.clock()
	while true do
		-- What matters most on screen goes first.
		local first = 1
		for index, other in asked do
			local one, best = shapes[other], shapes[asked[first]]
			if one and (not best or (one.rank or 50) < (best.rank or 50)) then
				first = index
			end
		end
		local key = table.remove(asked, first)
		local shape = if key then shapes[key] else nil
		if key and shape then
			local ok, problem = pcall(function()
				local out: any, rest: any = nil, nil
				if shape.data then
					out = nil
				elseif shape.part then
					local copy = shape.part:Clone()
					copy:ClearAllChildren()
					out = scanShape(copy)
				else
					local mesh = openMesh(shape.content)
					rest = Common.turns("read") -- from here, as Roblox's own time isn't ours
					local fine, result = pcall(readMesh, mesh, rest)
					closeMesh(mesh, shape.content)
					if not fine then
						error(result, 0)
					end
					out = result
				end
				rest = rest or Common.turns("read")
				local data = shape.data or pack(Common.encodeSlowly(out, rest), true)
				rest(true)
				local size = buffer.len(data)
				local count = math.ceil(size / SLICE)
				for i = 1, count do
					local length = math.min(SLICE, size - (i - 1) * SLICE)
					local slice = buffer.create(length)
					buffer.copy(slice, 0, data, (i - 1) * SLICE, length)
					hub.sentBytes += length
					remote:FireServer("shape", key, i, count, slice)
					if not RUSH then
						task.wait(SLICE_WAIT * length / SLICE)
					end
				end
			end)
			if not ok then
				remote:FireServer("shape", key, 0)
				trouble("shape", problem)
			end
		end
		if not RUSH or not key or os.clock() - began > hub.slice then
			task.wait(if key then 0 else 0.1)
			began = os.clock()
		end
	end
end)

-- A game can go on building models for as long as it runs. One that no part has used for two full pictures in a row is let go of,
-- so Roblox can free it. used: the mesh of every part that is there now.
local function forgetShapes(used: { [any]: boolean })
	local gone: { [any]: boolean }, any = {}, false
	for shelf, list in built do
		for i = #list, 1, -1 do
			local one = list[i]
			if used[one.id] or one.kept or one.content.SourceType ~= Enum.ContentSourceType.Object then
				one.idle = nil
			elseif one.idle then
				gone[one.id], any = true, true
				scanIds[one.id] = nil
				table.remove(list, i)
			else
				one.idle = true
			end
		end
		if #list == 0 then
			built[shelf] = nil
		end
	end
	if not any then
		return
	end
	for key, shape in shapes do
		if shape.id and gone[shape.id] then
			shapes[key] = nil
		end
	end
	local kept = 0
	for i = 1, #allUses do
		local one = allUses[i]
		if not gone[one[1]] then
			kept += 1
			allUses[kept] = one
		end
	end
	for i = #allUses, kept + 1, -1 do
		allUses[i] = nil
	end
end

return {
	forgetShapes = forgetShapes, shapes = shapes, allUses = allUses, wantMesh = wantMesh, builtMesh = builtMesh, bonesOf = bonesOf, wantScan = wantScan,
}
