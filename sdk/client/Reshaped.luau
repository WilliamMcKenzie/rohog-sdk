--!strict
-- Models a game reshapes while it runs, such as melting ice. A model that can't change is never looked at. One built in
-- code gets a quick look now and then, and only when its shape changed are the triangles that came and went saved.
local Common = require(script.Parent.Common)
local log, now, spent, trouble, hub = Common.log, Common.now, Common.spent, Common.trouble, Common.hub

local MOST_SEEN = 2500 -- a model with more solid triangles than this is left out. A mostly see-through model is left out too
local MOST_FACES = 5000 -- and one with more than this isn't even read
local SAVED, REFILL = 1200, 200 -- triangles that can be saved at once, and how many more each second, for all models together
local STEP = 0.75 -- seconds between saves of a model that changes. One that goes on changing gets there half as often, or a quarter as often
-- while the device can't keep up. Longer too once those triangles are used up
local GRID = 0.1 -- points are rounded to this, in studs. Finer for small models
local RANGE = 250 -- studs from the camera
local SLICE = 0.0003 -- seconds a frame
local SHARE = 0.01 -- most of the time that looking at one model may take. Reading a large one can't be stopped halfway, so on a slow device it waits longer

type Watched = { mesh: any, parts: { BasePart }, due: number, still: number, busy: number, sum: number?, seen: { [string]: number }?, next: number, whole: boolean, same: number, size: number? }
local watched: { [any]: Watched } = {}

local Reshaped = {}

function Reshaped.watch(part: any)
	local content = part.MeshContent
	if content.SourceType ~= Enum.ContentSourceType.Object then
		return
	end
	local one = watched[content.Object]
	if not one then
		one = { mesh = content.Object, parts = {}, due = 0, still = 0, busy = 0, next = 0, whole = false, same = 0 }
		watched[content.Object] = one
	end
	if not table.find(one.parts, part) then
		table.insert(one.parts, part)
	end
end

-- The server throws away what came before a full picture, so each changed model is said again in full.
function Reshaped.again()
	for _, one in watched do
		if one.seen then
			one.whole, one.due, one.sum = true, 0, nil
		end
	end
end

