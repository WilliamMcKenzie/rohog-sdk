--!strict
-- Rohog recorder, player side. Watches UI, presses, camera, world and FPS, and sends
-- one small compressed batch a second to the server script next to it. It never changes the game.
-- Only the end of a session is kept, so every so often it also sends the whole picture as it is now
-- (a "key"), and the server throws away what came before. The work is split over the modules inside this script.
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local HttpService = game:GetService("HttpService")
local Lighting = game:GetService("Lighting")
local Stats = game:GetService("Stats")

for _, name in { "Start", "Common", "Shapes", "Screen", "Reshaped", "World", "Effects" } do
	script:WaitForChild(name)
end
local Start = require(script.Start)
Start.begin() -- the lines below only run for a player who is recorded
local Common = require(script.Common)
local ask, hub, remote, gameEvent, player, playerGui, RECORD_WORLD = Common.ask, Common.hub, Common.remote, Common.gameEvent, Common.player, Common.playerGui, Common.RECORD_WORLD
local RECORD_LIGHTING, RECORD_EFFECTS, RECORD_UI, RECORD_INPUT, RECORD_PLAYERS, WORLD_EVERY, BODY_EVERY = Common.RECORD_LIGHTING, Common.RECORD_EFFECTS, Common.RECORD_UI, Common.RECORD_INPUT, Common.RECORD_PLAYERS, Common.WORLD_EVERY, Common.BODY_EVERY
local SAMPLE, WORLD_LIMIT, facts, KEY_EVERY, now, exactly, r1 = Common.SAMPLE, Common.WORLD_LIMIT, Common.facts, Common.KEY_EVERY, Common.now, Common.exactly, Common.r1
local r2, r3, newBatch, log, trouble, clean, place = Common.r2, Common.r3, Common.newBatch, Common.log, Common.trouble, Common.clean, Common.place
local pack, spent = Common.pack, Common.spent
local Shapes = require(script.Shapes)
local allUses = Shapes.allUses
local Screen = require(script.Screen)
local uiIds, uiSent, views, markUi, forgetUi, watchUi, lookAtUi = Screen.uiIds, Screen.uiSent, Screen.views, Screen.markUi, Screen.forgetUi, Screen.watchUi, Screen.lookAtUi
local readUi, onBegan, onEnded, samplePresses, sampleMouse, sampleCursor = Screen.readUi, Screen.onBegan, Screen.onEnded, Screen.samplePresses, Screen.sampleMouse, Screen.sampleCursor
local Reshaped = require(script.Reshaped)
local World = require(script.World)
local world, order, bending, waiting, unseen, told, LIMBS = World.world, World.order, World.bending, World.waiting, World.unseen, World.told, World.LIMBS
local limbs, skins, skinOf, infoOf, showsNothing, forgetPart, scanWorld, sampleMoving, sampleBodies = World.limbs, World.skins, World.skinOf, World.infoOf, World.showsNothing, World.forgetPart, World.scanWorld, World.sampleMoving, World.sampleBodies
local sampleBends, sampleSigns = World.sampleBends, World.sampleSigns
local Effects = require(script.Effects)
local lamps, addLamp, forgetLamp, sampleLamps, effectList, forgetEffect, sampleEffects = Effects.lamps, Effects.addLamp, Effects.forgetLamp, Effects.sampleLamps, Effects.effectList, Effects.forgetEffect, Effects.sampleEffects
local addEffect, groundList, sampleGround, describeLighting, sampleLighting = Effects.addEffect, Effects.groundList, Effects.sampleGround, Effects.describeLighting, Effects.sampleLighting

local allFrames, allSeconds, lastFacts = 0, 0, 0

local shots: { any } = {}
local function sampleCamera()
	local camera = workspace.CurrentCamera
	if camera then
		local row: any = place(camera.CFrame)
		row[8] = r1(camera.FieldOfView)
		local axis, angle = camera.CFrame:ToAxisAngle()
		local s = math.sin(angle / 2)
		for k, v in { axis.X * s, axis.Y * s, axis.Z * s, math.cos(angle / 2) } do
			row[k + 3] = math.floor(v * 10000 + 0.5) / 10000
		end
		table.insert(row, 1, exactly())
		table.insert(shots, row)
	end
