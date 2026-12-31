--!strict
-- Lamps, beams, trails, outlines, particles, the ground, and how the world is lit.
local Lighting = game:GetService("Lighting")

local Common = require(script.Parent.Common)
local hub, RECORD_LIGHTING, WORLD_EVERY, now, exactly, r1, r2 = Common.hub, Common.RECORD_LIGHTING, Common.WORLD_EVERY, Common.now, Common.exactly, Common.r1, Common.r2
local r3, hex, pictureId, log, newId, place, pack = Common.r3, Common.hex, Common.pictureId, Common.log, Common.newId, Common.place, Common.pack
local Screen = require(script.Parent.Screen)
local same = Screen.same
local World = require(script.Parent.World)
local world, describe, savePart, hasMoved = World.world, World.describe, World.savePart, World.hasMoved

-- Lamps. Each is kept as one more thing in the world, with its own place, so it can move and change like a part.
type Lamp = { id: number, info: any, cframe: CFrame }
local lamps: { [Light]: Lamp } = {}
local addLamp, forgetLamp, sampleLamps
do
	local function lampAt(light: Light): CFrame?
		local home = light.Parent
		if home and home:IsA("Attachment") then
			return home.WorldCFrame
		end
		return if home and home:IsA("BasePart") then home.CFrame else nil
	end
	local function describeLamp(light: any): any
		local home = light.Parent
		local info: any = {
			shape = "lamp", kind = string.gsub(light.ClassName, "Light", ""), color = hex(light.Color), power = r2(light.Brightness),
			range = r1(light.Range), off = not light.Enabled, shadows = light.Shadows,
		}
		if not light:IsA("PointLight") then
			info.angle, info.face = r1(light.Angle), light.Face.Value
			info.size = if home:IsA("BasePart") then { r2(home.Size.X), r2(home.Size.Y), r2(home.Size.Z) } else { 0, 0, 0 }
		end
		return info
	end
	function addLamp(light: Light)
		local at = lampAt(light)
		if lamps[light] or not at or not RECORD_LIGHTING then
			return
		end
		local info = describeLamp(light)
		info.id, info.t, info.at = newId(), now(), place(at)
		lamps[light] = { id = info.id, info = info, cframe = at }
		table.insert(hub.batch.world, info)
	end
	function forgetLamp(light: Light)
		if lamps[light] then
			log({ t = now(), ["do"] = "world.remove", id = lamps[light].id })
			lamps[light] = nil
		end
	end
	local function changed(known: any, fresh: any): any
		local set: any = nil
		for key, value in fresh do
			if not same(known[key], value) then
				set = set or {}
				set[key], known[key] = value, value
			end
		end
		return set
	end
	function sampleLamps()
		local to, any = {}, false
		for light, lamp in lamps do
			local at = lampAt(light)
			if at and hasMoved(lamp :: any, at) then
				lamp.cframe, lamp.info.at = at, place(at)
				to[tostring(lamp.id)] = lamp.info.at
				any = true
			end
			if at then
				local set = changed(lamp.info, describeLamp(light))
				if set then
					log({ t = now(), ["do"] = "world.change", id = lamp.id, set = set })
				end
			end
		end
		if any then
			log({ t = exactly(), ["do"] = "world.move", to = to })
		end
	end
end