function Reshaped.start(world: any)
	local began, worked = os.clock(), 0 -- worked: seconds that the look at this model took so far
	local function rest()
		if os.clock() - began > SLICE then
			worked += os.clock() - began
			spent("reshaped", os.clock() - began)
			Common.breather()
			began = os.clock()
		end
	end
	-- One number for where every point is and which color every corner has.
	local function sumOf(mesh: any): number?
		local points, faces = mesh:GetVertices(), mesh:GetFaces()
		if #faces > MOST_FACES then
			return nil
		end
		local sum = #points * 7 + #faces * 13
		if #points > 0 and #faces > 0 then
			local at, inks = mesh:BatchGetValues(points), mesh:BatchGetFaceAttributes(Enum.MeshAttribute.Color, faces)
			rest()
			for i, p in at do
				sum += (p.X + p.Y * 3 + p.Z * 7) * (i % 101 + 1)
			end
			for i, c in inks do
				sum += (tonumber(c[1]) or 0) * (i % 97 + 1) % 8191
			end
		end
		rest()
		return sum
	end
	local room, roomAt = SAVED, began -- goes below zero after a big change, and then the next one waits

	local function look(one: Watched, part: BasePart)
		local mesh = one.mesh
		local sum = sumOf(mesh)
		if not sum then
			one.due = os.clock() + 10
			return
		end
		local first = one.sum == nil and not one.whole
		if sum == one.sum or first then
			one.sum, one.same, one.size = sum, now(), mesh and #mesh:GetVertices() * 65536 + #mesh:GetFaces()
			one.still += 1
			one.busy = 0
			one.due = os.clock() + (if one.still < 20 then 1 else 2)
			return
		end
		one.still, one.busy = 0, one.busy + 1
		one.due = os.clock() + STEP * math.clamp(one.busy / 4, 1, if hub.slow then 4 else 2)
		room, roomAt = math.min(SAVED, room + (os.clock() - roomAt) * REFILL), os.clock()
		if room <= 0 then
			return
		end
		-- Everything is read in one go, so it fits together. Working it out can take a few frames.
		-- The change came somewhere between when the old shape was last seen and now. The replay shows both for that long, so
		-- there is never a gap where the game swapped a part for a piece of this model.
		local t, seenAt = one.same, now()
		local points, faces = mesh:GetVertices(), mesh:GetFaces()
		local at, corners = mesh:BatchGetValues(points), mesh:BatchGetFaceAttributes(Enum.MeshAttribute.Vertex, faces)
		local inks = mesh:BatchGetFaceAttributes(Enum.MeshAttribute.Color, faces)
		local colorIds = mesh:GetColors()
		local colors, alphas = {}, {}
		if #colorIds > 0 then
			colors, alphas = mesh:BatchGetValues(colorIds)
		end
		local picked = {} -- a few triangles from all over it, to see how it is shaded
		for i = 1, #faces, math.max(1, #faces // 12) do
			table.insert(picked, faces[i])
		end
		local ups = if #faces > 0 then mesh:BatchGetFaceAttributes(Enum.MeshAttribute.Normal, picked) else {}
		local up = ups[1] and ups[1][1]
		local soft = false -- its corners lean different ways, so it looks round
		for _, each in ups do
			if each[1] and each[2] and each[1] ~= each[2] and not soft then
				local a, b = mesh:GetNormal(each[1]), mesh:GetNormal(each[2])
				soft = a ~= nil and b ~= nil and a:Dot(b) < 0.999
			end
			if each[1] ~= up or each[2] ~= up or each[3] ~= up then
				up = nil
			end
		end
		local normal = if up then mesh:GetNormal(up) else nil
		-- With as many points and triangles as before, points only moved, such as a dented sheet or waves. Then the new shape simply
		-- takes the old one's place, because both at once would look like two sheets.
		local size = #points * 65536 + #faces
		if size == one.size then
			t = seenAt
		end
		one.size = size
		rest()
		local pointAt, colorAt = {}, {}
		for i, id in points do
			pointAt[id] = i
		end
		rest()
		for i, id in colorIds do
			colorAt[id] = i
		end
		rest()
		local own = (part :: any).MeshSize
		local scale = part.Size / Vector3.new(math.max(own.X, 1e-3), math.max(own.Y, 1e-3), math.max(own.Z, 1e-3))
		local grid = math.min(GRID, math.max(part.Size.X, part.Size.Y, part.Size.Z) / 100)
		local places: { string } = {}
		local tints: { string } = {}
		local before, seen, add, count, total = one.seen or {}, {}, {}, one.next, 0
		local faint = 0
		for i, corner in corners do
			local ink = inks[i]
			local said, clear = {}, 0
			for k = 1, 3 do
				local p = pointAt[corner[k]]
				if not places[p] then
					local v = at[p] * scale / grid
					places[p] = string.format("%d,%d,%d", math.round(v.X), math.round(v.Y), math.round(v.Z))
				end
				local c = ink and colorAt[ink[k]]
				if c and alphas[c] < 0.75 then
					clear += 1
				end
				if c and not tints[c] then
					local v = colors[c]
					tints[c] = string.format("%d", math.round(v.R * 16) * 289 + math.round(v.G * 16) * 17 + math.round(v.B * 16))
				end
				said[k] = places[p] .. "," .. (if c then tints[c] else "4912")
			end
			if clear == 3 and ink and alphas[colorAt[ink[1]]] > 0.05 then
				faint += 1
			end
			if clear == 0 and places[pointAt[corner[1]]] ~= places[pointAt[corner[2]]] and places[pointAt[corner[2]]] ~= places[pointAt[corner[3]]] and places[pointAt[corner[1]]] ~= places[pointAt[corner[3]]] then
				local key = table.concat(said, ",")
				if not seen[key] then
					total += 1
					if before[key] and not one.whole then
						seen[key] = before[key]
					else
						seen[key] = count
						count += 1
						table.insert(add, key)
					end
				end
			end
			if i % 4 == 0 then
				rest()
			end
		end
		if total > MOST_SEEN or faint > total then
			one.sum, one.due = sum, os.clock() + 10
			return
		end
		local gone = {}
		if one.seen and not one.whole then
			for key, number in before do
				if not seen[key] then
					table.insert(gone, number)
				end
			end
			rest()
		end
		local whole = one.whole or not one.seen
		one.sum, one.same = sum, seenAt
		if not whole and #add == 0 and #gone == 0 then
			return
		end
		room -= #add
		local entry: any = { t = t, seen = seenAt, ["do"] = "world.reshape", grid = grid, from = one.next, add = table.concat(add, ";"), gone = gone, all = if whole then true else nil, soft = if soft then true else nil }
		if normal then
			entry.up = { math.round(normal.X * 100) / 100, math.round(normal.Y * 100) / 100, math.round(normal.Z * 100) / 100 }
		end
		one.seen, one.next, one.whole = seen, count, false
		for _, each in one.parts do
			if world[each] then
				local mine = table.clone(entry)
				mine.id = world[each].id
				log(mine)
			end
		end
	end

	task.spawn(function()
		while true do
			task.wait(if next(watched) then 0.05 else 1)
			began = os.clock()
			local camera, best, part, near = workspace.CurrentCamera, nil :: Watched?, nil :: BasePart?, RANGE
			for key, one in watched do
				if one.due <= began and camera then
					for i = #one.parts, 1, -1 do
						local each = one.parts[i]
						if not each.Parent then
							table.remove(one.parts, i)
						elseif world[each] then
							local away = each.CFrame:PointToObjectSpace(camera.CFrame.Position):Abs() - each.Size / 2
							local far = Vector3.new(math.max(away.X, 0), math.max(away.Y, 0), math.max(away.Z, 0)).Magnitude
							if far < near then
								best, part, near = one, each, far
							elseif far > RANGE then
								one.due = began + 4
							end
						end
					end
					if #one.parts == 0 then
						watched[key] = nil
					end
				end
			end
			if best and part then
				worked = 0
				local ok, problem = pcall(look, best, part)
				worked += os.clock() - began
				best.due = math.max(best.due, os.clock() + math.min(worked / SHARE, 5))
				if not ok then
					best.due = os.clock() + 30
					trouble("reshaped", problem)
				end
			end
			spent("reshaped", os.clock() - began)
		end
	end)
end

return Reshaped