end

-- Keep only the camera samples needed to rebuild the path between them.
local function flushCamera()
	local count = #shots
	if count == 0 then
		return
	end
	local keep = { [1] = true, [count] = true }
	local stack = { { 1, count } }
	while #stack > 0 do
		local range = table.remove(stack) :: any
		local a, b = shots[range[1]], shots[range[2]]
		local worst, at = 1, nil
		for i = range[1] + 1, range[2] - 1 do
			local row = shots[i]
			local u = if b[1] > a[1] then (row[1] - a[1]) / (b[1] - a[1]) else 0
			for k = 2, 9 do
				local tolerance = if k <= 4 then 0.02 elseif k <= 8 then 0.0006 else 0.1
				local off = math.abs(a[k] + (b[k] - a[k]) * u - row[k]) / tolerance
				if off > worst then
					worst, at = off, i
				end
			end
		end
		if at then
			keep[at] = true
			table.insert(stack, { range[1], at })
			table.insert(stack, { at, range[2] })
		end
	end
	for i, row in shots do
		if keep[i] then
			table.insert(hub.batch.camera, row)
		end
	end
	shots = {}
end

local function fire(text: string)
	local data = pack(text)
	hub.sentBytes += buffer.len(data)
	remote:FireServer("log", data)
end

-- Turning a batch into text and packing it takes a while when a lot happened, so that work is spread over frames.
local sending = false
local function send()
	local PIECE = 40 -- parts of the world in one line
	local HANDFUL = 40000 -- letters packed at once
	if sending then
		return -- what is new waits in the next batch
	end
	sending = true
	local began = os.clock()
	flushCamera()
	local current: any = hub.batch
	hub.batch = newBatch()
	local lines, letters = {}, 0
	local function rest() -- waits for the next frame once this one has had a millisecond of it
		if os.clock() - began > 0.001 then
			spent("send", os.clock() - began)
			Common.breather()
			began = os.clock()
		end
	end
	local function off()
		if #lines > 0 then
			fire(table.concat(lines, "\n") .. "\n")
			lines, letters = {}, 0
			rest()
		end
	end
	local function add(out: any)
		local line = HttpService:JSONEncode(out)
		table.insert(lines, line)
		letters += #line
		if letters > HANDFUL then
			off()
		end
		rest()
	end
	local ok, problem = pcall(function()
		if #current.uses > 0 or #current.skins > 0 then
			add({ uses = current.uses, skins = current.skins })
		end
		for _, key in { "world", "ui", "log" } do
			local all = current[key]
			for first = 1, #all, PIECE do
				add({ [key] = table.move(all, first, math.min(first + PIECE - 1, #all), 1, {}) })
			end
		end
		if current.facts then
			add({ facts = current.facts })
		end
		local out: any = {}
		for _, key in { "stats", "camera" } do
			if #current[key] > 0 then
				out[key] = current[key]
			end
		end
		if next(out) then
			add(out)
		end
		off()
	end)
	spent("send", os.clock() - began)
	sending = false
	if not ok then
		trouble("send", problem)
	end
	ask()
end

-- How often something is looked at also depends on what that costs on this device. All looks of one kind together may take a small
-- share of the time (hub.share), so a look that took long waits longer for its next turn. That holds for anything that changes a
-- lot: moving parts, busy menus, a crowd. When this frame has no room left, a look that can wait goes to one of the next frames.
local taken: { [string]: number } = {} -- seconds each kind took since its last turn
local turnAt: { [string]: number } = {}
local SELDOM = 0.7 -- seconds, and the longest it waits because of this
local function due(name: string, every: number, soon: boolean?): boolean
	local past, cost = hub.frameAt - (turnAt[name] or 0), (taken[name] or 0) / hub.share
	if not (soon and cost <= every) and past < math.max(every, math.min(cost, SELDOM)) then
		return false
	elseif past < every + 0.2 and hub.worked - hub.workedAt > hub.allow then
		return false
	end
	turnAt[name], taken[name] = hub.frameAt, 0
	return true
end
local function guard(name: string, action: (more: boolean?) -> (), more: boolean?, kind: string?)
	local before = os.clock()
	local ok, problem = pcall(action, more)
	local took = os.clock() - before
	spent(name, took)
	taken[kind or name] = (taken[kind or name] or 0) + took
	if not ok then
		trouble(name, problem)
	end
end

local function addPart(object: Instance)
	if object:IsA("BasePart") then
		if RECORD_WORLD then
			table.insert(waiting, object)
		end
	elseif object:IsA("Light") then
		addLamp(object)
	elseif object:IsA("GuiBase2d") or object:IsA("UIBase") then
		watchUi(object)
	elseif RECORD_EFFECTS then
		addEffect(object)
	end
end

local START_SLICE = 0.002 -- seconds a frame for the first look at everything in the game
local function queueWorld()
	local camera = workspace.CurrentCamera
	local eye = if camera then camera.CFrame.Position else Vector3.zero
	local list = {}
	-- One by one down the tree. A list of everything in the game would take many MB at the moment a phone has the least to spare.
	local stack, began = workspace:GetChildren(), os.clock()
	while #stack > 0 do
		local object = table.remove(stack) :: Instance
		if not object.Parent then
			continue -- gone since
		end
		for _, child in object:GetChildren() do
			table.insert(stack, child)
		end
		if object:IsA("GuiBase2d") or object:IsA("UIBase") then
			watchUi(object)
		elseif object:IsA("Light") then
			addLamp(object)
		elseif RECORD_WORLD and object:IsA("BasePart") and not LIMBS[object.Name] and showsNothing(object) then
			table.insert(unseen, object)
			told.listen(object)
		elseif RECORD_WORLD and object:IsA("BasePart") then
			local distance = (object.Position - eye).Magnitude
			table.insert(list, { part = object, score = object.Size.Magnitude / (distance + 20) })
		elseif RECORD_EFFECTS then
			addEffect(object)
		end
		if os.clock() - began > START_SLICE then
			spent("start", os.clock() - began)
			Common.breather()
			began = os.clock()
		end
	end
	table.sort(list, function(a, b)
		return a.score > b.score
	end)
	spent("start", os.clock() - began)
	for index = 1, math.min(#list, WORLD_LIMIT) do
		table.insert(waiting, list[index].part)
	end
end

-- The screen reports 1 x 1 until the game window is ready.
for _ = 1, 100 do
	local early = workspace.CurrentCamera
	if early and early.ViewportSize.X > 1 then
		break
	end
	task.wait(0.03)
end
local camera = workspace.CurrentCamera
local viewport = if camera then camera.ViewportSize else Vector2.new(1280, 720)
local view = Screen.wholeScreen(viewport)
local start: any = {
	screen = { math.round(view.X), math.round(view.Y) },
	device = Start.device(),
	clock = r2(Lighting.ClockTime),
	every = r3(WORLD_EVERY), -- seconds between two places of something that moves
	body = r3(BODY_EVERY), -- the same for players' bodies
	errors = if Common.RECORD_ERRORS then true else nil, -- so a replay without any can say there were none
	lighting = if RECORD_LIGHTING then describeLighting() else nil,
}
fire(HttpService:JSONEncode({ start = start }) .. "\n")

local function changeView(object: Instance)
	if object:IsA("BasePart") or object:IsA("Camera") then
		local frame = object:FindFirstAncestorWhichIsA("ViewportFrame")
		if frame then
			views[frame] = nil
			markUi(frame)
		end
	end
end
if RECORD_UI then
	task.defer(function() -- once what is below listens, so nothing is missed in between
		local before = os.clock()
		for _, object in playerGui:GetDescendants() do
			watchUi(object)
			if os.clock() - before > 0.002 then
				spent("startUi", os.clock() - before)
				Common.breather()
				before = os.clock()
			end
		end
		spent("startUi", os.clock() - before)
	end)
end
playerGui.DescendantAdded:Connect(function(object)
	watchUi(object)
	changeView(object)
end)
playerGui.DescendantRemoving:Connect(function(object)
	changeView(object)
	local parent = object.Parent
	forgetUi(object)
	if parent and uiIds[parent] then
		task.defer(markUi, parent)
	end
end)

if RECORD_INPUT then
	UserInputService.InputBegan:Connect(onBegan)
	UserInputService.InputEnded:Connect(onEnded)
end
GuiService.MenuOpened:Connect(function()
	Screen.menu.turn(true)
end)
GuiService.MenuClosed:Connect(function()
	Screen.menu.turn(false)
end)
local function cleanData(data: any): any
	if type(data) == "string" then
		return clean(data)
	elseif type(data) == "table" then
		local copy: any = {}
		for key, value in data do
			copy[if type(key) == "string" then clean(key, "exact") else key] = cleanData(value)
		end
		return copy
	end
	return data
end
gameEvent.Event:Connect(function(name: string, data: any)
	log({ t = now(), ["do"] = "event", name = clean(tostring(name), "exact"), data = cleanData(data) })
end)

-- Tools the player holds are part of the game, so they are kept and named.
local holding: { [Instance]: string } = {}
local function watchCharacter(character: Model)
	table.clear(holding)
	local function held(object: Instance)
		if object:IsA("Tool") then
			holding[object] = clean(object.Name)
			log({ t = now(), ["do"] = "equip", name = clean(object.Name) })
		end
	end
	for _, object in character:GetChildren() do
		held(object)
	end
	character.ChildAdded:Connect(held)
	character.ChildRemoved:Connect(function(object)
		if object:IsA("Tool") then
			holding[object] = nil
			log({ t = now(), ["do"] = "unequip", name = clean(object.Name) })
		end
	end)
end
if RECORD_PLAYERS then
	if player.Character then
		watchCharacter(player.Character)
	end
	player.CharacterAdded:Connect(watchCharacter)
end

workspace.DescendantAdded:Connect(addPart)
workspace.DescendantRemoving:Connect(function(object)
	if object:IsA("BasePart") then
		forgetPart(object)
	elseif object:IsA("Light") then
		forgetLamp(object)
	elseif RECORD_EFFECTS and not object:IsA("GuiBase2d") then
		forgetEffect(object)
	elseif object:IsA("GuiBase2d") then
		forgetUi(object)
	end
end)
task.spawn(queueWorld)

local screen = view
local measuring = false
-- The window changed size, or a phone was turned.
local function changeScreen(size: Vector2)
	if measuring then
		return
	end
	measuring = true
	viewport = size
	task.spawn(function()
		local ok, whole = pcall(Screen.wholeScreen, size)
		measuring = false
		if not ok then
			trouble("screen", whole)
		elseif whole ~= screen then
			screen = whole
			log({ t = now(), ["do"] = "screen", size = { math.round(screen.X), math.round(screen.Y) } })
		end
	end)
end
playerGui:GetPropertyChangedSignal("CurrentScreenOrientation"):Connect(function()
	changeScreen(viewport)
end)

task.spawn(function()
	while RECORD_WORLD do
		guard("ground", sampleGround)
		task.wait()
	end
end)

-- The whole picture as it is now, a little per frame. Anything that changes meanwhile is in the
-- normal batches too, and those say where things ended up, so nothing is lost.
local function sendKey()
	local KEY_ROWS = 40 -- things in one line
	local KEY_SIZE = 45000 -- characters sent at once, before packing
	local KEY_WAIT = 0.4 -- seconds between those, so a phone's connection stays free
	remote:FireServer("key")
	Reshaped.again()
	local used: { [any]: boolean } = {}
	for _, tracked in world do
		if tracked.look.mesh then
			used[tracked.look.mesh] = true
		end
	end
	Shapes.forgetShapes(used)
	for _, limb in limbs do
		limb.last = "" -- the next look at each body says everything again
	end
	local lines, size, rest = {}, 0, Common.turns("key")
	local function add(out: any)
		local line = HttpService:JSONEncode(out)
		table.insert(lines, line)
		size += #line
		rest()
	end
	local function flush(all: boolean)
		if #lines > 0 and (all or size > KEY_SIZE) then
			fire(table.concat(lines, "\n") .. "\n")
			lines, size = {}, 0
			rest(true)
			task.wait(KEY_WAIT)
			rest = Common.turns("key")
		end
	end
	local list: { any } = {}
	local function spread(name: string)
		if #list % 10 == 0 then
			rest()
		end
		if #list >= KEY_ROWS then
			add({ [name] = list })
			list = {}
			flush(false)
		end
	end
	start.screen = { math.round(screen.X), math.round(screen.Y) }
	start.clock = r2(Lighting.ClockTime)
	add({ start = start, uses = allUses })
	for key in table.clone(skins) do
		table.insert(list, skinOf(key))
		spread("skins")
	end
	if #list > 0 then
		add({ skins = list })
	end
	list = {}
	for _, info in table.clone(uiSent) do
		table.insert(list, info)
		spread("ui")
	end
	if #list > 0 then
		add({ ui = list })
	end
	list = {}
	local parts = table.clone(order)
	for _, part in parts do
		if world[part] then
			table.insert(list, infoOf(world[part]))
			spread("world")
		end
	end
	for _, lamp in lamps do
		table.insert(list, lamp.info)
	end
	effectList(list)
	groundList(list)
	if hub.lit then
		table.insert(list, table.clone(hub.lit))
	end
	if #list > 0 then
		add({ world = list })
	end
	local t, extra, bends = now(), {}, {}
	for part, bend in bending do
		if bend.pose and world[part] then
			bends[tostring(world[part].id)] = bend.pose
		end
	end
	if next(bends) then
		table.insert(extra, { t = t, ["do"] = "world.bend", to = bends })
	end
	table.insert(extra, Screen.menu.line(t))
	for _, name in holding do
		table.insert(extra, { t = t, ["do"] = "equip", name = name })
	end
	add({ log = extra })
	flush(true)
	remote:FireServer("keyed")
end
task.spawn(function()
	while true do
		task.wait(KEY_EVERY)
		local ok, problem = pcall(sendKey)
		if not ok then
			trouble("key", problem)
		end
	end
end)

if RECORD_WORLD and Common.setting("RecordReshaped", true) then
	Reshaped.start(world)
end

local frames, second, sample, cameraAt, worldAt, menuSent = 0, os.clock(), 0, 0, 0, 0
local workedBefore, longest: any = 0, nil
local usual = 1 / 60 -- how long a frame takes these seconds
-- PreAnimation comes right after everything the game does for a frame it is about to show, so what is read here is what the player sees.
-- In RenderStepped, legs or a camera that the game moves could still be where they were a frame ago.
RunService.PreAnimation:Connect(function()
	-- Its own dt is never more than 0.067, however long the game hung.
	local dt = os.clock() - hub.frameAt
	hub.frameAt = os.clock()
	frames += 1
	hub.rough = dt > usual * 1.4 + 0.002
	usual += (math.min(dt, 0.1) - usual) * 0.05
	hub.slow = usual > 1 / 55 and not Common.RUSH
	hub.share = (if Common.RUSH then 0.05 elseif hub.slow then 0.0075 else 0.015) * hub.work / 0.0025
	-- Frames that are long while models are opened may be long because of it, so then those wait longer for each other.
	hub.gap = if hub.slow and hub.rough and hub.opening > 0 then math.min(hub.gap + 1, 4) else math.max(hub.gap - 0.05, 1)
	hub.workedAt, hub.allow = hub.worked, if Common.RUSH then 0.006 elseif hub.rough then hub.work * 0.4 else hub.work
	if Common.RUSH then
		hub.slice = if dt < 0.02 then 0.002 else 0.0005 -- less as soon as the game isn't smooth
	end
	if dt > 0.1 then
		-- own: how much of it was this recorder's work. The longest is said again now and then, as only the end of a session is kept.
		local froze = { t = now(), ["do"] = "freeze", ms = math.round(dt * 1000), own = math.round((hub.worked - workedBefore) * 1000) }
		log(froze)
		if dt > 0.5 and froze.t > 10 and not (longest and longest.ms > froze.ms) then
			longest = { at = r1(froze.t), ms = froze.ms, own = froze.own, opening = hub.opening }
		end
	end
	if hub.timing then -- the recorder's work in one frame, all jobs together
		local ms = (hub.worked - workedBefore) * 1000
		spent("frame", ms / 1000)
		hub.worked -= ms / 1000
		hub.cost -= ms / 1000
		for _, most in { 2, 4, 8 } do
			if ms > most then
				spent("over" .. most, 0)
			end
		end
	end
	workedBefore = hub.worked
	guard("world", scanWorld)
	if RECORD_EFFECTS then
		guard("effects", sampleEffects)
	end
	local clock = os.clock()
	-- Bodies are also looked at whenever other things are, and everything once more before it is sent: then what hangs on a body
	-- fits it, and a recording that stops ends with everything at the same moment.
	local leaving = clock - second >= 1
	local others = due("moving", WORLD_EVERY, leaving)
	if leaving or clock - cameraAt >= 1 / 30 then
		cameraAt = clock
		guard("camera", sampleCamera)
	end
	if due("ui", SAMPLE) then
		guard("ui", lookAtUi)
	end
	if clock - sample >= SAMPLE then
		sample = clock
		guard("signs", sampleSigns)
		if RECORD_INPUT then
			guard("cursor", sampleCursor)
			guard("presses", samplePresses)
			guard("mouse", sampleMouse)
		end
		local current = workspace.CurrentCamera
		if current and current.ViewportSize ~= viewport then
			changeScreen(current.ViewportSize)
		end
	end
	guard("uiRead", readUi, nil, "ui")
	if RECORD_PLAYERS and due("bodies", BODY_EVERY, others) then
		guard("bodies", sampleBodies)
	end
	if others then
		worldAt = clock
		guard("moving", sampleMoving)
	elseif told.left > 0 and clock - worldAt < 0.1 then
		guard("moving", sampleMoving, true)
	end
	if RECORD_PLAYERS and due("bends", WORLD_EVERY, others) then
		guard("bends", sampleBends)
	end
	if RECORD_LIGHTING and due("lighting", WORLD_EVERY) then
		guard("lamps", sampleLamps, nil, "lighting")
		guard("lighting", sampleLighting)
	end
	if leaving then
		table.insert(hub.batch.stats, {
			now(),
			math.round(frames / (clock - second)),
			math.round(Stats:GetTotalMemoryUsageMb()),
			r2(hub.cost * 1000 / math.max(frames, 1)),
			hub.sentBytes,
		})
		if now() > 5 then -- joining always stutters
			allFrames += frames
			allSeconds += clock - second
			facts.avgFps, facts.lowFps = r1(allFrames / allSeconds), math.min(facts.lowFps, math.round(frames / (clock - second)))
			facts.memoryMb = math.max(facts.memoryMb, math.round(Stats:GetTotalMemoryUsageMb()))
			if clock - lastFacts >= 5 then
				lastFacts = clock
				hub.batch.facts = table.clone(facts)
				if longest then
					log({ t = now(), ["do"] = "freeze.longest", at = longest.at, ms = longest.ms, own = longest.own, opening = longest.opening })
				end
				if hub.timing then
					log({ t = now(), ["do"] = "timing", jobs = hub.timing })
					hub.timing = {}
				end
			end
		end
		hub.sentBytes = 0
		frames, second, hub.cost = 0, clock, 0
		task.spawn(send)
	elseif Screen.menu.open and clock - menuSent >= 0.2 then
		-- Someone in the menu may be about to leave, and what wasn't sent by then is lost.
		menuSent = clock
		task.spawn(send)
	end
end)
