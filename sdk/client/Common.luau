--!strict
-- What every part of the recorder uses: the settings, the clock, the batch that is being filled, and how names are kept out.
local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local EncodingService = game:GetService("EncodingService")

local root = script.Parent.Parent
local remote = root:WaitForChild("Send") :: RemoteEvent
local gameEvent = root:WaitForChild("GameEvent") :: BindableEvent
local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local Start = require(script.Parent.Start)
local told = Start.told()
local facts = Start.facts

-- What to record. Each can be changed without touching this file, by an attribute with the same name on the
-- Rohog folder. Rohog can also switch a part off or make it lighter for a while, but never turns on what the game's maker turned off.
local function setting(name: string, usual: any): any
	local value = root:GetAttribute(name)
	return if value == nil then usual else value
end
local parts = if type(told.record) == "table" then told.record else {}
local function wanted(name: string, part: string): boolean
	return setting(name, true) and parts[part] ~= false
end
local function atMost(name: string, key: string, usual: number): number
	local own, most = setting(name, usual), tonumber(told[key]) or usual
	return if most < usual then math.min(own, most) else own
end
local RECORD_WORLD = wanted("RecordWorld", "world") -- parts, models, ground
local RECORD_LIGHTING = wanted("RecordLighting", "lighting") -- sun, sky, fog, effects and lamps
local RECORD_EFFECTS = wanted("RecordEffects", "effects") -- beams, trails, outlines and particles
local RECORD_SIGNS = wanted("RecordSigns", "signs") -- screens fixed to parts
local RECORD_UI = wanted("RecordUi", "ui") -- the player's screen, and labels that float over things
local RECORD_INPUT = wanted("RecordInput", "input") -- taps, keys and cursor
local RECORD_ERRORS = wanted("RecordErrors", "errors") -- what went wrong in the game's own scripts on this device
local RECORD_PLAYERS = wanted("RecordPlayers", "players") -- players, characters and anything with bones
local WORLD_EVERY = 1 / atMost("WorldRate", "worldRate", 3) -- seconds between looks at what moves
local BODY_EVERY = 1 / atMost("PlayerRate", "playerRate", 10) -- the same for how players' bodies move

local SAMPLE = 0.1 -- seconds between UI and cursor samples
local WORLD_LIMIT = atMost("WorldLimit", "worldLimit", 12000) -- most parts to save
local MOVING_LIMIT = 100 -- most parts whose movement is noted in one frame
local MESH_POINTS = 40000 -- largest code-built mesh to copy
local SLICE = 24000 -- bytes per message when a shape is sent
-- In Studio the maker of a game plays it for the first time and wants to see all of it at once, and nothing is sent over a phone's
-- connection. So models are read and sent as fast as the frames allow.
local RUSH = game:GetService("RunService"):IsStudio()
local SLICE_WAIT = if RUSH then 0 else 0.4 -- seconds between those messages, so a phone's connection stays free
local UI_BUDGET = 0.0015 -- seconds a frame for reading UI that changed
-- A part tells when the game changes it. These rounds, a few parts each frame, catch what doesn't tell: what physics moves
-- (loose), and now and then everything else.
local PER_FRAME = { loose = 50, places = 40, looks = 20, unseen = 25 }
local BODY_RANGE = 300 -- studs from the camera in which bodies are followed
local BEND_LIMIT = 40 -- most bending models followed at once
local BEND_RANGE = 150
local SIGN_RANGE = 300 -- how near a sign must be to be saved, in studs
local SCAN_HOME: Instance? = workspace.CurrentCamera -- where hidden copies are measured
local SAVE_TIME = 0.0015 -- seconds per frame spent saving new parts

local KEY_EVERY = 60 -- seconds between full pictures. The game server keeps the last one that covers a whole replay.

local started = os.clock()

