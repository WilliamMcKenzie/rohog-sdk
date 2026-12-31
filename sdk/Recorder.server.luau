--!strict
-- Rohog recorder, server side. Holds the last moments of each player in memory and posts them to
-- Rohog when that player leaves. Nothing else about a session is sent.
local AnalyticsService = game:GetService("AnalyticsService")
local AssetService = game:GetService("AssetService")
local EncodingService = game:GetService("EncodingService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local ADDRESS = "http://localhost:4870" -- filled in by sdk/build.py
local KEY = "" -- lets this game send recordings. It can't read any.

-- Roblox gives a server 500 requests a minute, shared with the game. This stays under 60,
-- plus one every two seconds while new models and pictures are saved.
local POST_EVERY = 1
local MAX_BODY = 900000 -- Roblox refuses request bodies over about 1 MB
local MAX_WAITING = 24000000 -- bytes held in memory while Rohog can't be reached
local MAX_MESSAGE = 1000000
local MAX_PLAYER = 8000000 -- bytes held for one player
local MAX_SHAPE = 850000
local RUSH = RunService:IsStudio() -- see Common: the first play in Studio should show everything
local AT_ONCE = if RUSH then 40 else 6 -- shapes one player sends at a time
local MESH_POINTS = 40000 -- largest mesh to read here
local PICTURE_SIDE = 400 -- pictures are shrunk to this many pixels
local READERS = 4 -- models and pictures fetched from Roblox at the same time
local MAX_OUTBOX = 4000000 -- bytes read but not sent yet

-- What one player's device can make this server do. A real one stays far below these, a tampered one can't get past them.
local MOST_MESSAGES = 200 -- a second
local MOST_ASKED = 6000 -- new models and pictures, for as long as this server runs
local MOST_SHAPES = 60000000 -- bytes of models, for as long as this server runs
local KEY_GAP = 3 -- seconds between two whole pictures
local SEND_LIMIT = 120 -- seconds a player who was asked for models may send nothing
local PER_PIECE = 64 -- bytes a piece of a recording takes besides its data

local root = script.Parent
local remote = root:WaitForChild("Send") :: RemoteEvent

local function request(method: string, path: string, body: string?, kind: string?): any
	local ok, answer = pcall(function()
		local headers: { [string]: string } = { ["Authorization"] = "Bearer " .. KEY }
		if kind then
			headers["Content-Type"] = kind
		end
		return HttpService:RequestAsync({
			Url = ADDRESS .. path,
			Method = method :: any,
			Headers = headers,
			Body = body,
		})
	end)
	if ok then
		return answer
	end
	return { Success = false, StatusCode = 0, Body = tostring(answer) }
end

------------------------------------------------------------------------------------- Settings

-- What Rohog already has, and how many players to record. Asked once, when the server starts.
local known: { [string]: boolean } = {}
local share = 0
local window = 15 -- seconds kept before a player leaves
local ready = false
local function connect(): boolean
	local answer = request("GET", "/v1/settings")
	if answer.Success then
		local ok, settings = pcall(function()
			return HttpService:JSONDecode(answer.Body)
		end)
		if ok and type(settings) == "table" then
			for _, key in settings.have or {} do
				known[key] = true
			end
			share = tonumber(settings.share) or 0
			window = math.clamp(tonumber(settings.window) or 15, 5, 300)
			return true
		end
	elseif string.find(tostring(answer.Body), "not enabled") then
		warn("[Rohog] Turn on Game Settings > Security > Allow HTTP Requests, then press Play again.")
	elseif answer.StatusCode == 401 then
		warn("[Rohog] This game's key was refused. Get a fresh Rohog file.")
	else
		warn("[Rohog] Can't reach Rohog at " .. ADDRESS .. ". Nothing is being recorded.")
	end
	return false
end

------------------------------------------------------------------------------------- Recording

-- A session is a list of parts. Each part starts with the whole picture at that moment, so older
-- parts can go once a newer one covers the window.
type Part = { full: number?, list: { string }, bytes: number }
type Session = { id: string, started: number, head: string, parts: { Part }, stopped: boolean, keyAt: number }
type Frame = { id: string, number: number, data: string }
local sessions: { [Player]: Session } = {}
local queue: { Frame } = {}
local waiting = 0
local posting = false

local function add(session: Session, data: string)
	local parts = session.parts
	local last = parts[#parts]
	table.insert(last.list, data)
	last.bytes += #data + PER_PIECE
	while parts[2] and parts[2].full and os.clock() - parts[2].full :: number >= window do
		table.remove(parts, 1)
	end
	local total = 0
	for _, part in parts do
		total += part.bytes
	end
	if total > MAX_PLAYER then
		warn(string.format("[Rohog] A recording grew past %d MB and was dropped.", MAX_PLAYER // 1000000))
		session.stopped = true
		session.parts = {}
	end
end

local function submit(session: Session, why: string)
	if session.stopped then
		return
	end
	local list = { session.head }
	for _, part in session.parts do
		table.move(part.list, 1, #part.list, #list + 1, list)
	end
	table.insert(list, HttpService:JSONEncode({ ["end"] = { t = os.clock() - session.started, why = why } }) .. "\n")
	local size = 0
	for _, data in list do
		size += #data
	end
	if waiting + size > MAX_WAITING then
		return -- a recording with a hole in it can't be played, so it's all or nothing
	end
	waiting += size
	for number, data in list do
		table.insert(queue, { id = session.id, number = number, data = data })
	end
end

-- One request holds many pieces, each marked with its session and its place in it. Rohog skips
-- pieces it already has, so sending again after a timeout is safe.
local function post(): boolean
	if posting then
		return false
	end
	posting = true
	local parts, size, count = {}, 0, 0
	for _, frame in queue do
		if count > 0 and size + #frame.data + 16 > MAX_BODY then
			break
		end
		table.insert(parts, frame.id .. string.pack("<I4I4", frame.number, #frame.data) .. frame.data)
		size += #frame.data + 16
		count += 1
	end
	local fine = true
	if count > 0 then
		local answer = request("POST", "/v1/record", table.concat(parts), "application/octet-stream")
		fine = answer.Success
		-- A refusal won't change by asking again. Anything else is tried later.
		if fine or answer.StatusCode == 400 or answer.StatusCode == 413 then
			for i = 1, count do
				waiting -= #queue[i].data
			end
			queue = table.move(queue, count + 1, #queue, 1, {})
			fine = true
		end
	end
	posting = false
	return fine
end

local function begin(player: Player)
	if sessions[player] or player.Parent ~= Players then
		return
	end
	local id = string.upper(string.sub(HttpService:GenerateGUID(false), 1, 8)) -- Rohog wants capitals
	sessions[player] = {
		id = id,
		started = os.clock(),
		head = HttpService:JSONEncode({
			session = {
				id = id,
				game = game.Name,
				placeId = game.PlaceId,
				version = game.PlaceVersion,
				studio = RunService:IsStudio(),
				startedAt = os.time(),
			},
		}) .. "\n",
		parts = { { full = os.clock(), list = {}, bytes = 0 } },
		stopped = false,
		keyAt = 0,
	}
	remote:FireClient(player, "start")
	-- Roblox says whether this player is new here or spends a lot. Only that word is kept.
	task.spawn(function()
		local ok, about = pcall(function()
			return (AnalyticsService :: any):GetPlayerSegmentsAsync(player)
		end)
		if ok and about and about.HasData then
			local status = tostring(about.UserNewReturningStatus and about.UserNewReturningStatus.Name)
			local group = if about.ActivePayerStatus and about.ActivePayerStatus.Name == "Top15Percent" then "spender" elseif status == "New" then "new" elseif status == "Returning" then "returning" else nil
			if group and player.Parent then
				remote:FireClient(player, "group", group)
			end
		end
	end)
end

---------------------------------------------------------------------------- Models and pictures

-- Each is saved once per game. `askers` are players who have a new one, `holder` is the one sending it.
local askers: { [string]: { [Player]: boolean } } = {}
local holder: { [string]: Player } = {}
local slices: { [string]: { string } } = {}
local after: { [string]: { string } } = {} -- scans waiting to hear whether the real mesh could be read
local unreadable: { [string]: boolean } = {}
local drawnBy: { [string]: { [Player]: boolean } } = {}
local reading: { string } = {}
local queuedRead: { [string]: boolean } = {}
local outbox: { { key: string, data: string } } = {}
local outboxBytes = 0
-- How much each one matters to the player who asked, lowest first. 0 is something a player holds.
local ranks: { [string]: number } = {}
local function first(list: { string }): number
	local best, lowest = 1, math.huge
	for index, key in list do
		local rank = ranks[key] or 1000
		if rank < lowest then
			best, lowest = index, rank
		end
	end
	return best
end

-- Counted by user, so leaving and coming back doesn't start it over.
type Use = { asked: number, bytes: number, second: number, messages: number, heard: number }
local uses: { [number]: Use } = {}
local function useOf(player: Player): Use
	local use = uses[player.UserId]
	if not use then
		use = { asked = 0, bytes = 0, second = 0, messages = 0, heard = 0 }
		uses[player.UserId] = use
	end
	return use
end
-- Whether this player may add one more thing to the lists below.
local function mayAdd(player: Player): boolean
	local use = useOf(player)
	if use.asked >= MOST_ASKED then
		return false
	end
	use.asked += 1
	return true
end

local function assign(player: Player)
	if outboxBytes > MAX_OUTBOX or useOf(player).bytes > MOST_SHAPES then
		return -- asked again once some of it has been sent
	end
	local busy = 0
	for _, who in holder do
		if who == player then
			busy += 1
		end
	end
	if busy >= AT_ONCE then
		return
	end
	local free = {}
	for key, players in askers do
		if players[player] and not holder[key] then
			table.insert(free, key)
		end
	end
	if busy == 0 then
		useOf(player).heard = os.clock()
	end
	while busy < AT_ONCE and #free > 0 do
		local key = table.remove(free, first(free)) :: string
		holder[key] = player
		busy += 1
		remote:FireClient(player, "send", key)
	end
end

local function want(player: Player, key: string)
	if not known[key] and not (askers[key] and askers[key][player]) and mayAdd(player) then
		askers[key] = askers[key] or {}
		askers[key][player] = true
	end
end

-- This player can't or won't send it, so someone else who has it may.
local function pass(player: Player, key: string)
	holder[key], slices[key] = nil, nil
	if askers[key] then
		askers[key][player] = nil
		if next(askers[key]) == nil then
			askers[key] = nil
		end
	end
end

local function keep(key: string, data: string)
	known[key] = true
	askers[key], holder[key], slices[key] = nil, nil, nil
	table.insert(outbox, { key = key, data = data })
	outboxBytes += #data
end

local function onAsk(player: Player, list: { any }, order: any)
	-- How near it is to the player. Only for what is really on a list here.
	local function rankAs(name: string, index: number)
		local rank = if type(order) == "table" then tonumber(order[index]) or 1000 else 1000
		if (askers[name] or queuedRead[name]) and not known[name] and rank < (ranks[name] or math.huge) then
			ranks[name] = rank
		end
	end
	for i = 1, math.min(#list, 3000) do
		local ask = list[i]
		if type(ask) ~= "string" or #ask > 60 then
			continue
		end
		local scan, mesh = string.match(ask, "^(s%x+)|(%d+)$")
		if scan and mesh then
			if unreadable[mesh] then
				want(player, scan)
			elseif not known[mesh] and not (askers[scan] and askers[scan][player]) then
				want(player, scan)
				if askers[scan] and askers[scan][player] then
					after[mesh] = after[mesh] or {}
					if not table.find(after[mesh], scan) then
						table.insert(after[mesh], scan)
					end
					holder[scan] = holder[scan] or (root :: any) -- on hold until the mesh has been tried
				end
			end
			rankAs(scan, i)
		elseif string.match(ask, "^[ms]%x+$") and #ask == 25 then
			want(player, ask)
			rankAs(ask, i)
		elseif string.match(ask, "^i8%d+$") and #ask == 17 then
			-- A picture the game drew itself, named after its pixels. Saved only when two players have the same one, so
			-- nothing that is about one player.
			if not known[ask] and not (drawnBy[ask] and drawnBy[ask][player]) and mayAdd(player) then
				local players = drawnBy[ask] or {}
				drawnBy[ask] = players
				players[player] = true
				local count = 0
				for _ in players do
					count += 1
				end
				if count > 1 or RunService:IsStudio() then
					for other in players do
						want(other, ask)
						assign(other)
					end
				end
			end
		elseif string.match(ask, "^i?%d+$") and #ask <= 21 then
			if not known[ask] and not queuedRead[ask] and mayAdd(player) then
				queuedRead[ask] = true
				table.insert(reading, ask)
			end
			rankAs(ask, i)
		end
	end
	assign(player)
end

local function onShape(player: Player, key: any, index: any, count: any, slice: any)
	if type(key) ~= "string" or holder[key] ~= player then
		return
	end
	if index == 0 then -- this player couldn't read it
		pass(player, key)
		assign(player)
		return
	end
	local have = slices[key] or {}
	slices[key] = have
	if type(slice) ~= "buffer" or type(count) ~= "number" or index ~= #have + 1 or index > count or count % 1 ~= 0 or count > 60 or buffer.len(slice) > 30000 then
		return
	end
	table.insert(have, buffer.tostring(slice))
	local use = useOf(player)
	use.bytes += buffer.len(slice)
	use.heard = os.clock()
	if #have == count then
		local data = table.concat(have)
		if #data <= MAX_SHAPE then
			keep(key, data)
		else
			pass(player, key)
		end
		assign(player)
	end
end

local function pack(text: string): string
	local ok, small = pcall(function()
		return buffer.tostring(EncodingService:CompressBuffer(buffer.fromstring(text), Enum.CompressionAlgorithm.Zstd, 9))
	end)
	return if ok then small else text
end

-- Meshes with an ID. Roblox lets a game read the ones its owner has access to.
-- A little per frame, so the game server never waits for it.
local workingSince = 0
local function breathe()
	if os.clock() - workingSince > 0.001 then
		task.wait()
		workingSince = os.clock()
	end
end
-- Reads many points, colors or corners of a model in one go. A Roblox that can't do that yet reads them one by one.
local function readAll(mesh: any, ids: { number }, one: (id: number) -> any): ({ any }, { any }?)
	if #ids == 0 then
		return {}, nil
	end
	local ok, values, more = pcall(mesh.BatchGetValues, mesh, ids)
	if ok and values then
		return values, more
	end
	local out = {}
	for i, id in ids do
		out[i] = one(id)
	end
	return out, nil
end
local function readCorners(mesh: any, kind: string, faces: { number }, one: (face: number) -> any): { any }
	local ok, corners = pcall(function()
		return mesh:BatchGetFaceAttributes((Enum :: any).MeshAttribute[kind], faces)
	end)
	if ok and corners then
		return corners
	end
	local out = {}
	for i, face in faces do
		out[i] = one(face)
	end
	return out
end
local function readMesh(id: string, mesh: any): boolean
	workingSince = os.clock()
	local vertices = mesh:GetVertices()
	if #vertices > MESH_POINTS then
		mesh:Destroy()
		return false
	end
	local function short(v: number): number
		return math.floor(v * 1000 + 0.5) / 1000
	end
	local index, points = {}, {}
	local places = readAll(mesh, vertices, function(id)
		return mesh:GetPosition(id)
	end)
	for i, vertex in vertices do
		index[vertex] = i - 1
		local p = places[i]
		table.insert(points, short(p.X))
		table.insert(points, short(p.Y))
		table.insert(points, short(p.Z))
		breathe()
	end
	local uvIndex, uvs, faces, uvFaces = {}, {}, {}, {}
	-- Painted colors: each different one once, and which one every corner has.
	local palette, colorAt, colorOf, faceColors = {}, {}, {}, {}
	local colorName: { [number]: string } = {}
	local ids = mesh:GetColors()
	local shades, alphas = readAll(mesh, ids, function(id)
		return mesh:GetColor(id)
	end)
	for i, id in ids do
		local alpha = (if alphas then alphas[i] else mesh:GetColorAlpha(id)) or 1
		colorName[id] = "#" .. (shades[i] or Color3.new(1, 1, 1)):ToHex() .. if alpha < 0.995 then string.format("%02x", math.round(alpha * 255)) else ""
	end
	local function colorIndex(color: number?): number
		local known = colorOf[color or 0]
		if known then
			return known
		end
		local text = if color then colorName[color] or "#ffffff" else "#ffffff"
		if not colorAt[text] then
			table.insert(palette, text)
			colorAt[text] = #palette - 1
		end
		colorOf[color or 0] = colorAt[text]
		return colorAt[text]
	end
	local list = mesh:GetFaces()
	local corners = readCorners(mesh, "Vertex", list, function(face)
		return mesh:GetFaceVertices(face)
	end)
	local tints = readCorners(mesh, "Color", list, function(face)
		return mesh:GetFaceColors(face)
	end)
	local maps = readCorners(mesh, "UV", list, function(face)
		return mesh:GetFaceUVs(face)
	end)
	local spots = {}
	local uvIds = mesh:GetUVs()
	for i, at in readAll(mesh, uvIds, function(id)
		return mesh:GetUV(id)
	end) do
		spots[uvIds[i]] = at
	end
	for at, around in corners do
		local uvCorners, colors = maps[at] or {}, tints[at] or {}
		for i = 2, #around - 1 do
			for _, k in { 1, i, i + 1 } do
				table.insert(faces, index[around[k]])
				table.insert(faceColors, colorIndex(colors[k]))
				local uv = uvCorners[k]
				if uv and not uvIndex[uv] then
					local spot = spots[uv]
					if spot then
						uvIndex[uv] = #uvs / 2
						table.insert(uvs, short(spot.X))
						table.insert(uvs, short(spot.Y))
					end
				end
				table.insert(uvFaces, if uv then uvIndex[uv] or 0 else 0)
			end
		end
		breathe()
	end
	mesh:Destroy()
	local painted = #palette > 1 or palette[1] ~= nil and palette[1] ~= "#ffffff"
	local data = pack(HttpService:JSONEncode({
		points = points, faces = faces, uvs = uvs, uvFaces = uvFaces,
		palette = if painted then palette else nil, faceColors = if painted then faceColors else nil,
	}))
	if #data > MAX_SHAPE then
		return false
	end
	keep(id, data)
	return true
end

-- Pictures the game's owner has access to.
local function readPicture(key: string, image: any): boolean
	local full = image.Size
	local shrink = math.min(1, PICTURE_SIDE / math.max(full.X, full.Y))
	local size = Vector2.new(math.max(1, math.floor(full.X * shrink)), math.max(1, math.floor(full.Y * shrink)))
	local small = image
	if shrink < 1 then
		small = AssetService:CreateEditableImage({ Size = size })
		small:DrawImageTransformed(Vector2.zero, size / full, 0, image, {
			CombineType = Enum.ImageCombineType.Overwrite,
			PivotPoint = Vector2.zero,
		})
	end
	task.wait()
	-- Width, height and the full size, then the pixels.
	local pixels = small:ReadPixelsBuffer(Vector2.zero, size)
	local raw = buffer.create(8 + buffer.len(pixels))
	for index, side in { size.X, size.Y, full.X, full.Y } do
		buffer.writeu16(raw, index * 2 - 2, side)
	end
	buffer.copy(raw, 8, pixels)
	task.wait()
	local ok, packed = pcall(function()
		return EncodingService:CompressBuffer(raw, Enum.CompressionAlgorithm.Zstd, 1)
	end)
	keep(key, buffer.tostring(if ok then packed else raw))
	if small ~= image then
		small:Destroy()
	end
	image:Destroy()
	return true
end

-- Several are fetched at the same time, because that is mostly waiting. Only one is worked on at a time.
local working = false
local function readOne(key: string): boolean
	local picture = string.sub(key, 1, 1) == "i"
	local content = Content.fromUri("rbxassetid://" .. if picture then string.sub(key, 2) else key)
	local got, object = pcall(function(): any
		return if picture then AssetService:CreateEditableImageAsync(content) else AssetService:CreateEditableMeshAsync(content)
	end)
	if not got or not object then
		return false
	end
	while working do
		task.wait()
	end
	working = true
	local ok, fine = pcall(if picture then readPicture else readMesh, key, object)
	task.wait() -- the next one starts in a new frame
	working = false
	return ok and fine
end

for _ = 1, READERS do
	task.spawn(function()
		while true do
			if #reading == 0 or outboxBytes > MAX_OUTBOX then
				task.wait(0.5)
				continue
			end
			local key = table.remove(reading, first(reading)) :: string
			local fine = readOne(key)
			if string.sub(key, 1, 1) ~= "i" then
				unreadable[key] = not fine
				for _, scan in after[key] or {} do
					if holder[scan] == (root :: any) then
						holder[scan] = nil
					end
					if fine then
						askers[scan] = nil
					end
				end
				after[key] = nil
				for player in sessions do
					assign(player)
				end
			end
			task.wait()
		end
	end)
end

--------------------------------------------------------------------------------------- Running

local function pick(player: Player)
	if ready and not sessions[player] and math.random() < share then
		begin(player)
	end
end

-- Players who say they are ready before Rohog has answered are picked once it has.
local early: { [Player]: boolean } = {}
remote.OnServerEvent:Connect(function(player: Player, what: unknown, a: unknown, b: unknown, c: unknown, d: unknown)
	if player.Parent ~= Players then
		return -- the last words of someone who has already left
	end
	local use = useOf(player)
	local second = os.clock() // 1
	if use.second ~= second then
		use.second, use.messages = second, 0
	end
	use.messages += if what == "ask" and type(a) == "table" then 1 + #(a :: any) // 50 else 1
	if use.messages > MOST_MESSAGES then
		return
	end
	if what == "ready" then
		if early[player] == nil then
			early[player] = true
			pick(player)
		end
		return
	end
	local session = sessions[player]
	if not session or session.stopped then
		return
	end
	if what == "log" and type(a) == "buffer" then
		if buffer.len(a) <= MAX_MESSAGE then
			add(session, buffer.tostring(a))
		end
	elseif what == "key" then
		if session.parts[#session.parts].full and os.clock() - session.keyAt >= KEY_GAP then
			session.keyAt = os.clock()
			table.insert(session.parts, { full = nil, list = {}, bytes = 0 })
		end
	elseif what == "keyed" then
		session.parts[#session.parts].full = os.clock()
	elseif what == "ask" and type(a) == "table" then
		onAsk(player, a :: any, b)
	elseif what == "shape" then
		onShape(player, a, b, c, d)
	end
end)

local function finish(player: Player, why: string)
	early[player] = nil
	for key, who in holder do
		if who == player then
			holder[key], slices[key] = nil, nil
		end
	end
	for key, players in drawnBy do
		players[player] = nil
		if next(players) == nil then
			drawnBy[key] = nil
		end
	end
	for key, players in askers do
		players[player] = nil
		if next(players) == nil then
			askers[key], holder[key] = nil, nil
		end
	end
	local session = sessions[player]
	if session then
		sessions[player] = nil
		submit(session, why)
	end
	for other in sessions do
		assign(other)
	end
end

Players.PlayerRemoving:Connect(function(player: Player, reason: Enum.PlayerExitReason?)
	finish(player, if reason == Enum.PlayerExitReason.CreatorKick then "kicked" else "left")
end)

-- Models and pictures go together, as many as fit in one request: the length of the key, the key, the length of
-- the data, the data. A Rohog that doesn't know that address yet gets them one by one.
local together = true
local function single(item: { key: string, data: string }): any
	local key = item.key
	if string.sub(key, 1, 1) ~= "i" then
		return request("POST", "/v1/shape/" .. key, item.data, "application/octet-stream")
	end
	local raw = buffer.fromstring(item.data)
	pcall(function()
		raw = EncodingService:DecompressBuffer(raw, Enum.CompressionAlgorithm.Zstd)
	end)
	local pixels = buffer.create(buffer.len(raw) - 8)
	buffer.copy(pixels, 0, raw, 8)
	return request("POST", "/v1/picture/" .. string.sub(key, 2), string.format(
		'{"width":%d,"height":%d,"full":[%d,%d],"pixels":"%s"}',
		buffer.readu16(raw, 0), buffer.readu16(raw, 2), buffer.readu16(raw, 4), buffer.readu16(raw, 6),
		buffer.tostring(EncodingService:Base64Encode(pixels))
	), "application/json")
end

-- Sends one request of them. Gives back whether Rohog could be reached.
local mailing = false
local function mail(): boolean
	mailing = true
	local count, size, parts = 0, 0, {}
	for _, item in outbox do
		if count > 0 and (not together or size + #item.data + 32 > MAX_BODY) then
			break
		end
		count += 1
		size += #item.data + 32
		table.insert(parts, string.pack("<s1s4", item.key, item.data))
	end
	local answer = if together
		then request("POST", "/v1/shapes", table.concat(parts), "application/octet-stream")
		else single(outbox[1])
	mailing = false
	if together and (answer.StatusCode == 404 or answer.StatusCode == 405) then
		together = false
		return true -- one by one from now on
	end
	local refused = answer.StatusCode == 400 or answer.StatusCode == 413
	if not (answer.Success or refused) then
		return false
	end
	for i = 1, count do
		local item = outbox[i]
		outboxBytes -= #item.data
		ranks[item.key] = nil
		if refused then
			known[item.key], queuedRead[item.key] = nil, nil -- another player can try again
		end
	end
	outbox = table.move(outbox, count + 1, #outbox, 1, {})
	for player in sessions do
		assign(player)
	end
	return true
end

-- Roblox gives a closing server 30 seconds.
game:BindToClose(function()
	for player in table.clone(sessions) do
		finish(player, if RunService:IsStudio() then "left" else "shutdown")
	end
	local limit = os.clock() + 25
	while (#queue > 0 or posting) and os.clock() < limit do
		if not post() then
			task.wait(0.5)
		end
	end
	-- Then the models that made it this far: a replay without them shows gaps until someone else plays.
	while (#outbox > 0 or mailing) and os.clock() < limit do
		if mailing then
			task.wait(0.1)
		elseif not mail() then
			task.wait(0.5)
		end
	end
end)

ready = connect()
while not ready do
	if RunService:IsStudio() then
		return
	end
	task.wait(120)
	ready = connect()
end
print("[Rohog] Connected to " .. ADDRESS)
for player in table.clone(early) do
	pick(player)
end

task.spawn(function()
	local PAUSE = if RUSH then 0.25 else 2 -- at most one request every two seconds
	local rest = PAUSE
	while true do
		task.wait(rest)
		if #outbox > 0 and not mailing then
			rest = if mail() then PAUSE else math.min(rest * 2, 60) -- out of reach for now
		end
	end
end)

-- A player who holds models and sends nothing lets go of them, so others can send theirs.
task.spawn(function()
	while true do
		task.wait(30)
		for key, player in table.clone(holder) do
			if player ~= (root :: any) and os.clock() - useOf(player).heard > SEND_LIMIT then
				pass(player, key)
			end
		end
		for player in sessions do
			assign(player)
		end
	end
end)

local pause = POST_EVERY
while true do
	task.wait(pause)
	if #queue == 0 then
		continue
	end
	if post() then
		pause = POST_EVERY
	else
		pause = math.min(pause * 2, 60)
	end
end