-- Effects: guide arrows and lasers (beams), trails, outlines (highlights) and particles. Each is one more thing in the
-- world. Only how it is set up is saved, never how it looks from moment to moment: the page draws that again. The ends of
-- a beam are saved as places on the parts they hang from, so following a player costs nothing extra.
-- A setting left as Roblox has it is not sent.
local addEffect, forgetEffect, sampleEffects, effectList
do
	local KINDS: { [string]: { string } } = {
		Beam = { "Enabled", "Color", "Transparency", "Texture", "TextureLength", "TextureMode", "TextureSpeed", "Width0", "Width1",
			"CurveSize0", "CurveSize1", "FaceCamera", "LightEmission", "LightInfluence", "Brightness", "Segments", "ZOffset" },
		Trail = { "Enabled", "Color", "Transparency", "Texture", "TextureLength", "TextureMode", "WidthScale", "Lifetime",
			"MaxLength", "MinLength", "FaceCamera", "LightEmission", "LightInfluence", "Brightness" },
		ParticleEmitter = { "Enabled", "Color", "Transparency", "Texture", "Size", "Squash", "Rate", "Lifetime", "Speed", "SpreadAngle",
			"Acceleration", "Drag", "Rotation", "RotSpeed", "EmissionDirection", "LockedToPart", "Orientation", "Shape", "ShapeStyle",
			"ShapeInOut", "LightEmission", "LightInfluence", "Brightness", "ZOffset", "TimeScale", "FlipbookLayout", "FlipbookMode", "FlipbookFramerate" },
		Fire = { "Enabled", "Color", "SecondaryColor", "Heat", "Size", "TimeScale" },
		Smoke = { "Enabled", "Color", "Opacity", "RiseVelocity", "Size", "TimeScale" },
		Sparkles = { "Enabled", "SparkleColor", "TimeScale" },
		Highlight = { "Enabled", "FillColor", "FillTransparency", "OutlineColor", "OutlineTransparency", "DepthMode" },
	}
	local LIMIT, MEMBERS = 600, 400
	local usual: { [string]: any } = {}
	local effects: { [Instance]: any } = {}
	local queue: { Instance } = {}
	local count, turnNow = 0, 1
	local hot: { [Instance]: boolean } = {}
	local FADES: { [string]: boolean } = { FillTransparency = true, OutlineTransparency = true, FillColor = true, OutlineColor = true, Adornee = true }
	local HOT_EVERY = 0.05
	local AGAIN = 4 -- seconds until one that told nothing is read anyway

	local function plain(value: any): any
		local kind = typeof(value)
		if kind == "ColorSequence" or kind == "NumberSequence" then
			local out, even = {}, true
			for index, key in value.Keypoints do
				local v: any = if kind == "ColorSequence" then hex(key.Value) else r3(key.Value)
				even = even and (index == 1 or v == out[2])
				table.insert(out, r3(key.Time))
				table.insert(out, v)
			end
			return if even then out[2] else out
		elseif kind == "NumberRange" then
			return { r2(value.Min), r2(value.Max) }
		elseif kind == "Color3" then
			return hex(value)
		elseif kind == "Vector3" then
			return { r2(value.X), r2(value.Y), r2(value.Z) }
		elseif kind == "Vector2" then
			return { r2(value.X), r2(value.Y) }
		elseif kind == "EnumItem" then
			return value.Value
		elseif kind == "number" then
			return r3(value)
		elseif kind == "string" then
			return if value == "" then nil else pictureId(value)
		end
		return value
	end
	-- Which saved part something hangs from, and where on it. 0 is the world itself.
	local function hold(part: any, at: CFrame): { number }
		local out = { 0 }
		if part and part:IsA("BasePart") and not part:IsA("Terrain") then
			savePart(part, true)
			if world[part] then
				out[1] = world[part].id
			end
		end
		local spot = if out[1] ~= 0 then part.CFrame:ToObjectSpace(at) else at
		for _, value in place(spot) do
			table.insert(out, value)
		end
		return out
	end
	local function holdPoint(point: any): any
		return if point and point:IsDescendantOf(workspace) then hold(point.Parent, point.WorldCFrame) else nil
	end
	local counted: { [Instance]: any } = setmetatable({}, { __mode = "k" }) :: any
	local function members(object: Instance?): { number }
		local out: { number } = {}
		if object and counted[object] and os.clock() - counted[object].at < 1 then
			return counted[object].list
		end
		if object and object:IsA("BasePart") and world[object] then
			table.insert(out, world[object].id)
		elseif object and object:IsA("Model") then
			for _, part in object:GetDescendants() do
				local known = part:IsA("BasePart") and world[part]
				if known then
					table.insert(out, known.id)
					if #out >= MEMBERS then
						break
					end
				end
			end
		end
		table.sort(out)
		if object and #out > 0 then
			counted[object] = { at = os.clock(), list = out }
		end
		return out
	end
	local function describe(object: any): any
		local info: any = {}
		for _, name in KINDS[object.ClassName] do
			pcall(function()
				local value = plain(object[name])
				info[name] = if value == nil then "" else value
			end)
		end
		if object:IsA("Beam") or object:IsA("Trail") then
			info.from, info.to = holdPoint(object.Attachment0) or 0, holdPoint(object.Attachment1) or 0
		elseif object:IsA("Highlight") then
			info.on = members(object.Adornee or object.Parent)
		else
			local home = object.Parent
			if home and home:IsA("Attachment") then
				info.from = holdPoint(home) or 0
			elseif home and home:IsA("BasePart") then
				info.from, info.box = hold(home, home.CFrame), { r2(home.Size.X), r2(home.Size.Y), r2(home.Size.Z) }
			end
		end
		return info
	end

	function addEffect(object: Instance)
		if KINDS[object.ClassName] and not effects[object] and count < LIMIT then
			count += 1
			local known: any = {}
			effects[object] = known
			table.insert(queue, object)
			-- A flash is over long before the next look, so what switches on, off or fades says so itself.
			local fades = object:IsA("Highlight")
			known.link = object.Changed:Connect(function(name: any)
				if name == "Enabled" or fades and FADES[name] then
					hot[object] = true
				else
					known.told = true
				end
			end)
		end
	end
	function forgetEffect(object: Instance)
		local known = effects[object]
		if known then
			count -= 1
			effects[object], hot[object] = nil, nil
			known.link:Disconnect()
			if known.info then
				log({ t = now(), ["do"] = "world.remove", id = known.info.id })
			end
		end
	end
	local function changed(object: Instance, known: any, clock: number)
		known.at = clock
		local fresh, set = describe(object), nil :: any
		for name, value in fresh do
			if not same(known.all[name], value) then
				set = set or {}
				set[name], known.info[name] = value, value
			end
		end
		if set then
			log({ t = now(), ["do"] = "world.change", id = known.info.id, set = set })
		end
		known.all = fresh
	end
	-- A little every frame, and each one three times a second at most, or twenty while it flashes.
	function sampleEffects()
		local began = os.clock()
		for object in hot do
			local known = effects[object]
			if not known or not known.info then
				hot[object] = nil
			elseif began - known.at >= HOT_EVERY then
				hot[object] = nil
				changed(object, known, began)
				if os.clock() - began > 0.0003 then
					break
				end
			end
		end
		for _ = 1, math.ceil(#queue / 15) do -- all of them about four times a second
			if os.clock() - began > 0.00015 then
				break
			end
			if turnNow > #queue then
				turnNow = 1
			end
			local object: any = queue[turnNow]
			local known = object and effects[object]
			if not known then
				queue[turnNow] = queue[#queue]
				queue[#queue] = nil
				continue
			end
			turnNow += 1
			if began - (known.at or 0) < WORLD_EVERY then
				continue
			end
			if known.info then
				-- The ends of a beam can be moved without the beam itself telling.
				local a, b = nil :: any, nil :: any
				if object:IsA("Beam") or object:IsA("Trail") then
					a, b = object.Attachment0 and object.Attachment0.CFrame, object.Attachment1 and object.Attachment1.CFrame
				end
				if known.told or a ~= known.a or b ~= known.b or began - known.at > (if object:IsA("Highlight") then 1 else AGAIN) then
					known.told, known.a, known.b = nil, a, b
					changed(object, known, began)
				end
				continue
			end
			known.at = began
			local fresh = describe(object)
			if object:IsDescendantOf(workspace) then
				local class = object.ClassName
				usual[class] = usual[class] or describe(Instance.new(class :: any))
				local info: any = { shape = "effect", kind = class, id = newId(), t = now() }
				for name, value in fresh do
					if not same(usual[class][name], value) then
						info[name] = value
					end
				end
				known.info = info
				table.insert(hub.batch.world, table.clone(info))
			end
			known.all = fresh
		end
	end
	function effectList(list: { any })
		for _, known in effects do
			if known.info then
				table.insert(list, known.info)
			end
		end
	end
end

-- The ground, in square tiles at fixed places: fine ones close by, coarse ones far away. Each is read a few points a
-- frame. Roblox doesn't say when a game digs or fills, so they are looked at again: every other
-- point of a tile, other ones each time, and all of it once one of those is not where it was. Those near the player often, those where
-- something just changed most often. Only the top of the ground is kept, so a tunnel or an overhang doesn't show.
local groundList: (list: { any }) -> ()
local sampleGround: () -> ()
do
	local POINTS, BUDGET = 17, 0.0003 -- points along one side, seconds a frame
	local LEVELS = { { cell = 4, reach = 130 }, { cell = 16, reach = 520 }, { cell = 64, reach = 2000 } }
	-- One letter for a small step from what the points before it suggest, "~" and three letters for a big one, a space for no ground.
	local LETTERS = {}
	for code = 33, 125 do
		if code ~= 34 and code ~= 92 then
			table.insert(LETTERS, string.char(code))
		end
	end
	local BASE = #LETTERS
	local function pack(values: { any }): string
		local out = table.create(#values)
		for index, value in values do
			if not value then
				table.insert(out, " ")
				continue
			end
			local column = (index - 1) % POINTS
			local left = if column > 0 then values[index - 1] else nil
			local up = values[index - POINTS]
			local corner = if column > 0 then values[index - POINTS - 1] else nil
			local guess = if left and up and corner then left + up - corner else left or up or 0
			local step = value - guess
			step = if step >= 0 then step * 2 else -step * 2 - 1
			if step < BASE then
				table.insert(out, LETTERS[step + 1])
			else
				step = math.min(step, BASE ^ 3 - 1)
				table.insert(out, "~" .. LETTERS[step // BASE ^ 2 + 1] .. LETTERS[step // BASE % BASE + 1] .. LETTERS[step % BASE + 1])
			end
		end
		return table.concat(out)
	end
	local top, dry = RaycastParams.new(), RaycastParams.new()
	for _, params in { top, dry } do
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = { workspace.Terrain }
	end
	top.IgnoreWater, dry.IgnoreWater = false, true

	local tiles: { [string]: any } = {}
	local AGAIN = { 2.5, 12 } -- seconds until a tile is read again, by level. The coarsest is read once
	local NEAR, NEAR_AGAIN, HOT_AGAIN, HOT = 40, 0.7, 0.4, 4 -- studs, seconds, seconds after a change, and for how long
	local work: any, chooseAt, digAt = nil, 0, 0
	local function begin(key: string, cell: number, x: number, z: number, high: number)
		work = { key = key, cell = cell, x = x, z = z, high = high, h = table.create(POINTS ^ 2), w = table.create(POINTS ^ 2), m = {}, kinds = table.create(POINTS ^ 2), of = {}, at = 0, wet = false, some = false }
	end
	local function choose(eye: Vector3)
		local best, bestFar, high = nil, math.huge, math.round(eye.Y / 1000) * 1000 + 1000
		for index, level in LEVELS do
			local wide = level.cell * (POINTS - 1)
			local reach = math.ceil(level.reach / wide)
			local i, j = eye.X // wide, eye.Z // wide
			for a = i - reach, i + reach do
				for b = j - reach, j + reach do
					local dx, dz = math.max(a * wide - eye.X, eye.X - (a + 1) * wide, 0), math.max(b * wide - eye.Z, eye.Z - (b + 1) * wide, 0)
					local far = math.sqrt(dx * dx + dz * dz)
					if far <= level.reach then
						local key = `{index} {a} {b}`
						if not tiles[key] and far / level.reach + index * 0.4 < bestFar then
							best, bestFar = { key, level.cell, a * wide, b * wide, high }, far / level.reach + index * 0.4
						end
					end
				end
			end
		end
		if best then
			begin(table.unpack(best))
			return
		end
		local at = os.clock()
		if at - digAt > 3 then
			digAt = at
			for key, tile in tiles do -- far behind the player
				if tile.level < 3 and (Vector3.new(tile.x, eye.Y, tile.z) - eye).Magnitude > LEVELS[tile.level].reach * 2.5 then
					tiles[key] = nil
					if tile.info then
						log({ t = now(), ["do"] = "world.remove", id = tile.info.id })
					end
				end
			end
		end
		local late, lateKey, lateTile = 1, nil :: string?, nil :: any
		for key, tile in tiles do
			local wait = AGAIN[tile.level]
			if wait then
				local wide = LEVELS[tile.level].cell * (POINTS - 1)
				local far = math.max(tile.x - eye.X, eye.X - tile.x - wide, tile.z - eye.Z, eye.Z - tile.z - wide)
				if far <= LEVELS[tile.level].reach then
					wait = if at < tile.hot then HOT_AGAIN elseif tile.level == 1 and far < NEAR then NEAR_AGAIN else wait
					local over = (at - tile.read) / wait
					if over > late then
						late, lateKey, lateTile = over, key, tile
					end
				end
			end
		end
		if lateKey then
			begin(lateKey, LEVELS[lateTile.level].cell, lateTile.x, lateTile.z, high)
			lateTile.turn = (lateTile.turn or 0) + 1
			work.old, work.at = lateTile, lateTile.turn % 2 + lateTile.turn // 2 % 2 * POINTS
		end
	end
	local function heat(tile: any) -- a hole seldom stops at the edge of a tile
		local wide = LEVELS[tile.level].cell * (POINTS - 1)
		for _, other in tiles do
			if other.level == tile.level and math.abs(other.x - tile.x) <= wide and math.abs(other.z - tile.z) <= wide then
				if other ~= tile then
					other.read = 0 -- now, so a pool doesn't fill half by half
				end
				other.hot, chooseAt = os.clock() + HOT, 0
			end
		end
	end
	local function finish()
		local done = work
		work = nil
		local known = tiles[done.key]
		if not done.some and not (known and known.info) then
			tiles[done.key] = { level = tonumber(string.sub(done.key, 1, 1)), x = done.x, z = done.z, read = os.clock(), hot = 0, h = done.h, w = done.w, kinds = done.kinds }
			return
		end
		local terrain = workspace.Terrain
		local colors = {}
		for _, material in done.of do
			local ok, color = pcall(terrain.GetMaterialColor, terrain, material)
			table.insert(colors, if ok then hex(color) else "#7a9a5a")
		end
		local names = {}
		for _, material in done.of do
			table.insert(names, material.Name)
		end
		local fresh: any = {
			h = pack(done.h),
			m = if #names > 1 then table.concat(done.m) else "",
			of = names,
			colors = colors,
			w = if done.wet then pack(done.w) else "",
			water = if done.wet then { hex(terrain.WaterColor), r2(terrain.WaterTransparency) } else {},
		}
		if known and known.info then
			local set: any = nil
			for name, value in fresh do
				if not same(known.info[name], value) then
					set = set or {}
					set[name], known.info[name] = value, value
				end
			end
			if set then
				log({ t = now(), ["do"] = "world.change", id = known.info.id, set = set })
				heat(known)
			end
			known.read, known.h, known.w, known.kinds = os.clock(), done.h, done.w, done.kinds
			return
		end
		fresh.shape, fresh.id, fresh.t, fresh.cell, fresh.x, fresh.z = "ground", newId(), now(), done.cell, done.x, done.z
		tiles[done.key] = { level = tonumber(string.sub(done.key, 1, 1)), x = done.x, z = done.z, read = os.clock(), hot = 0, h = done.h, w = done.w, kinds = done.kinds, info = fresh }
		if known then -- there was nothing here before
			heat(tiles[done.key])
		end
		table.insert(hub.batch.world, table.clone(fresh))
	end
	function sampleGround()
		local camera, began = workspace.CurrentCamera, os.clock()
		if not work then
			if not camera or began - chooseAt < 0.05 then
				return
			end
			chooseAt = began
			if workspace.Terrain.MaxExtents.Max.X <= workspace.Terrain.MaxExtents.Min.X or workspace.Terrain:CountCells() == 0 then
				chooseAt = began + 2 -- no ground in this game, so look again later
				return
			end
			choose(camera.CFrame.Position)
			return
		end
		local down, fine = Vector3.new(0, -4000, 0), 16 / work.cell
		repeat
			local index, old = work.at, work.old
			local from = Vector3.new(work.x + index % POINTS * work.cell, work.high, work.z + index // POINTS * work.cell)
			local hit = workspace:Raycast(from, down, top)
			local wet = false
			if hit and hit.Material == Enum.Material.Water then
				wet, work.wet, work.some = math.round(hit.Position.Y * 4), true, true
				hit = workspace:Raycast(from, down, dry)
			end
			if old then
				local height, kind = if hit then math.round(hit.Position.Y * fine) else false, if hit then hit.Material else false
				if old.h[index + 1] ~= height or old.w[index + 1] ~= wet or old.kinds[index + 1] ~= kind then
					begin(work.key, work.cell, work.x, work.z, work.high) -- it changed, so read all of it
					return
				end
				work.at += 2
				if work.at // POINTS > index // POINTS then -- on to the next row but one
					work.at = (index // POINTS + 2) * POINTS + old.turn % 2
				end
				if work.at >= POINTS ^ 2 then
					old.read, work = os.clock(), nil
					if old.read < old.hot then
						chooseAt = 0
					end
					return
				end
				continue
			end
			work.w[index + 1] = wet
			work.kinds[index + 1] = if hit then hit.Material else false
			work.h[index + 1] = if hit then math.round(hit.Position.Y * fine) else false
			local letter = 0
			if hit then
				work.some = true
				letter = table.find(work.of, hit.Material) or 0
				if letter == 0 then
					table.insert(work.of, hit.Material)
					letter = #work.of
				end
			end
			work.m[index + 1] = string.char(64 + letter)
			work.at += 1
		until work.at == POINTS ^ 2 or os.clock() - began > BUDGET
		if work.at == POINTS ^ 2 then
			finish()
		end
	end
	function groundList(list: { any })
		for _, tile in tiles do
			if tile.info then
				table.insert(list, tile.info)
			end
		end
	end
end

-- Everything that sets how the world is lit, watched like one more thing in the world.
local LIGHTING: { [string]: { string } } = {
	Lighting = { "Brightness", "Ambient", "OutdoorAmbient", "ColorShift_Top", "ColorShift_Bottom", "ExposureCompensation",
		"EnvironmentDiffuseScale", "EnvironmentSpecularScale", "GlobalShadows", "ShadowSoftness", "ClockTime",
		"FogColor", "FogStart", "FogEnd", "LightingStyle" },
	Atmosphere = { "Density", "Offset", "Color", "Decay", "Glare", "Haze" },
	Clouds = { "Enabled", "Cover", "Density", "Color" },
	ColorCorrectionEffect = { "Enabled", "Brightness", "Contrast", "Saturation", "TintColor" },
	ColorGradingEffect = { "Enabled", "TonemapperPreset" },
	BloomEffect = { "Enabled", "Intensity", "Size", "Threshold" },
	BlurEffect = { "Enabled", "Size" },
	DepthOfFieldEffect = { "Enabled", "FarIntensity", "NearIntensity", "FocusDistance", "InFocusRadius" },
	SunRaysEffect = { "Enabled", "Intensity", "Spread" },
	Sky = { "SkyboxBk", "SkyboxDn", "SkyboxFt", "SkyboxLf", "SkyboxRt", "SkyboxUp", "SkyboxOrientation", "SunAngularSize", "MoonAngularSize",
		"SunTextureId", "CelestialBodiesShown", "StarCount" },
}
local function plainValue(value: any): any
	local kind = typeof(value)
	if kind == "Color3" then
		return hex(value)
	elseif kind == "Vector3" then
		return { r3(value.X), r3(value.Y), r3(value.Z) }
	elseif kind == "EnumItem" then
		return value.Name
	end
	return if kind == "number" then r3(value) else value
end
local function describeLighting(): any
	local out: any = {}
	local function read(object: Instance)
		local values: any = {}
		for _, property in LIGHTING[object.ClassName] or {} do
			pcall(function()
				local value = (object :: any)[property]
				values[property] = plainValue(value)
				if string.sub(property, 1, 6) == "Skybox" and type(value) == "string" then
					pictureId(value)
				end
			end)
		end
		if next(values) then
			local name, n = object.ClassName, 1
			while out[name] do -- a game can stack several of the same effect
				n += 1
				name = object.ClassName .. n
			end
			out[name] = values
		end
	end
	read(Lighting)
	out.Lighting.sun, out.Lighting.moon = plainValue(Lighting:GetSunDirection()), plainValue(Lighting:GetMoonDirection())
	for _, home in { Lighting :: Instance, workspace.CurrentCamera, workspace.Terrain } do
		for _, object in home:GetChildren() do
			if object ~= Lighting then
				read(object)
			end
		end
	end
	return out
end
local function sampleLighting()
	local fresh = describeLighting()
	if not hub.lit then
		hub.lit = { shape = "lighting", id = newId(), t = now(), is = {} }
		for name, values in fresh do
			hub.lit[name] = values
			hub.lit.is[name] = true
		end
		table.insert(hub.batch.world, table.clone(hub.lit))
		return
	end
	local set: any, clear = nil, false
	for name, values in fresh do
		local before, different = hub.lit[name], false
		for key, value in values do
			different = different or not before or not same(before[key], value)
		end
		if different then
			set = set or {}
			set[name], hub.lit[name] = values, values
		end
	end
	for name in hub.lit.is do
		clear = clear or not fresh[name]
	end
	for name in fresh do
		clear = clear or not hub.lit.is[name]
	end
	if clear then -- an effect came or went
		set = set or {}
		hub.lit.is = {}
		for name in fresh do
			hub.lit.is[name] = true
		end
		set.is = hub.lit.is
	end
	if set then
		log({ t = now(), ["do"] = "world.change", id = hub.lit.id, set = set })
	end
end

return {
	lamps = lamps, addLamp = addLamp, forgetLamp = forgetLamp, sampleLamps = sampleLamps, effectList = effectList, forgetEffect = forgetEffect,
	sampleEffects = sampleEffects, addEffect = addEffect, groundList = groundList, sampleGround = sampleGround, describeLighting = describeLighting, sampleLighting = sampleLighting,
}
