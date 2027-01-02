--!strict
-- Parts of the world: what is there, what moves and changes, and how bodies and models with bones move.
local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")

local Common = require(script.Parent.Common)
local hub, player, RECORD_PLAYERS, WORLD_LIMIT, MOVING_LIMIT, PER_FRAME, BODY_RANGE = Common.hub, Common.player, Common.RECORD_PLAYERS, Common.WORLD_LIMIT, Common.MOVING_LIMIT, Common.PER_FRAME, Common.BODY_RANGE
local BEND_LIMIT, BEND_RANGE, SIGN_RANGE, SAVE_TIME, now, exactly, r1 = Common.BEND_LIMIT, Common.BEND_RANGE, Common.SIGN_RANGE, Common.SAVE_TIME, Common.now, Common.exactly, Common.r1
local r2, r3, hex, assetId, pictureId, log, trouble = Common.r2, Common.r3, Common.hex, Common.assetId, Common.pictureId, Common.log, Common.trouble
local newId, clean, place = Common.newId, Common.clean, Common.place
local Shapes = require(script.Parent.Shapes)
local wantMesh, builtMesh, bonesOf, wantScan = Shapes.wantMesh, Shapes.builtMesh, Shapes.bonesOf, Shapes.wantScan
local Screen = require(script.Parent.Screen)
local Reshaped = require(script.Parent.Reshaped)
local uiIds, signs, signSpot, same, markUi = Screen.uiIds, Screen.signs, Screen.signSpot, Screen.same, Screen.markUi

-- look is what is said about the part apart from its place, size and color. A game has thousands of parts and far fewer looks, so equal
-- parts share one. Only what most parts need is filled in at first: with more than eight things in it, a table takes twice the memory.
type Tracked = { id: number, t: number, look: any, cframe: CFrame, size: Vector3, color: Color3, alpha: number, limb: boolean?, own: any?, moved: number?, rests: number?, loose: boolean?, seen: CFrame?, tells: number? }
local world: { [BasePart]: Tracked } = {}
local order: { BasePart } = {}
local moving: { [BasePart]: boolean } = {}
local bending: { [BasePart]: { bones: { Bone }, last: string, pose: any, looked: number?, turn: number? } } = {} -- models with bones
local waiting: { BasePart } = {}
local unseen: { BasePart } = {} -- parts that are hidden for now. They are saved once they show.

-- A part tells once that something about it changed, and is asked to tell again after it was looked at. So one that changes
-- all the time costs no more than one that rests.
local told = { links = {} :: { [BasePart]: RBXScriptConnection }, now = {} :: { [BasePart]: boolean }, loose = {} :: { BasePart }, at = 1, sweep = 1, waiting = 1, unseen = 1, near = 1, left = 0, far = 0, round = 0, before = 0, bends = math.huge }
function told.listen(part: BasePart)
	if not told.links[part] then
		-- Not Once: that never fires for a new Size.
		told.links[part] = part.Changed:Connect(function()
			local link = told.links[part]
			if link then
				link:Disconnect()
			end
			told.links[part] = nil
			told.now[part] = true
		end)
	end
end

local cursor = 1
local saved = 0

-- Every player is drawn as the same default avatar. Only how each body part moves is saved,
-- never its look: no skin, face, clothes, accessories or body shape IDs.
local LIMBS: { [string]: boolean } = { Head = true, Torso = true, UpperTorso = true, LowerTorso = true }
for _, side in { "Left", "Right" } do
	for _, limb in { "UpperArm", "LowerArm", "Hand", "UpperLeg", "LowerLeg", "Foot", " Arm", " Leg" } do
		LIMBS[side .. limb] = true
	end
end
local bodies: { [Instance]: number } = {}
-- up is the limb this one hangs from. pivot is where the joint sits in that limb, out is the same spot in this one.
type Limb = { id: number, owner: Instance, up: BasePart?, pivot: Vector3, out: Vector3, last: string }
local limbs: { [BasePart]: Limb } = {}

-- Some games show a copy of a player, in an intro or a menu. It wears what a player wears, so it is drawn as the default avatar too.
local copies: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any
local function wears(model: Instance): { [string]: boolean }
	local out: { [string]: boolean } = {}
	for _, child: any in model:GetChildren() do
		local id = if child:IsA("Shirt") then child.ShirtTemplate elseif child:IsA("Pants") then child.PantsTemplate elseif child:IsA("Accessory") then child.Name else ""
		if id ~= "" then
			out[id] = true
		end
	end
	return out
