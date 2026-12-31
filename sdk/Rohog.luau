--!strict
-- Optional. From a LocalScript: require(workspace.Rohog.Api).event("buy_failed", { item = "Kite" })
local Rohog = {}

function Rohog.event(name: string, data: { [string]: any }?)
	(script.Parent :: any).GameEvent:Fire(name, data)
end

return Rohog
