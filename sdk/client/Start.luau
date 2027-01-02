--!strict
-- The first thing that runs on a player's device. It tells the game's server that Rohog is here, and hears whether this player is
-- recorded. Someone who isn't only has a few numbers measured here, and none of the other modules is ever loaded.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local ScriptContext = game:GetService("ScriptContext")
local Stats = game:GetService("Stats")
local TeleportService = game:GetService("TeleportService")
local UserInputService = game:GetService("UserInputService")

local root = script.Parent.Parent
local remote = root:WaitForChild("Send") :: RemoteEvent

local TELL_EVERY = 10 -- seconds between two times these numbers go to the game's server
local SETTLED = 5 -- seconds that don't count, because joining always stutters

-- Numbers about the whole session, while a recording only covers its end.
local facts = { avgFps = 60, lowFps = 1000, memoryMb = 0, errors = 0, recorderErrors = 0 }

-- A tablet can have a keyboard, and a laptop a touch screen. Roblox says which of them the player is meant to use.
local function device(): string
	local touch = UserInputService.TouchEnabled
	if touch and UserInputService.KeyboardEnabled then
		local ok, preferred = pcall(function()
			return (UserInputService :: any).PreferredInput
		end)
		touch = if ok then preferred == Enum.PreferredInput.Touch else not UserInputService.MouseEnabled
	end
	return if touch then "touch" else "desktop"
end

-- What the game's server was told by Rohog, for someone who is recorded.
local told: any = {}

local function count()
	local ownPath = root:GetFullName() .. "."
	local frames, seconds, since, second = 0, 0, os.clock(), 0
	local began = since
	ScriptContext.Error:Connect(function(message: string, trace: string, source: Instance?)
		if string.sub(trace, 1, #ownPath) ~= ownPath and string.sub(message, 1, #ownPath) ~= ownPath and not (source and source:IsDescendantOf(root)) then
			facts.errors += 1
		end
	end)
	RunService.PreAnimation:Connect(function()
		second += 1
	end)
	local toldAt = began
	while true do
		task.wait(1)
		local clock = os.clock()
		if clock - began > SETTLED then
			frames += second
			seconds += clock - since
			facts.avgFps = math.floor(frames / seconds * 10 + 0.5) / 10
			facts.lowFps = math.min(facts.lowFps, math.round(second / (clock - since)))
			facts.memoryMb = math.max(facts.memoryMb, math.round(Stats:GetTotalMemoryUsageMb()))
			if toldAt == began or clock - toldAt >= TELL_EVERY then
				toldAt = clock
				remote:FireServer("facts", facts, device())
			end
		end
		second, since = 0, clock
	end
end

-- Waits for the game's server, which waits for Rohog. Gives back true for someone who is recorded, and never returns for the others.
local function begin(): boolean
	local waiting: thread? = coroutine.running()
	local answer = ""
	remote.OnClientEvent:Connect(function(what: string, a: any)
		if what == "start" or what == "count" then
			told = if type(a) == "table" then a else {}
			answer = what
			local thread = waiting
			if thread then
				waiting = nil
				task.spawn(thread)
			end
		elseif what == "stop" then
			-- Rohog was switched off for this game. With its script gone, nothing of it runs on this device any more.
			script.Parent:Destroy()
		end
	end)
	-- Someone who is moved to another server of the game isn't leaving it. Most of this only the device is told.
	local player = Players.LocalPlayer
	player.OnTeleport:Connect(function(state: Enum.TeleportState)
		remote:FireServer("teleport", state)
	end)
	TeleportService.TeleportInitFailed:Connect(function(who: Instance)
		if who == player then
			remote:FireServer("teleport", Enum.TeleportState.Failed)
		end
	end)
	remote:FireServer("ready", device())
	if answer == "" then
		coroutine.yield()
	end
	waiting = nil
	if answer ~= "start" then
		count()
	end
	return true
end

return {
	begin = begin, facts = facts, device = device,
	told = function(): any
		return told
	end,
}