end
local function isCopy(model: Instance): boolean
	if copies[model] == nil then
		local found = false
		if model:FindFirstChildOfClass("Humanoid") or model:FindFirstChildOfClass("AnimationController") then
			local own = wears(model)
			for _, each in Players:GetPlayers() do
				for id in if each.Character then wears(each.Character) else {} do
					found = found or own[id] == true
				end
			end
		end
		copies[model] = found
	end
	return copies[model]
end

local function characterOf(part: Instance): Instance?
	local model: Instance? = part:FindFirstAncestorWhichIsA("Model")
	while model and model ~= workspace do
		if Players:GetPlayerFromCharacter(model :: Model) or Players:FindFirstChild(model.Name) or isCopy(model) then
			return model
		end
		model = model:FindFirstAncestorWhichIsA("Model")
	end
	return nil
end

-- Pictures on the faces of a part. Most parts in a game share a few, so each is saved once.
local skins: { [string]: number } = {}
local function skinId(decal: any, bare: boolean?): (number?, string?)
	local image = pictureId(decal.Texture)
	if not image or decal.Transparency > 0.98 and not bare then
		return nil
	end
	local skin: any =
		{ image = image, color = hex(decal.Color3), alpha = if bare then 1 else r2(1 - decal.Transparency), z = decal.ZIndex }
	if decal:IsA("Texture") then
		skin.tile = { r3(decal.StudsPerTileU), r3(decal.StudsPerTileV) }
		skin.offset = { r2(decal.OffsetStudsU), r2(decal.OffsetStudsV) }
	end
	local key = HttpService:JSONEncode({
		skin.image, skin.color, skin.alpha, skin.z, skin.tile or false, skin.offset or false,
	})
	if not skins[key] then
		skins[key] = newId()
		skin.id = skins[key]
		table.insert(hub.batch.skins, skin)
	end
	return skins[key], key
end

-- What was said about a skin, read back from its key.
local function skinOf(key: string): any
	local v = HttpService:JSONDecode(key)
	return { id = skins[key], image = v[1], color = v[2], alpha = v[3], z = v[4], tile = v[5] or nil, offset = v[6] or nil }
end

-- How see-through a part is for this player. The camera hides the player's own body with a second number.
local function hiddenBy(part: BasePart): number
	return 1 - (1 - part.Transparency) * (1 - part.LocalTransparencyModifier)
end

-- A see-through part can still carry a picture, such as an arrow on the floor. How strong each picture is gets its own
-- list, in the order of the part's skin, because games fade these in and out.
local bare: { [BasePart]: { any } } = {}
local function showsNothing(part: BasePart): boolean
	if hiddenBy(part) < 0.98 then
		return false
	end
	if part:FindFirstChildWhichIsA("Decal") then
		for _, child in part:GetChildren() do
			if child:IsA("Decal") and child.Transparency < 0.98 and child.Texture ~= "" then
				return false
			end
		end
	end
	return true
end
local function strengths(decals: { any }): { number }
	local out = {}
	for _, decal in decals do
		table.insert(out, math.round((1 - decal.Transparency) * 10) / 10)
	end
	return out
end

-- Some properties can't be read by a game's scripts. One that fails costs that detail, not the whole part.
local function try(read: () -> ())
	local ok, problem = pcall(read)
	if not ok then
		trouble("detail", problem)
	end
end