type Batch = { ui: { any }, world: { any }, skins: { any }, uses: { any }, log: { any }, stats: { any }, camera: { any }, facts: any? }
local function newBatch(): Batch
	return { ui = {}, world = {}, skins = {}, uses = {}, log = {}, stats = {}, camera = {} }
end
-- What more than one part of the recorder changes. rank is how much the thing being read matters (see want), frameAt when the
-- frame being recorded began, cost the seconds this recorder took and sentBytes what the connection carried in the last second.
-- worked is like cost but never set back, and opening is how many models Roblox is opening for us right now.
local hub = {
	slice = 0.0015, -- seconds a frame for reading models
	batch = newBatch(), wanted = {} :: { string }, wantedRanks = {} :: { number }, rank = 1, frameAt = os.clock(), cost = 0, worked = 0, opening = 0, sentBytes = 0,
	workedAt = 0, allow = 0.0025, rough = false, -- see room
	slow = false, -- the device can't keep up with the game at the moment, as most phones right after joining
	modelGap = math.clamp(tonumber(told.modelGap) or 1, 1, 30), -- frames from one opened model to the next while the device is slow
	work = math.clamp(tonumber(told.work) or 2.5, 0.5, 2.5) / 1000, -- seconds a frame for work that can wait. Both are set by Rohog
	share = 0.015, -- how much of the time each kind of look may take, see due in the main script. Less while the game struggles
	gap = 1, -- see modelGap: what it is at the moment
	menuOpen = false, -- Roblox's own menu, where players leave
	changed = function(_object: Instance) end, -- see markUi
	describeView = nil :: ((any) -> any)?, lit = nil :: any,
	timing = if root:GetAttribute("Timing") then {} else nil :: { [string]: { number } }?, -- see spent
}

local function now(): number
	return math.floor((os.clock() - started) * 100 + 0.5) / 100
end
-- The camera and bodies must stay in step to look steady, so their times are finer.
local function exactly(): number
	return math.floor((hub.frameAt - started) * 1000 + 0.5) / 1000
end

local function r1(v: number): number
	return math.floor(v * 10 + 0.5) / 10
end
local function r2(v: number): number
	return math.floor(v * 100 + 0.5) / 100
end
local function r3(v: number): number
	return math.floor(v * 1000 + 0.5) / 1000
end
local function hex(c: Color3): string
	return "#" .. c:ToHex()
end

local function place(cframe: CFrame): { number }
	local axis, angle = cframe:ToAxisAngle()
	local s = math.sin(angle / 2)
	local p = cframe.Position
	return {
		r2(p.X), r2(p.Y), r2(p.Z),
		r3(axis.X * s), r3(axis.Y * s), r3(axis.Z * s), r3(math.cos(angle / 2)),
	}
end

-- "rbxthumb" addresses can hold a player's user ID, so only the ones that name an asset are kept.
local function isPerson(uri: string): boolean
	local text = string.lower(uri)
	return string.find(text, "avatar", 1, true) ~= nil
		or string.find(text, "headshot", 1, true) ~= nil
		or string.find(text, "userid", 1, true) ~= nil
end
local function assetId(uri: string): any
	if uri == "" then
		return nil
	end
	if string.sub(uri, 1, 8) == "rbxthumb" and not string.find(uri, "type=Asset&", 1, true) or isPerson(uri) then
		return "other"
	end
	local id = string.match(uri, "^rbxassetid://(%d+)") or string.match(uri, "[?&]id=(%d+)")
		or string.match(uri, "^rbxasset://(textures/[%w_/]+)") -- one that comes with Roblox: the page draws its own
	return if id then id else "other"
end

-- Pictures are read by the server script, once each. "i" marks a picture in the list of things to read.
-- Each has a rank: 0 for what this player holds or wears, 1 for the screen, then by how small it looks from the camera.
local function want(key: string, rank: number?)
	table.insert(hub.wanted, key)
	table.insert(hub.wantedRanks, rank or hub.rank)
