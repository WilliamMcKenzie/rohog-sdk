--!strict
-- Rohog recorder, server side. Holds the last moments of each recorded player in memory and posts them to
-- Rohog when that player leaves. Of everyone else it only sends how long they played and a few numbers such as FPS.
local AssetService = game:GetService("AssetService")
local EncodingService = game:GetService("EncodingService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")

local ADDRESS = "http://localhost:4870" -- filled in by sdk/build.py
local KEY = "" -- lets this game send recordings. It can't read any.
local VERSION = 25 -- goes up with every release. Rohog only says when there is a newer one: nothing here updates itself.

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

local function request(method: string, path: string, body: string?, kind: string?, more: { [string]: string }?): any
	local ok, answer = pcall(function()
		local headers: { [string]: string } = { ["Authorization"] = "Bearer " .. KEY }
		if kind then
			headers["Content-Type"] = kind
		end
		for name, value in more or {} do
			headers[name] = value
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

-- What Rohog already has, and how to record. Asked when the server starts and every few minutes after that, so Rohog can make
-- recording lighter, or stop it, without anyone updating their game. New values count for players who join after them.
type Told = { on: boolean, share: number, window: number, every: number, countEvery: number, worldRate: number, playerRate: number, worldLimit: number, modelGap: number, work: number, record: { [string]: boolean } }
-- The list of what it has can be long, so that is only asked for once somebody is picked. Until then `listed` is false.
local known: { [string]: boolean } = {}
local listed = false
local told: Told = { on = false, share = 0, window = 15, every = 300, countEvery = 300, worldRate = 3, playerRate = 10, worldLimit = 12000, modelGap = 1, work = 2.5, record = {} }
local ready = false
local newer = false -- whether this Rohog knows settings at all. An older one only has share and window, and is asked once.

-- A mistake on Rohog's side can't hurt a game: what is out of range counts as the usual value, and none is above what was usual before.
local function within(value: any, usual: number, low: number, high: number): number
	return if type(value) == "number" and value >= low and value <= high then value else usual
end
local function read(settings: any)
	for _, key in if type(settings.have) == "table" then settings.have else {} do
		known[key] = true
	end
	listed = listed or type(settings.have) == "table"
	newer = type(settings.on) == "boolean"
	if not newer then
		told.share = within(settings.share, 0, 0, 1)
		told.on = told.share > 0
		told.window = math.clamp(tonumber(settings.window) or 15, 5, 300)
		return
	end
	local record = {}
	for _, part in { "world", "lighting", "effects", "signs", "ui", "input", "errors", "players" } do
		record[part] = not (type(settings.record) == "table" and settings.record[part] == false)
	end
	told = {
		on = settings.on,
		share = within(settings.share, 1, 0, 1),
		window = within(settings.window, 15, 5, 30),
		every = within(settings.every, 300, 60, 3600),
		countEvery = within(settings.countEvery, 300, 60, 900),
		worldRate = within(settings.worldRate, 3, 1, 3),
		playerRate = within(settings.playerRate, 10, 2, 10),
		worldLimit = within(settings.worldLimit, 12000, 500, 12000),
		modelGap = within(settings.modelGap, 1, 1, 30),
		work = within(settings.work, 2.5, 0.5, 2.5),
		record = record,
	}
end

local function connect(again: boolean?, list: boolean?): boolean
	local headers = { ["Rohog-Recorder"] = tostring(VERSION) }
	if not list then
		headers["Rohog-Again"] = "1" -- without the list. An older Rohog always gives it.
	end
	local answer = request("GET", "/v1/settings", nil, nil, headers)
	if answer.Success then
		local ok, settings = pcall(function()
			return HttpService:JSONDecode(answer.Body)
		end)
		if ok and type(settings) == "table" then
			read(settings)
			return true
		end
	elseif again then
		return false -- the last settings stay, and it's asked again next time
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
type Session = { id: string, started: number, window: number, head: string, parts: { Part }, stopped: boolean, keyAt: number }
type Frame = { id: string, number: number, data: string, last: boolean? }
local sessions: { [Player]: Session } = {}
local queue: { Frame } = {}
local waiting = 0
local posting = false

local function add(session: Session, data: string): boolean -- whether it grew too large and was dropped
	local parts = session.parts
	local last = parts[#parts]
	table.insert(last.list, data)
	last.bytes += #data + PER_PIECE
	while parts[2] and parts[2].full and os.clock() - parts[2].full :: number >= session.window do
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
		return true
	end
	return false
end

-- Gives back whether there is a recording to send.
local function submit(session: Session, why: string): boolean
	if session.stopped then
		return false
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
		return false -- a recording with a hole in it can't be played, so it's all or nothing
	end
	waiting += size
	for number, data in list do
		table.insert(queue, { id = session.id, number = number, data = data, last = number == #list and #list > 2 }) -- two is an empty recording
	end
	return true
end

-- One request holds many pieces, each marked with its session and its place in it. Rohog skips
-- pieces it already has, so sending again after a timeout is safe.
local refused: { [string]: boolean } = {} -- recordings that Rohog didn't take a piece of
local function post(): boolean
	if posting then
		return false
	end
	posting = true
	local sending = queue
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
		if queue ~= sending then
			fine = true -- thrown away meanwhile, see switchOff
		elseif fine or answer.StatusCode == 400 or answer.StatusCode == 413 then
			for i = 1, count do
				local frame = queue[i]
				waiting -= #frame.data
				if not fine then
					refused[frame.id] = true
				elseif frame.last and RunService:IsStudio() and not refused[frame.id] then
					print("[Rohog] Replay sent. Watch it at " .. ADDRESS .. "/app") -- so whoever sets Rohog up knows that it works
				end
			end
			queue = table.move(queue, count + 1, #queue, 1, {})
			fine = true
		end
	end
	posting = false
	return fine
end

local function newId(): string
	return (string.upper(string.sub(HttpService:GenerateGUID(false), 1, 8))) -- Rohog wants capitals
end

-- Everyone who isn't recorded. Their device measures a few numbers, and this keeps the last ones until they leave.
type Counted = { id: string, started: number, device: string, facts: { [string]: any } }
local counted: { [Player]: Counted } = {}

local getList: () -> () -- see Models and pictures
local function begin(player: Player, recorded: boolean, device: string)
	if sessions[player] or counted[player] or player.Parent ~= Players then
		return
	end
	local id = newId()
	if recorded then
		sessions[player] = {
			id = id,
			started = os.clock(),
			window = told.window,
			head = HttpService:JSONEncode({
				session = {
					id = id,
					game = game.Name,
					placeId = game.PlaceId,
					version = game.PlaceVersion,
					studio = RunService:IsStudio(),
					startedAt = os.time(),
					picked = if newer and told.share < 1 and not RunService:IsStudio() then told.share else nil, -- so Rohog doesn't pick once more
				},
			}) .. "\n",
			parts = { { full = os.clock(), list = {}, bytes = 0 } },
			stopped = false,
			keyAt = 0,
		}
		remote:FireClient(player, "start", { worldRate = told.worldRate, playerRate = told.playerRate, worldLimit = told.worldLimit, modelGap = told.modelGap, work = told.work, record = told.record })
		if not listed then
			task.spawn(getList)
		end
	else
		counted[player] = { id = id, started = os.clock(), device = device, facts = {} }
		remote:FireClient(player, "count")
	end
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
	if not told.on then
		return -- switched off while this was being read
	end
	known[key] = true
	askers[key], holder[key], slices[key] = nil, nil, nil
	table.insert(outbox, { key = key, data = data })
	outboxBytes += #data
end

-- What players ask while the list of what Rohog has is on its way waits for it, or models would be sent twice.
type Ask = { player: Player, list: { any }, order: any }
local MOST_HELD = 500
local held: { Ask } = {}
local startReaders: () -> ()

local function onAsk(player: Player, list: { any }, order: any)
	if not listed then
		if #held < MOST_HELD then
			table.insert(held, { player = player, list = list, order = order })
		end
		return
	end
	startReaders()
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

local getting = false
local switchOff: () -> ()
function getList()
	if getting then
		return
	end
	getting = true
	local pause = 2
	while told.on and not listed and not connect(true, true) do
		task.wait(pause)
		pause = math.min(pause * 2, 60)
	end
	getting = false
	if not told.on then
		switchOff()
		return
	end
	local asks = held
	held = {}
	for _, one in asks do
		if sessions[one.player] then
			onAsk(one.player, one.list, one.order)
		end
	end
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

local function reader()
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

local readersOn = false
function startReaders() -- a server that records nobody never needs them
	if not readersOn then
		readersOn = true
		for _ = 1, READERS do
			reader()
		end
	end
end

------------------------------------------------------------------------------------- Counting

-- Players who weren't recorded, and how long those stayed who left before Rohog had started on their device: no name, no ID.
-- And how long those were here who a teleport took to another server: they didn't leave the game, so they are no session and have
-- no replay here. All are small lists that go to Rohog every few minutes (countEvery), and when the server closes.
local MOST_AT_ONCE = 1000
local MOST_COUNTED = 5000 -- kept while Rohog can't be reached
local gone: { any } = {}
-- id is the name of what is on its way, the first count of the list. Sent again it has the same one, so it can't count twice.
type Times = { path: string, list: { number }, id: string?, count: number }
local tooSoon: Times = { path = "/v1/early", list = {}, id = nil, count = 0 }
local moved: Times = { path = "/v1/moved", list = {}, id = nil, count = 0 } -- a Rohog that doesn't know this yet says so, and that is fine
local function note(times: Times, since: number)
	if #times.list < MOST_COUNTED then
		table.insert(times.list, math.round((os.clock() - since) * 10) / 10)
	end
end
local joined: { [Player]: number } = {}
local closing = false

local function tell(path: string, what: any): (boolean, boolean) -- whether that is done, and whether Rohog could be reached
	local answer = request("POST", path, HttpService:JSONEncode(what), "application/json")
	local refused = answer.StatusCode == 400 or answer.StatusCode == 404 or answer.StatusCode == 413
	return answer.Success or refused, answer.Success
end
local telling = false
local function sendCounts(): boolean
	if telling then
		return false
	end
	telling = true
	local fine = true
	while fine and told.on and #gone > 0 do
		local list = gone
		local count = math.min(#list, MOST_AT_ONCE)
		fine = tell("/v1/sessions", table.move(list, 1, count, 1, {}))
		if fine and list == gone then
			gone = table.move(gone, count + 1, #gone, 1, {})
		end
	end
	for _, times in { tooSoon, moved } do
		while fine and told.on and #times.list > 0 do
			local list = times.list
			if not times.id then
				times.id, times.count = newId(), math.min(#list, MOST_AT_ONCE)
			end
			fine = tell(times.path, { id = times.id, seconds = table.move(list, 1, times.count, 1, {}) })
			if fine and list == times.list then
				times.list, times.id = table.move(list, times.count + 1, #list, 1, {}), nil
			end
		end
	end
	telling = false
	return fine
end

-- What a device says about itself is only used if it makes sense.
local function facts(player: Player, sent: any, device: any)
	local one = counted[player]
	if not one or type(sent) ~= "table" then
		return
	end
	for _, name in { "avgFps", "lowFps", "memoryMb", "errors" } do
		local value = sent[name]
		if type(value) == "number" and value >= 0 and value < 1e6 then
			one.facts[name] = value
		end
	end
	if device == "touch" or device == "desktop" then
		one.device = device
	end
end

--------------------------------------------------------------------------------------- Running

-- Players who say they are ready before Rohog has answered are picked once it has. The value is their kind of device.
local early: { [Player]: string } = {}

local function pick(player: Player)
	if not ready or not told.on or sessions[player] or counted[player] then
		return
	end
	local recorded = math.random() < told.share or newer and RunService:IsStudio()
	if recorded or newer then
		begin(player, recorded, early[player] or "desktop")
	end
end

-- Roblox doesn't say that someone left by teleport. It does say when one starts and when it fails: this server hears of its own, and
-- the device tells of the rest. Who goes within a minute of a start that didn't fail was moved.
local MOVE_LIMIT = 60
local moving: { [Player]: number } = {}
local function teleports(player: Player, state: Enum.TeleportState)
	moving[player] = if state == Enum.TeleportState.Failed or player.Parent ~= Players then nil else os.clock()
end
TeleportService.TeleportInitFailed:Connect(function(player: Player)
	moving[player] = nil
end)
local function watchTeleports(player: Player)
	player.OnTeleport:Connect(function(state: Enum.TeleportState)
		teleports(player, state)
	end)
end
for _, player in Players:GetPlayers() do
	watchTeleports(player)
end

Players.PlayerAdded:Connect(function(player: Player)
	watchTeleports(player)
	if told.on or not ready then
		joined[player] = os.clock()
	end
end)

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
			early[player] = if a == "touch" then "touch" else "desktop"
			joined[player] = nil
			pick(player)
		end
		return
	elseif what == "facts" then
		facts(player, a, b)
		return
	elseif what == "teleport" then
		if typeof(a) == "EnumItem" and a.EnumType == Enum.TeleportState then
			teleports(player, a :: any)
		end
		return
	end
	local session = sessions[player]
	if not session or session.stopped then
		return
	end
	if what == "log" and type(a) == "buffer" then
		if buffer.len(a) <= MAX_MESSAGE then
			if add(session, buffer.tostring(a)) then
				remote:FireClient(player, "stop") -- no use in going on
			end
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

local function finish(player: Player, why: string, byThemselves: boolean?)
	local device = early[player] or "desktop"
	early[player] = nil
	local since, one = joined[player], counted[player]
	joined[player], counted[player] = nil, nil
	local went = why == "left" and os.clock() - (moving[player] or -MOVE_LIMIT) < MOVE_LIMIT
	moving[player] = nil
	if went and newer and told.on then
		local here = if sessions[player] then sessions[player].started elseif one then one.started else since
		if here then
			note(moved, here)
		end
	end
	-- Only someone who left by themselves: not when they were kicked, and not when the server closes.
	if since and byThemselves and not went and not closing and ready and newer and told.on and not RunService:IsStudio() then
		note(tooSoon, since)
	end
	if one and not went and #gone < MOST_COUNTED then
		table.insert(gone, { id = one.id, leftAt = math.round((os.clock() - one.started) * 10) / 10, why = why, device = one.device, studio = RunService:IsStudio(), facts = one.facts })
	end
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
		-- One whose recording was dropped still played, so it counts like the others.
		if not went and not submit(session, why) and newer and #gone < MOST_COUNTED then
			table.insert(gone, { id = session.id, leftAt = math.round((os.clock() - session.started) * 10) / 10, why = why, device = device, studio = RunService:IsStudio() })
		end
	end
	for other in sessions do
		assign(other)
	end
end

Players.PlayerRemoving:Connect(function(player: Player, reason: Enum.PlayerExitReason?)
	finish(player, if reason == Enum.PlayerExitReason.CreatorKick then "kicked" else "left", reason == nil or reason == Enum.PlayerExitReason.Unknown)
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
	local sending = outbox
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
	if outbox ~= sending then
		return true -- thrown away meanwhile, see switchOff
	elseif together and (answer.StatusCode == 404 or answer.StatusCode == 405) then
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

-- Rohog was switched off for this game. Recordings under way are thrown away, the devices stop, and nothing is sent any more. Only
-- the settings are still asked for, and when it's on again the next player who joins is the first one.
function switchOff()
	for player, session in sessions do
		session.stopped, session.parts = true, {}
		remote:FireClient(player, "stop")
	end
	for player in counted do
		remote:FireClient(player, "stop")
	end
	sessions, counted, joined = {}, {}, {}
	queue, waiting, gone = {}, 0, {}
	tooSoon.list, tooSoon.id, moved.list, moved.id = {}, nil, {}, nil
	for _, item in outbox do
		known[item.key], queuedRead[item.key] = nil, nil
	end
	for _, key in reading do
		queuedRead[key] = nil
	end
	outbox, outboxBytes, reading = {}, 0, {}
	held = {}
	askers, holder, slices, after, drawnBy, ranks = {}, {}, {}, {}, {}, {}
end

-- Roblox gives a closing server 30 seconds.
game:BindToClose(function()
	closing = true
	for _, list in { sessions, counted } :: { any } do
		for player in table.clone(list) do
			finish(player, if RunService:IsStudio() then "left" else "shutdown")
		end
	end
	local limit = os.clock() + 25
	local counting = true
	task.spawn(function()
		while not sendCounts() and os.clock() < limit do
			task.wait(0.5)
		end
		counting = false
	end)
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
	while counting and os.clock() < limit do
		task.wait(0.1)
	end
end)

ready = connect(false, RUSH) -- in Studio everyone is recorded, so the list is needed anyway
while not ready do
	if RunService:IsStudio() then
		return
	end
	task.wait(120)
	ready = connect(false, RUSH)
end
print("[Rohog] Connected to " .. ADDRESS)
for player in table.clone(early) do
	pick(player)
end
if not told.on then
	switchOff() -- whoever is here already isn't counted later
end

if newer then
	task.spawn(function()
		while true do
			task.wait(told.every * (0.9 + math.random() * 0.2)) -- so servers that started together don't keep asking together
			local was = told.on
			if connect(true) and was and not told.on then
				switchOff()
			end
		end
	end)
	task.spawn(function()
		while true do
			task.wait(told.countEvery * (0.9 + math.random() * 0.2))
			sendCounts()
		end
	end)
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