local function describe(part: BasePart): any
	local info: any = { name = clean(part.Name), shape = "block" }
	if part:IsA("MeshPart") then
		info.shape = "mesh"
		local content = part.MeshContent
		if content.SourceType ~= Enum.ContentSourceType.Uri and content.SourceType ~= Enum.ContentSourceType.None then
			info.mesh = builtMesh(part)
			Reshaped.watch(part)
			info.scan = wantScan(part, info.mesh, false)
		else
			info.mesh = wantMesh(assetId(part.MeshId))
		end
		info.texture = pictureId(part.TextureID)
		info.bothSides = if part.DoubleSided then true else nil
		local surface = part:FindFirstChildOfClass("SurfaceAppearance")
		if surface then
			try(function()
				info.texture = pictureId((surface :: any).ColorMapContent.Uri or "") or info.texture
			end)
			try(function()
				local tint = hex((surface :: any).Color)
				if tint ~= "#ffffff" and info.texture then
					info.tint = tint
				end
			end)
		end
		if not info.scan then
			info.scan = wantScan(part, info.mesh, true)
		end
		local names = {}
		for _, bone in bonesOf(part) do
			table.insert(names, bone.Name)
		end
		info.bones = if #names > 0 then names else nil
	elseif part:IsA("Part") then
		info.shape = string.lower(part.Shape.Name)
		local special = part:FindFirstChildOfClass("SpecialMesh")
		if special then
			if special.MeshType == Enum.MeshType.FileMesh then
				info.shape, info.mesh = "mesh", wantMesh(assetId(special.MeshId))
				info.texture = pictureId(special.TextureId)
				info.meshScale = { r3(special.Scale.X), r3(special.Scale.Y), r3(special.Scale.Z) }
			elseif special.MeshType == Enum.MeshType.Sphere or special.MeshType == Enum.MeshType.Head then
				info.shape = "ball"
			end
		end
	elseif part:IsA("WedgePart") then
		info.shape = "wedge"
	elseif part:IsA("CornerWedgePart") then
		info.shape = "cornerwedge"
	elseif part:IsA("TrussPart") then
		info.shape = "truss"
	elseif part:IsA("UnionOperation") then
		info.shape = "union"
		info.scan = wantScan(part, nil, true)
	end
	if part.Material ~= Enum.Material.Plastic then
		info.material = part.Material.Name
	end
	if part.Reflectance > 0.005 then
		info.shine = r2(part.Reflectance)
	end
	if not part.CastShadow then
		info.noShadow = true
	end
	if part:IsA("Part") or part:IsA("WedgePart") then
		-- Old-style studs and inlets, by face number.
		for _, face in Enum.NormalId:GetEnumItems() do
			local kind = (part :: any)[face.Name .. "Surface"]
			if kind == Enum.SurfaceType.Studs or kind == Enum.SurfaceType.Inlet or kind == Enum.SurfaceType.Universal then
				info.studs = info.studs or {}
				table.insert(info.studs, face.Value)
			end
		end
	end
	if info.shape == "block" or info.shape == "wedge" or info.shape == "ball" or info.shape == "cylinder" then
		-- In a fixed order, because the order of children changes between servers and equal parts should look equal.
		local found: { { face: number, z: number, id: number, key: string, decal: any } } = {}
		local clear = part:IsDescendantOf(workspace) and part.Transparency >= 0.98
		for _, child in part:GetChildren() do
			if child:IsA("Decal") then
				local id, key = skinId(child, clear)
				if id and key then
					table.insert(found, { face = child.Face.Value, z = child.ZIndex, id = id, key = key, decal = child })
				end
			end
		end
		table.sort(found, function(a, b)
			if a.face ~= b.face then
				return a.face < b.face
			elseif a.z ~= b.z then
				return a.z < b.z
			end
			return a.key < b.key
		end)
		for _, one in found do
			info.skin = info.skin or {}
			table.insert(info.skin, one.face)
			table.insert(info.skin, one.id)
		end
		if clear and #found > 0 then
			local decals = {}
			for _, one in found do
				table.insert(decals, one.decal)
			end
			bare[part], info.fade = decals, strengths(decals)
		end
	end
	return info
end

-- Notes how much a part matters to this player first, so its model and pictures are saved in that order.
local function describePart(part: BasePart): any
	local camera, character = workspace.CurrentCamera, player.Character
	if character and part:IsDescendantOf(character) then
		hub.rank = 0
	elseif camera and part:IsDescendantOf(workspace) then
		hub.rank = 1 + ((part.Position - camera.CFrame.Position).Magnitude + 20) / math.max(part.Size.Magnitude, 0.1)
	end
	local ok, info = pcall(describe, part)
	hub.rank = 1
	return if ok then info else error(info, 0)
end

-- Characters are people, animals and enemies: anything with a Humanoid or bones.
local function isCharacter(part: BasePart): boolean
	if characterOf(part) or part:FindFirstChildWhichIsA("Bone", true) then
		return true
	end
	local model = part:FindFirstAncestorWhichIsA("Model")
	while model and model ~= workspace do
		if model:FindFirstChildOfClass("Humanoid") then
			return true
		end
		model = model:FindFirstAncestorWhichIsA("Model")
	end
	return false
end