end
local function ask() -- the server for what is wanted
	if #hub.wanted > 0 then
		remote:FireServer("ask", hub.wanted, hub.wantedRanks)
		hub.wanted, hub.wantedRanks = {}, {}
	end
end
local pictureSeen: { [string]: number } = {}
local function pictureId(uri: string): any
	local id = assetId(uri)
	if tonumber(id) and hub.rank < (pictureSeen[id] or math.huge) / 4 then -- again when it matters much more now
		pictureSeen[id] = hub.rank
		want("i" .. id)
	end
	return id
end

local function log(entry: any)
	table.insert(hub.batch.log, entry)
end

local nextId = 0
local function newId(): number
	nextId += 1
	return nextId
end

-- Where rich text changes color: { letter number, "#color", ... }, with "" for back to the label's own color.
local function inksOf(text: string): { any }?
	local inks: { any } = {}
	local open: { string } = {}
	local letters, at = 0, 1
	while at <= #text do
		local from, to, tag = string.find(text, "^<([^>]*)>", at)
		if from and to and tag then
			if string.find(tag, "^font") then
				local ink = string.match(tag, "color%s*=%s*[\"'](#%x%x%x%x%x%x)")
				local r, g, b = string.match(tag, "color%s*=%s*[\"']rgb%((%d+),%s*(%d+),%s*(%d+)%)")
				if r and g and b then
					ink = hex(Color3.fromRGB(tonumber(r) :: number, tonumber(g) :: number, tonumber(b) :: number))
				end
				table.insert(open, ink or open[#open] or "")
				table.insert(inks, letters)
				table.insert(inks, open[#open])
			elseif tag == "/font" then
				table.remove(open)
				table.insert(inks, letters)
				table.insert(inks, open[#open] or "")
			elseif string.find(tag, "^br") then
				letters += 1
			end
			at = to + 1
		else
			local _, last = string.find(text, "^&%a+;", at)
			if not last then
				_, last = string.find(text, "^[%z\1-\127\194-\244][\128-\191]*", at)
			end
			letters += 1
			at = (last or at) + 1
		end
	end
	return if #inks > 0 then inks else nil
end
-- The other looks of rich text, the same way: { letter number, "b i u s z28 w700 k#000000:2", ... }, with "" for none.
local function stylesOf(text: string): { any }?
	local LOOKS: { [string]: string } = { b = "b", i = "i", u = "u", s = "s" }
	local styles: { any } = {}
	local open: { { tag: string, look: string } } = {}
	local letters, at = 0, 1
	local function mark()
		local words = {}
		for _, one in open do
			if one.look ~= "" then
				table.insert(words, one.look)
			end
		end
		table.insert(styles, letters)
		table.insert(styles, table.concat(words, " "))
	end
	while at <= #text do
		local from, to, tag = string.find(text, "^<([^>]*)>", at)
		if from and to and tag then
			local name = string.match(tag, "^/?(%a+)") or ""
			if string.sub(tag, 1, 1) == "/" then
				for i = #open, 1, -1 do
					if open[i].tag == name then
						local look = table.remove(open, i)
						if look and look.look ~= "" then
							mark()
						end
						break
					end
				end
			elseif name == "br" then
				letters += 1
			else
				local look = LOOKS[name] or ""
				if name == "font" then
					local size = string.match(tag, "size%s*=%s*[\"'](%d+)")
					local weight = string.match(tag, "weight%s*=%s*[\"'](%d+)")
					look = (if size then "z" .. size else "") .. (if weight then " w" .. weight else "")
				elseif name == "stroke" then
					local color = string.match(tag, "color%s*=%s*[\"'](#%x%x%x%x%x%x)")
					look = "k" .. (color or "#000000") .. ":" .. (string.match(tag, "thickness%s*=%s*[\"']([%d%.]+)") or "1")
				end
				table.insert(open, { tag = name, look = look })
				if look ~= "" then
					mark()
				end
			end
			at = to + 1
		else
			local _, last = string.find(text, "^&%a+;", at)
			if not last then
				_, last = string.find(text, "^[%z\1-\127\194-\244][\128-\191]*", at)
			end
			letters += 1
			at = (last or at) + 1
		end
	end
	return if #styles > 0 then styles else nil
end

-- Recordings never say who played. Names and user IDs on screen become "You" or "Player 2".
local people: { { names: { string }, label: string } } = {}
local numbered = 1 -- people who got a number so far, the recorded player included
local strangers: { [string]: string } = {} -- names on leaderboards of people who aren't in the server, and what they are called instead
local function meet(other: Player)
	local names = { string.lower(other.DisplayName), string.lower(other.Name) }
	if #names[1] < #names[2] then
		names[1], names[2] = names[2], names[1] -- the longest first, because one can be a piece of the other
	end
	if other.UserId > 9999 then
		table.insert(names, tostring(other.UserId))
	end
	local label: string? = if other == player then "You" else strangers[names[2]] or strangers[names[1]]
	if not label then
		numbered += 1
		label = "Player " .. numbered
	end
	table.insert(people, { names = names, label = label :: string })
end
meet(player)
for _, other in Players:GetPlayers() do
	if other ~= player then
		meet(other)
	end
end
Players.PlayerAdded:Connect(meet)

local HIDDEN = "•••"
-- how: nothing for most text. "exact" hides everyone who is or was in the server, but nothing that merely looks like a username.
-- "board" does the same, for whole words only: hideNames looks at what is left.
local function clean(text: string, how: string?): string
	local joined = if how == "exact" then "%w" else "[%w_]" -- code often makes keys such as "save_" .. player.Name
	for _, person in people do
		for _, name in person.names do
			if #name >= 3 then
				local low = string.lower(text)
				local from, to = string.find(low, name, 1, true)
				while from and to do
					local next = to + 1
					-- Whole words only, so a player called "Ann" doesn't change "Cannon".
					if not string.find(string.sub(low, from - 1, from - 1), joined) or from == 1 then
						if not string.find(string.sub(low, to + 1, to + 1), joined) then
							text = string.sub(text, 1, from - 1) .. person.label .. string.sub(text, to + 1)
							low = string.lower(text)
							next = from + #person.label
						end
					end
					from, to = string.find(low, name, next, true)
				end
			end
		end
	end
	-- "@someone", "some_one" and "someone1234" look like usernames, whoever they belong to.
	if not how then
		text = string.gsub(text, "@[%w_]+", HIDDEN)
		text = string.gsub(text, "[%w_]+", function(word: string): string?
			local shaped = string.find(word, "^%w+_%w+$") or string.find(word, "^%a%a%a%w*%d%d%d+$")
			return if #word <= 20 and shaped then HIDDEN else nil
		end)
	end
	return if #text > 400 then string.sub(text, 1, utf8.offset(text, 0, 400) - 1) else text
end

-- Leaderboards also name people who aren't in the server, and nothing says which words are names. So on a leaderboard every word
-- counts as one, apart from numbers, symbols and the words below. Whoever it is becomes "Player 7", the same everywhere.
local function set(words: string): { [string]: boolean }
	local all = {}
	for word in string.gmatch(words, "%S+") do
		all[word] = true
	end
	return all
end
local HEADERS = set("name names player players user users username you loading empty none nobody anonymous unknown n/a")
local WORDS = set([[a add ago all alltime and are at back best biggest board boards bonus by cash claim close coin coins combo crystals current
	daily damage day days deaths distance donated donations donators donors earned experience fastest feet first friend friends game games gems
	gift global gold here high highest highscore highscores hour hours in invite is join kd kill kills km last leader leaderboard leaderboards
	leaders left level levels local longest lvl m match max meters mi miles min minute minutes money month monthly more most mph my next no of
	on online page place played playtime points pos position power prev previous prize pts rank ranking rankings ranks rebirth rebirths record
	records refresh reset resets reward rewards robux round rounds score scoreboard scores sec second seconds server session size speed stage
	stages stars stat stats streak strength studs team teams the this time times to today top total trade trophies trophy up updates updating
	value view vs wave waves week weekly weight win winner winners wins won world worth xp year yesterday your]])
local UNITS = set("k m b t q qa qi qd qn sx sp o oc n no d dc ud dd td st nd rd th s h w y x ms mb sec secs min mins hr hrs km cm ft mi mph pm am pts xp")
-- Labels that only hold somebody's name, by what the game calls them. There only HEADERS aren't names.
local NAME_LABELS = set("name who user player username displayname playername nametag namelabel nametext playerlabel playertext usernamelabel usertext plrname")
local function holdsName(object: Instance): boolean
	for _, one in { object, object.Parent :: any } do
		if one and NAME_LABELS[(string.gsub(string.lower(one.Name), "[^%a]", ""))] then
			return true
		end
	end
	return false
end

local function wordKind(word: string, sure: boolean): string -- "name", "number" or "word"
	local core = string.gsub(word, "\240[\128-\191][\128-\191][\128-\191]", "") -- emoji
	core = string.gsub(core, "\226[\128-\191][\128-\191]", "") -- dashes, stars, arrows
	core = string.gsub(core, "\239\184[\128-\191]", "")
	core = string.lower(string.match(core, "^[^%w\128-\255]*(.-)[^%w\128-\255]*$") or "")
	if core == "" then
		return "word"
	elseif HEADERS[core] or not sure and WORDS[core] then
		return "word"
	elseif string.find(core, "^x?%d") and not string.find(core, "[\128-\255]") then
		for unit in string.gmatch(string.gsub(core, "^x", ""), "%a+") do
			if not UNITS[unit] then
				return "name"
			end
		end
		return "number"
	end
	return "name"
end

local function stranger(name: string): string
	local key = string.lower((string.gsub(name, "@", "")))
	if not strangers[key] then
		numbered += 1
		strangers[key] = "Player " .. numbered
	end
	return strangers[key]
end

local function hideNames(text: string, sure: boolean): string
	if sure and string.find(text, "^%s*%d%d%d+%s*$") then
		return stranger(string.match(text, "%d+") or "") -- somebody whose name is a number
	elseif not string.find(text, "[%a\128-\255]") then
		return text
	end
	local out, at = {}, 1
	local first: any, last = nil, 0
	local function close() -- one name can be a few words
		if not first then
			return
		end
		local start = first :: number
		local before, name, behind = string.match(string.sub(text, start, last), "^([^%w\128-\255@]*)(.-)([:;,|%-]*)$")
		table.insert(out, string.sub(text, at, start - 1) .. (before or "") .. stranger(name or "") .. (behind or ""))
		at, first = last + 1, nil
	end
	local ended = 0
	for from: any, word: any, to: any in string.gmatch(text, "()(%S+)()") do
		if string.find(string.sub(text, ended + 1, from - 1), "\n", 1, true) then
			close()
		end
		ended = to - 1
		local kind = wordKind(word, sure)
		if kind == "number" then
			close()
		elseif kind == "name" then
			first, last = first or from, to - 1
		end
	end
	close()
	return table.concat(out) .. string.sub(text, at)
end

-- Chat and name tags are hidden, apart from numbers. Set the attribute RohogPrivate on anything else
-- to hide. A leaderboard is known by what the game calls it, or by its rows: a few of the same thing, each with a picture of a
-- player in it. Something with only one such picture is a card. The pictures are never saved, because their address holds a user ID.
local PRIVATE = { "chat", "message", "username", "displayname", "playername", "nametag" }
local BOARD = { "leaderboard", "scoreboard", "playerlist", "highscore", "hiscore", "ranking", "topplayer", "toplist", "alltime" }
local rows: { [Instance]: string } = {} -- "list" or "card"
local function isRow(row: any, picture: any): boolean
	for _, other in if row.Parent then row.Parent:GetChildren() else {} do
		if other ~= row and other.ClassName == row.ClassName then
			local twin = other:FindFirstChild(picture.Name, true)
			if twin and twin.ClassName == picture.ClassName then
				return true
			end
		end
	end
	return false
end
local FACES = set("photo avatar avatarimage headshot playerimage playericon playerphoto playerpicture playerthumbnail profilepicture profileimage pfp userimage usericon userthumbnail")
local function noticePerson(object: any)
	if not (object:IsA("ImageLabel") or object:IsA("ImageButton")) then
		return
	elseif not isPerson(object.Image) then
		-- The picture often comes a moment after the text.
		local name = string.gsub(string.lower(object.Name), "[^%a]", "")
		if object.Image ~= "" or not FACES[name] then
			return
		end
	end
	local found: { any } = {}
	local list = 0
	local row = object.Parent
	for level = 1, 3 do
		if not row or not row:IsA("GuiObject") or #row:GetDescendants() > 40 then
			break
		end
		found[level] = row
		if list == 0 and isRow(row, object) then
			list = level
		end
		row = row.Parent
	end
	for level, one in found do
		local kind = if level <= list then "list" else "card"
		if rows[one] ~= kind and rows[one] ~= "list" then
			rows[one] = kind
			for _, inside in one:GetDescendants() do
				if inside:IsA("TextLabel") or inside:IsA("TextButton") then
					hub.changed(inside) -- it may have been read before the picture came
				end
			end
		end
	end
end
local kinds: { [Instance]: string } = {}
local function kindOf(object: Instance): string -- "hide", "board", "card" or "plain"
	if not kinds[object] then
		local kind = "plain"
		local current: Instance? = object
		while current and current ~= playerGui and current ~= workspace do
			if current:GetAttribute("RohogPrivate") then
				kind = "hide"
				break
			end
			local name = string.gsub(string.lower(current.Name), "[^%a]", "")
			for _, word in BOARD do
				if string.find(name, word, 1, true) then
					kind = "board"
				end
			end
			for _, word in PRIVATE do
				if kind == "plain" and string.find(name, word, 1, true) then
					kind = "maybe" -- unless it turns out to be part of a leaderboard
				end
			end
			current = current.Parent
		end
		kinds[object] = kind
	end
	if kinds[object] == "hide" or kinds[object] == "board" then
		return kinds[object]
	end
	local row = object.Parent
	for _ = 1, 3 do
		if not row then
			break
		elseif rows[row] then
			return if rows[row] == "list" then "board" else "card"
		end
		row = row.Parent
	end
	return if kinds[object] == "maybe" then "hide" else "plain"
end
local function hidePeople(text: string): string
	return (string.gsub(text, "%S+", function(word: string): string?
		return if string.find(word, "^[%+%-#$x/%(]*%d[%d%.,:/]*%a?%a?[%)%.]?$") or not string.find(word, "[%w\128-\255]")
			then nil
			else HIDDEN
	end))
end

-- What goes wrong in here is noted and counted, and never stops the game.
local problems = 0
local function trouble(where: string, problem: any)
	facts.recorderErrors += 1
	if problems < 20 then
		problems += 1
		log({ t = now(), ["do"] = "recorder.error", where = where, message = clean(string.sub(tostring(problem), 1, 200)) })
	end
end

-- For tests: how often each job ran, its milliseconds in all, and its longest.
local function spent(name: string, took: number)
	hub.cost += took
	hub.worked += took
	if hub.timing then
		local sum = hub.timing[name] or { 0, 0, 0 }
		hub.timing[name] = { sum[1] + 1, sum[2] + took * 1000, math.max(sum[3], took * 1000) }
	end
end

-- Work that can wait shares one allowance a frame, so that jobs which are each short don't pile up in the same frame, as they
-- would right after joining. When the game itself just had a long frame (hub.rough) there is less. Everyone always gets a little.
local function room(most: number): number
	return math.clamp(hub.allow - (hub.worked - hub.workedAt), 0.0002, most)
end
-- The next frame with room for more, a few frames from now at the latest.
local function breather()
	for _ = 1, if RUSH then 1 else 6 do
		task.wait()
		if not hub.rough and hub.worked - hub.workedAt < hub.allow then
			return
		end
	end
end

-- For a job that takes longer than one frame has room for. It calls this between its steps, and once its time in this frame is used
-- up, the rest waits for the next frame with room.
local function turns(name: string): (over: boolean?) -> ()
	local began, most = os.clock(), room(hub.slice)
	return function(over: boolean?)
		local took = os.clock() - began
		if over then
			spent(name, took)
		elseif took > most then
			spent(name, took)
			breather()
			began, most = os.clock(), room(hub.slice)
		end
	end
end
-- A call to Roblox can't be stopped halfway, so long lists are handled this many at a time.
local HANDFUL = 1500
local function handfuls(list: { any }, rest: () -> (), action: (some: { any }) -> ())
	for first = 1, #list, HANDFUL do
		action(if #list <= HANDFUL then list else table.move(list, first, math.min(first + HANDFUL - 1, #list), 1, {}))
		rest()
	end
end
-- The same text as JSONEncode gives, for a table whose long lists would take too long in one go.
local function encodeSlowly(out: { [string]: any }, rest: () -> ()): string
	local said = {}
	for key, value in out do
		if type(value) == "table" and #value > HANDFUL then
			local pieces = {}
			handfuls(value, rest, function(some)
				table.insert(pieces, string.sub(HttpService:JSONEncode(some), 2, -2))
			end)
			table.insert(said, HttpService:JSONEncode(key) .. ":[" .. table.concat(pieces, ",") .. "]")
		else
			table.insert(said, HttpService:JSONEncode(key) .. ":" .. HttpService:JSONEncode(value))
			rest()
		end
	end
	return "{" .. table.concat(said, ",") .. "}"
end

-- What goes wrong in the game's own scripts on this device: when, in which script, on which line, and what it said.
-- The same line failing again within one batch (about a second) only raises count, so a script that fails every frame
-- stays one short row a second and the replay still shows how long it went on. facts.errors counts every one.
local ERROR_PLACES = 10 -- most different failing lines in one batch
local ERROR_NEW = 20 -- most lines that never failed before at once. One more every batch.
local ERROR_TEXT = 200 -- longest message, in characters
local ownPath = root:GetFullName() .. "."
local failed: { [string]: any } = {}
local failedIn: any, failedPlaces = nil, 0
local failedBefore: { [string]: boolean } = {}
local newAllowed = ERROR_NEW

local function shorten(text: string, most: number): string
	local stop = if #text > most then utf8.offset(text, most + 1) else nil
	return if stop then string.sub(text, 1, stop - 1) .. "…" else text
end

local function noteError(message: string, trace: string, source: any)
	if string.sub(trace, 1, #ownPath) == ownPath or string.sub(message, 1, #ownPath) == ownPath or (source and source:IsDescendantOf(root)) then
		return -- Rohog's own are counted in trouble
	end
	facts.errors += 1
	if not RECORD_ERRORS then
		return
	end
	if failedIn ~= hub.batch then
		failed, failedIn, failedPlaces = {}, hub.batch, 0
		newAllowed = math.min(ERROR_NEW, newAllowed + 1)
	end
	local place = if trace ~= "" then trace else message
	local known = failed[place]
	if known then
		known.count += 1
		return
	elseif failedPlaces >= ERROR_PLACES then
		return
	elseif not failedBefore[place] then
		if newAllowed < 1 then
			return
		end
		newAllowed -= 1
		failedBefore[place] = true
	end
	failedPlaces += 1
	-- Messages usually begin with the script and line: "Workspace.Shop.ShopButton:42: attempt to index nil".
	message = string.sub(message, 1, 2000)
	local path, line, said = string.match(message, "^(.-):(%d+): (.*)$")
	if not path or not string.find(trace, path, 1, true) then
		said = message
		path, line = string.match(trace, "^([^\n]-), line (%d+)")
		if not path then
			path, line = string.match(trace, "\n([^\n]-), line (%d+)")
		end
	end
	local name = if path then string.match(path, "([^%.]+)$") else nil
	-- A script's own name can have dots in it.
	local real = if source then source.Name else nil
	if real and (not path or string.sub(path, -#real) == real) then
		name = real
	end
	-- Only names of people who are or were here are hidden: hiding what merely looks like a username would hide words such as max_health.
	local entry = {
		t = now(),
		["do"] = "error",
		script = if name then shorten(clean(name, "exact"), 60) else nil,
		line = if line then tonumber(line) else nil,
		message = shorten((string.gsub(clean(said or message, "exact"), "%s+", " ")), ERROR_TEXT),
		count = 1,
	}
	failed[place] = entry
	log(entry)
end
game:GetService("ScriptContext").Error:Connect(function(message: string, trace: string, source: Instance?)
	local before = os.clock()
	local ok, problem = pcall(noteError, message, trace, source)
	spent("error", os.clock() - before)
	if not ok then
		trouble("error", problem)
	end
end)

local function pack(text: string, quick: boolean?): buffer
	local plain = buffer.fromstring(text)
	local ok, small = pcall(function()
		return EncodingService:CompressBuffer(plain, Enum.CompressionAlgorithm.Zstd, if quick then 1 else 3)
	end)
	return if ok then small else plain
end

return {
	ask = ask, hub = hub, remote = remote, gameEvent = gameEvent, player = player, playerGui = playerGui,
	setting = setting, RECORD_WORLD = RECORD_WORLD, RECORD_LIGHTING = RECORD_LIGHTING, RECORD_EFFECTS = RECORD_EFFECTS, RECORD_SIGNS = RECORD_SIGNS, RECORD_UI = RECORD_UI,
	RECORD_INPUT = RECORD_INPUT, RECORD_PLAYERS = RECORD_PLAYERS, RECORD_ERRORS = RECORD_ERRORS, WORLD_EVERY = WORLD_EVERY, BODY_EVERY = BODY_EVERY, SAMPLE = SAMPLE, WORLD_LIMIT = WORLD_LIMIT,
	MOVING_LIMIT = MOVING_LIMIT, MESH_POINTS = MESH_POINTS, SLICE = SLICE, SLICE_WAIT = SLICE_WAIT, RUSH = RUSH, UI_BUDGET = UI_BUDGET, PER_FRAME = PER_FRAME,
	BODY_RANGE = BODY_RANGE, BEND_LIMIT = BEND_LIMIT, BEND_RANGE = BEND_RANGE, SIGN_RANGE = SIGN_RANGE, SCAN_HOME = SCAN_HOME, SAVE_TIME = SAVE_TIME,
	facts = facts, KEY_EVERY = KEY_EVERY, started = started, now = now, exactly = exactly, r1 = r1,
	r2 = r2, r3 = r3, hex = hex, inksOf = inksOf, stylesOf = stylesOf, assetId = assetId,
	want = want, pictureId = pictureId, newBatch = newBatch, log = log, trouble = trouble, newId = newId,
	clean = clean, hideNames = hideNames, holdsName = holdsName, rows = rows, noticePerson = noticePerson, kinds = kinds, kindOf = kindOf, hidePeople = hidePeople,
	place = place, pack = pack, spent = spent, room = room, breather = breather, turns = turns, handfuls = handfuls, encodeSlowly = encodeSlowly,
}