hub.describeView = function(frame: any): any
	local VIEW_LIMIT = 80 -- most parts to save in one of these
	local eye = frame.CurrentCamera
	if not eye then
		return nil
	end
	local view: any = {
		eye = place(eye.CFrame), fov = r1(eye.FieldOfView), alpha = r2(1 - frame.ImageTransparency), tint = hex(frame.ImageColor3),
		ambient = hex(frame.Ambient), light = hex(frame.LightColor), from = { r2(frame.LightDirection.X), r2(frame.LightDirection.Y), r2(frame.LightDirection.Z) },
		parts = {},
	}
	for _, object in frame:GetDescendants() do
		if #view.parts >= VIEW_LIMIT then
			break
		elseif object:IsA("BasePart") and object.Transparency < 0.98 then
			-- A picture of a player is drawn as the default avatar too.
			local model = object:FindFirstAncestorWhichIsA("Model")
			local person = object:FindFirstAncestorWhichIsA("Accoutrement") ~= nil
			while model and model ~= frame and not person do
				person = model:FindFirstChildOfClass("Humanoid") ~= nil
				model = model:FindFirstAncestorWhichIsA("Model")
			end
			if person and not LIMBS[object.Name] then
				continue
			end
			local info: any = if person then { shape = "limb", limb = object.Name } else describePart(object)
			info.color = if person then nil else hex(object.Color)
			info.at, info.size = place(object.CFrame), { r2(object.Size.X), r2(object.Size.Y), r2(object.Size.Z) }
			info.alpha = if object.Transparency > 0.01 then r2(1 - object.Transparency) else nil
			table.insert(view.parts, info)
		end
	end
	return view
end

-- Everything about a part as it is now, as in savePart.
local looks: { [string]: any } = setmetatable({}, { __mode = "v" }) :: any
local function infoOf(tracked: Tracked): any
	local info = table.clone(tracked.look)
	info.id, info.t, info.at = tracked.id, tracked.t, place(tracked.cframe)
	info.size = { r2(tracked.size.X), r2(tracked.size.Y), r2(tracked.size.Z) }
	info.color = if tracked.limb then nil else hex(tracked.color)
	info.alpha = if tracked.alpha > 0.01 then r2(1 - tracked.alpha) else nil
	for key, value in tracked.own or {} do
		info[key] = value
	end
	return info
end

local function closeBy(at: Vector3): boolean
	local camera = workspace.CurrentCamera
	return camera ~= nil and (at - camera.CFrame.Position).Magnitude < 150
end
local function savePart(part: BasePart, always: boolean?)
	if world[part] or not part:IsDescendantOf(workspace) or saved >= WORLD_LIMIT then
		return
	end
	if part:IsA("Terrain") or not RECORD_PLAYERS and isCharacter(part) then
		return
	end
	local owner = characterOf(part)
	local limb = owner ~= nil and part.Parent == owner and LIMBS[part.Name] == true
	if owner and part:FindFirstAncestorWhichIsA("Accoutrement") then
		return
	end
	if not limb and not always and showsNothing(part) then
		table.insert(unseen, part)
		told.listen(part)
		return
	end
	local id = newId()
	saved += 1
	local info: any
	if limb and owner then
		bodies[owner] = bodies[owner] or newId()
		info = { shape = "limb", limb = part.Name, body = bodies[owner] }
	else
		info = describePart(part)
	end
	local character = player.Character
	if character and part:IsDescendantOf(character) then
		info.me = true
	end
	local own = if info.fade then { fade = info.fade } else nil
	info.fade = nil
	local key = HttpService:JSONEncode(info)
	local look = looks[key] or info
	looks[key] = look
	local tracked: Tracked = { id = id, t = now(), look = look, cframe = part.CFrame, size = part.Size, color = part.Color, alpha = hiddenBy(part) }
	if limb then
		tracked.limb = true
	end
	if own then
		tracked.own = own
	end
	world[part] = tracked
	table.insert(hub.batch.world, infoOf(tracked))
	table.insert(order, part)
	if not limb then
		told.listen(part)
		if not part.Anchored then
			world[part].loose = true
			table.insert(told.loose, part)
		end
	end
	if info.bones then
		bending[part] = { bones = bonesOf(part), last = "", pose = nil }
	end
	if limb then
		limbs[part] = { id = id, owner = owner :: Instance, up = nil, pivot = Vector3.zero, out = Vector3.zero, last = "" }
	elseif info.me or own or not part.Anchored or closeBy(part.Position) then
		-- What appears near the player often grows or drops into place, so it is watched for a moment.
		moving[part] = true
		world[part].moved = os.clock()
	end
end

local function forgetPart(part: BasePart)
	if told.links[part] then
		told.links[part]:Disconnect()
	end
	told.links[part], told.now[part] = nil, nil
	local tracked = world[part]
	if tracked then
		log({ t = now(), ["do"] = "world.remove", id = tracked.id })
		world[part] = nil
		moving[part], bending[part], limbs[part], bare[part] = nil, nil, nil, nil
		saved -= 1
	end
end

local function hasMoved(tracked: Tracked, cframe: CFrame): boolean
	local before = tracked.cframe
	return (before.Position - cframe.Position).Magnitude > 0.04
		or before.LookVector:Dot(cframe.LookVector) < 0.9998
		or before.UpVector:Dot(cframe.UpVector) < 0.9998
end

-- Its color, how clear it is, and its size.
local function sampleLook(part: BasePart, tracked: Tracked): boolean
	local clear = hiddenBy(part)
	if tracked.color == part.Color and tracked.alpha == clear and tracked.size == part.Size then
		return false
	end
	tracked.color, tracked.alpha, tracked.size = part.Color, clear, part.Size
	local set = {
		color = if tracked.limb then nil else hex(part.Color),
		alpha = r2(1 - clear),
		size = { r2(part.Size.X), r2(part.Size.Y), r2(part.Size.Z) },
	}
	log({ t = now(), ["do"] = "world.change", id = tracked.id, set = set })
	return true
end

-- Every part is checked now and then. Parts that move join a short list checked every sample.
local function wake(part: BasePart, tracked: Tracked)
	if moving[part] or tracked.limb then
		return
	end
	moving[part] = true
	tracked.moved = os.clock()
end
local function scanWorld()
	local began, away = os.clock(), nil :: any
	local function note(part: BasePart, tracked: Tracked) -- where it is right now
		tracked.cframe = part.CFrame
		tracked.seen = tracked.cframe
		away = away or {}
		away[tostring(tracked.id)] = place(tracked.cframe)
	end
	local function checkPlace(part: BasePart, tracked: Tracked)
		if tracked.cframe.Position == part.Position or moving[part] or tracked.limb or not hasMoved(tracked, part.CFrame) then
			return
		end
		local close, jump = closeBy(part.Position), (part.Position - tracked.cframe.Position).Magnitude > 20
		if close or closeBy(tracked.cframe.Position) then
			wake(part, tracked)
		end
		if jump or not moving[part] then -- far away it isn't followed, and what jumps, such as from where a game keeps its spares, is noted at once
			note(part, tracked)
		end
		-- What it belongs to is likely moving too: the other legs, the rest of a car.
		local beside = if close and part.Parent and part.Parent ~= workspace then part.Parent:GetChildren() else {}
		for index = 1, if #beside <= 60 then #beside else 0 do
			local other = world[beside[index] :: any]
			if other then
				wake(beside[index] :: any, other)
			end
		end
	end
	local looked = 0
	for part in told.now do
		looked += 1
		if looked > 100 or looked % 10 == 0 and os.clock() - began > 0.001 then
			break -- the rest is for the next frame
		end
		told.now[part] = nil
		local tracked = world[part]
		if tracked then
			if not tracked.loose and not part.Anchored and not tracked.limb then
				tracked.loose = true
				table.insert(told.loose, part)
			end
			local before = tracked.cframe
			checkPlace(part, tracked)
			local close = closeBy(part.Position)
			local changed = sampleLook(part, tracked) or tracked.cframe ~= before
			if changed and close then
				wake(part, tracked)
				tracked.moved = os.clock()
			end
			-- One that is followed, or far away, goes on telling for its next few changes, so a blink or a jump there and back ends
			-- on time. One that changes all the time uses these up, and is then looked at like the others until it rests. A new size
			-- also tells of a new mass, a frame later, so what brings nothing new counts for little.
			local tells = tracked.tells or 0
			if close and not moving[part] then
				told.listen(part)
			elseif tells < 4 then
				if moving[part] and hasMoved(tracked, part.CFrame) then
					note(part, tracked)
					tracked.moved, changed = os.clock(), true
				end
				tracked.tells = tells + if changed then 1 else 0.1
				told.listen(part)
			end
		elseif part:IsDescendantOf(workspace) then
			if showsNothing(part) then
				told.listen(part)
			else
				savePart(part)
			end
		end
	end
	local share = if hub.slow then 2 else 1 -- these rounds find what nothing told us about, so they can take twice as long
	for _ = 1, math.min(PER_FRAME.loose // share, #told.loose) do
		told.at = if told.at > #told.loose then 1 else told.at
		local part = told.loose[told.at]
		local tracked = world[part]
		if tracked then
			checkPlace(part, tracked)
			told.at += 1
		else
			told.loose[told.at] = told.loose[#told.loose]
			told.loose[#told.loose] = nil
			if #told.loose == 0 then
				break
			end
		end
	end
	for _ = 1, math.min(PER_FRAME.places // share, #order) do
		if told.sweep > #order then
			told.sweep = 1
		end
		local part = order[told.sweep]
		local tracked = world[part]
		if tracked then
			checkPlace(part, tracked)
			if not moving[part] and not tracked.limb then
				if tracked.tells then
					tracked.tells = nil
				end
				told.listen(part)
			end
		end
		told.sweep += 1
	end
	if away then
		log({ t = exactly(), ["do"] = "world.move", to = away })
	end
	local most = Common.room(SAVE_TIME)
	for _ = 1, 40 do
		local part = waiting[told.waiting]
		if not part or os.clock() - began > most then
			break
		end
		waiting[told.waiting] = false :: any -- not nil: with holes at its start, Lua no longer knows where a list ends
		told.waiting += 1
		savePart(part)
	end
	if told.waiting > 1 and not waiting[told.waiting] then -- all done, so the list doesn't grow for as long as the game runs
		table.clear(waiting)
		told.waiting = 1
	end
	for _ = 1, math.min(PER_FRAME.unseen // share, #unseen) do
		if told.unseen > #unseen then
			told.unseen = 1
		end
		local part = unseen[told.unseen]
		local shows = part and not showsNothing(part)
		if shows or world[part] or not part:IsDescendantOf(workspace) then
			unseen[told.unseen] = unseen[#unseen]
			unseen[#unseen] = nil
			if shows then
				savePart(part)
			end
			if #unseen == 0 or os.clock() - began > most then
				break
			end
		else
			told.unseen += 1
		end
	end
	for _ = 1, math.min(PER_FRAME.looks // share, #order) do
		if cursor > #order then
			cursor = 1
		end
		local part = order[cursor]
		local tracked = world[part]
		if not tracked then
			order[cursor] = order[#order]
			order[#order] = nil
			if #order == 0 then
				break
			end
			continue
		end
		cursor += 1
		if not moving[part] and not tracked.limb and closeBy(part.Position) and hasMoved(tracked, part.CFrame) then
			wake(part, tracked)
		end
		if sampleLook(part, tracked) and closeBy(part.Position) then
			wake(part, tracked)
		end
	end
end

-- Everything that moves, a hundred parts a frame. When there are more, the next frames go on with the rest (more), so nothing is
-- left hanging in the air.
local function sampleMoving(more: boolean?)
	for part in if more then {} else limbs do -- a body that fades in or out is seen at once
		local tracked = world[part]
		if tracked then
			sampleLook(part, tracked)
		end
	end
	local camera = workspace.CurrentCamera
	local eye = if camera then camera.CFrame.Position else Vector3.zero
	-- What is near comes first. Sorting them all would take longer than looking at them.
	local list, far = {}, {}
	for part in moving do
		local tracked = world[part]
		if not tracked then
			moving[part] = nil
		elseif (tracked.cframe.Position - eye).Magnitude < 150 or (part.Position - eye).Magnitude < 150 then -- also what just left
			table.insert(list, part)
		else
			table.insert(far, part)
		end
	end
	local near = #list
	-- The far ones take turns.
	for index = 1, if more then 0 else math.min(#far, MOVING_LIMIT) do
		told.far = told.far % #far + 1
		table.insert(list, far[told.far])
	end
	local to, any, moved = {}, false, 0
	local began, most = os.clock(), math.max(Common.room(0.0015), 0.0005)
	local from, count = told.near, if more then math.min(told.left, #list) else #list
	if not more then
		told.before, told.round = told.round, os.clock()
	end
	told.near, told.left = 1, 0
	for turn = 1, count do
		local index = (from + turn - 2) % #list + 1
		if moved >= MOVING_LIMIT or turn % 20 == 0 and os.clock() - began > most then
			told.near, told.left = index, count - turn + 1
			break
		end
		local part = list[index]
		local tracked = world[part]
		local cframe = part.CFrame
		if cframe ~= tracked.seen and hasMoved(tracked, cframe) then
			moved += 1
			tracked.cframe = cframe
			tracked.moved = os.clock()
			tracked.rests = if index <= near then 20 else 2 -- it may go on after a pause, such as a player who stands still
			to[tostring(tracked.id)] = place(cframe)
			any = true
		elseif os.clock() - (tracked.moved or 0) > 2 then
			if os.clock() - (tracked.moved or 0) > (tracked.rests or 2) then
				moving[part] = nil
			end
		end
		tracked.seen = cframe
		if os.clock() - (tracked.moved or 0) < 2 and sampleLook(part, tracked) then
			tracked.moved = os.clock()
		end
		if (tracked.moved or 0) < told.before then -- it rested since the round before
			tracked.tells = 0
			told.listen(part)
		end
	end
	if any then
		log({ t = exactly(), ["do"] = "world.move", to = to })
	end
	local fades, looks = nil :: any, 0
	for part, decals in if more then {} else bare do
		looks += 1
		local tracked = world[part]
		if tracked and looks <= MOVING_LIMIT then
			local fresh = strengths(decals)
			if tracked.own and not same(tracked.own.fade, fresh) then
				tracked.own.fade = fresh
				fades = fades or {}
				fades[tostring(tracked.id)] = fresh
			end
		end
	end
	if fades then
		log({ t = now(), ["do"] = "world.fade", to = fades })
	end
end

-- Players' bodies. A limb hangs from another by a joint, so only how it is turned from that limb is saved. The one
-- they all hang from also says where it is. This follows any movement, whether an animation made it or the game's code.
local function findJoints()
	for part, limb in limbs do
		for _, child: any in part:GetChildren() do
			local a: any, b: any, pivot: Vector3?, out: Vector3? = nil, nil, nil, nil
			if child:IsA("Motor6D") then
				a, b, pivot, out = child.Part0, child.Part1, child.C0.Position, child.C1.Position
			elseif child:IsA("AnimationConstraint") and child.Attachment0 and child.Attachment1 then
				a, b = child.Attachment0.Parent, child.Attachment1.Parent
				if a and b and a:IsA("BasePart") and b:IsA("BasePart") then
					pivot = a.CFrame:PointToObjectSpace(child.Attachment0.WorldPosition)
					out = b.CFrame:PointToObjectSpace(child.Attachment1.WorldPosition)
				end
			end
			local low = b and limbs[b]
			if pivot and out and low and limbs[a] and limbs[a].owner == low.owner and world[a] and world[b] then
				if low.up ~= a or (low.pivot - pivot).Magnitude > 0.02 or (low.out - out).Magnitude > 0.02 then
					low.up, low.pivot, low.out, low.last = a, pivot, out, ""
					local joint = { r2(pivot.X), r2(pivot.Y), r2(pivot.Z), r2(out.X), r2(out.Y), r2(out.Z) }
					world[b].own = { up = world[a].id, joint = joint }
					log({ t = now(), ["do"] = "world.change", id = low.id, set = { up = world[a].id, joint = joint } })
				end
			end
		end
	end
end
local function turned(cframe: CFrame): (number, number, number) -- a turn as hundredths of a radian around each axis
	local axis, angle = cframe:ToAxisAngle()
	local v = axis * angle * 100
	return math.round(v.X), math.round(v.Y), math.round(v.Z)
end
local jointsAt = 0
local function sampleBodies()
	if os.clock() - jointsAt > 2 then
		jointsAt = os.clock()
		findJoints()
	end
	local camera = workspace.CurrentCamera
	local eye = if camera then camera.CFrame.Position else Vector3.zero
	local needed: { [BasePart]: boolean } = {} -- a hidden limb only counts when one that shows hangs from it
	for part in limbs do
		if hiddenBy(part) < 0.98 and (part.Position - eye).Magnitude < BODY_RANGE then
			local each: BasePart? = part
			while each and not needed[each] do
				needed[each] = true
				each = if limbs[each] then limbs[each].up else nil
			end
		end
	end
	local to, any = {}, false
	for part in needed do
		local limb = limbs[part]
		if not limb then
			continue
		end
		local at, value: any = part.CFrame, nil
		if limb.up then
			local from = limb.up.CFrame:ToObjectSpace(at)
			if (from * limb.out - limb.pivot).Magnitude < 0.15 then -- still joined
				value = { turned(from) }
			end
		end
		if not value then
			value = { r2(at.X), r2(at.Y), r2(at.Z), turned(at) }
			world[part].cframe = at
		end
		local key = table.concat(value, ",")
		if key ~= limb.last then
			limb.last = key
			to[tostring(limb.id)] = value
			any = true
		end
	end
	if any then
		log({ t = exactly(), ["do"] = "pose", to = to })
	end
end

-- Models that bend: where each bone is, seen from its part. A game can have more of them close by than there is time for. Then one
-- never seen before goes first, after that the closest ones, and one that had to wait moves up. Those out of view come last.
local function sampleBends()
	local camera = workspace.CurrentCamera
	local eye = if camera then camera.CFrame.Position else Vector3.zero
	local look = if camera then camera.CFrame.LookVector else Vector3.zAxis
	local to, any, clock = {}, false, os.clock()
	local list: { any } = {}
	for part, bend in bending do
		local away = part.Position - eye
		local far = away.Magnitude
		if far < BEND_RANGE and hiddenBy(part) < 0.98 then
			bend.turn = if not bend.pose
				then far - 1e6
				else far * (if away:Dot(look) < -part.Size.Magnitude then 4 else 1) / (0.3 + clock - (bend.looked or 0))
			table.insert(list, part)
		end
	end
	if #list > math.min(BEND_LIMIT, told.bends) then
		table.sort(list, function(a, b)
			return bending[a].turn < bending[b].turn
		end)
	end
	told.bends = math.huge -- how many there was time for
	for index = 1, math.min(#list, BEND_LIMIT) do
		local part = list[index]
		if index > 1 and os.clock() - clock > 0.0015 then -- the rest moves up, and goes first next time
			told.bends = index - 1
			break
		end
		local bend = bending[part]
		bend.looked = clock
		local origin, pose: any = part.CFrame:Inverse(), {}
		for _, bone in bend.bones do
			for _, value in place(origin * bone.TransformedWorldCFrame) do
				table.insert(pose, value)
			end
		end
		local key = table.concat(pose, ",")
		if key ~= bend.last then
			bend.last, bend.pose = key, pose
			to[tostring(world[part].id)] = pose
			any = true
		end
	end
	if any then
		log({ t = exactly(), ["do"] = "world.bend", to = to })
	end
end

local function sampleSigns()
	local camera = workspace.CurrentCamera
	local clock, ready = os.clock(), 0
	for layer: any, sign in signs do
		if clock - sign.checked < (if sign.best == 0 then 0.2 else 1) then
			continue
		end
		sign.checked = clock
		local part = signSpot(layer)
		local height = layer.AbsoluteSize.Y
		if not part or height < 1 or sign.best == 0 and not layer.Enabled then
			continue
		end
		local flat = layer:IsA("SurfaceGui")
		if sign.best > 0 and (flat or height < sign.best * 1.5 or sign.best > 200) then
			continue
		end
		if sign.best == 0 and camera and (part.Position - camera.CFrame.Position).Magnitude > math.max(SIGN_RANGE, part.Size.Magnitude * 6) then -- a huge one can be read from far
			continue
		end
		savePart(part, true)
		if not world[part] then
			continue
		end
		sign.best, sign.on = height, world[part].id
		markUi(layer)
		for _, object in layer:GetDescendants() do
			if uiIds[object] then
				markUi(object)
			end
		end
		ready += 1
		if ready >= 6 then
			break
		end
	end
end

return {
	world = world, order = order, bending = bending, waiting = waiting, unseen = unseen, told = told,
	LIMBS = LIMBS, limbs = limbs, skins = skins, skinOf = skinOf, infoOf = infoOf, showsNothing = showsNothing, describe = describe, savePart = savePart,
	forgetPart = forgetPart, hasMoved = hasMoved, scanWorld = scanWorld, sampleMoving = sampleMoving, sampleBodies = sampleBodies, sampleBends = sampleBends,
	sampleSigns = sampleSigns,
}
