--!strict
-- The player's screen, labels and signs in the world, and what the player presses.
local UserInputService = game:GetService("UserInputService")
local AssetService = game:GetService("AssetService")
local EncodingService = game:GetService("EncodingService")
local GuiService = game:GetService("GuiService")

local Common = require(script.Parent.Common)
local hub, playerGui, setting, RECORD_SIGNS, RECORD_UI, UI_BUDGET, started = Common.hub, Common.playerGui, Common.setting, Common.RECORD_SIGNS, Common.RECORD_UI, Common.UI_BUDGET, Common.started
local now, r1, r2, r3, hex, inksOf, stylesOf = Common.now, Common.r1, Common.r2, Common.r3, Common.hex, Common.inksOf, Common.stylesOf
local want, pictureId, log, trouble, newId, clean, rows = Common.want, Common.pictureId, Common.log, Common.trouble, Common.newId, Common.clean, Common.rows
local noticePerson, kinds, kindOf, hidePeople, place, spent = Common.noticePerson, Common.kinds, Common.kindOf, Common.hidePeople, Common.place, Common.spent
local Shapes = require(script.Parent.Shapes)
local shapes = Shapes.shapes

local uiIds: { [Instance]: number } = {}
local uiSent: { [Instance]: any } = {}
local uiDirty: { [Instance]: boolean } = {}
local uiSpots: { [Instance]: { any } } = {} -- where each one was at the last look, while the rest of it is still being read
local uiLinks: { [Instance]: { RBXScriptConnection } } = {}
local lastFired: { id: number, at: number }? = nil

-- Signs and labels in the world. Each waits until it has a size, then is sent like other UI.
-- A billboard's pixels change with distance, so its boxes are saved as if it were 200 pixels tall. What a game gave in
-- pixels (text sizes, outlines, offsets) keeps its size however far away the billboard is. That is saved in pixels, and px says so.
type Sign = { best: number, on: number?, checked: number, px: boolean? }
local signs: { [Instance]: Sign } = {}
local signOf: { [Instance]: Instance } = {}

local function signSpot(layer: any): (BasePart?, Attachment?)
	local target = layer.Adornee or layer.Parent
	if target and target:IsA("Attachment") then
		return if target.Parent and target.Parent:IsA("BasePart") then target.Parent else nil, target
	elseif target and target:IsA("Model") then
		return target.PrimaryPart, nil
	end
	return if target and target:IsA("BasePart") then target else nil, nil
end

local function uiParent(object: Instance): Instance?
	local parent = object.Parent
	while parent and parent ~= playerGui and not parent:IsA("GuiBase2d") do
		parent = parent.Parent
	end
	return if parent ~= playerGui then parent else nil
end

local uiScales: { [Instance]: number } = {} -- kept for one look
local function scaleOf(object: Instance): number
	if object == playerGui or object == game then
		return 1
	end
	local known = uiScales[object]
	if not known then
		local ui, parent = object:FindFirstChildOfClass("UIScale"), object.Parent
		known = (if ui then ui.Scale else 1) * (if parent then scaleOf(parent) else 1)
		uiScales[object] = known
	end
	return known
end

-- 3D models shown inside UI, filled in once the world part of this script has loaded.
local views: { [Instance]: any } = {}

-- A floating sign is drawn as if it were 200 pixels tall, whatever its size on screen is right now.
local function zoomOf(layer: any): number
	local height = layer.AbsoluteSize.Y
	return if layer:IsA("BillboardGui") and height > 0 then 200 / height else 1
end

-- Text that fits its box stops growing at 100 pixels, or at what the game chose. A sign is seen from near and far, so what is
-- noted is how large its text is without that limit, and the replay sets the limit for each distance. Gives how much larger that is.
local function mostOf(gui: any): number
	local limit = gui:FindFirstChildOfClass("UITextSizeConstraint")
	return if limit then math.min(limit.MaxTextSize, 100) else 100
end
local function unlimited(gui: any): number
	local words, box = gui.TextBounds, gui.AbsoluteSize
	if not gui.TextScaled or words.X < 1 or words.Y < mostOf(gui) * 0.97 then
		return 1
	end
	local pad = gui:FindFirstChildOfClass("UIPadding")
	local wide = if pad then (pad.PaddingLeft.Scale + pad.PaddingRight.Scale) * box.X + pad.PaddingLeft.Offset + pad.PaddingRight.Offset else 0
	local tall = if pad then (pad.PaddingTop.Scale + pad.PaddingBottom.Scale) * box.Y + pad.PaddingTop.Offset + pad.PaddingBottom.Offset else 0
	return math.max(1, math.min((box.X - wide) / words.X, (box.Y - tall) / words.Y))
end

local function describeSign(layer: any): any
	local sign = signs[layer]
	local zoom = zoomOf(layer)
	local part, attachment = signSpot(layer)
	local info: any = {
		type = "sign",
		name = clean(layer.Name),
		on = sign.on,
		box = { 0, 0, r1(layer.AbsoluteSize.X * zoom), r1(layer.AbsoluteSize.Y * zoom) },
		hidden = not layer.Enabled or part == nil,
		flat = layer.ZIndexBehavior == Enum.ZIndexBehavior.Global,
		top = layer.AlwaysOnTop,
		far = if layer.MaxDistance < 1e6 then layer.MaxDistance else nil, -- without it there is no limit
	}
	if layer.LightInfluence > 0 then
		info.light = r2(layer.LightInfluence)
	end
	if layer.Brightness ~= 1 then
		info.bright = r2(layer.Brightness)
	end
	if layer:IsA("SurfaceGui") then
		info.face = layer.Face.Value
		return info
	end
	info.type = "label"
	local size, shift, world = layer.Size, layer.StudsOffset, layer.StudsOffsetWorldSpace
	if part then
		shift += layer.ExtentsOffset * part.Size / 2
		world += layer.ExtentsOffsetWorldSpace * part.Size / 2
	end
	if attachment then
		world += attachment.Position
	end
	if sign.px then
		info.px = true
	end
	if layer.ClipsDescendants then
		info.clip = true
	end
	if layer.SizeOffset ~= Vector2.zero then
		info.lean = { r2(layer.SizeOffset.X), r2(layer.SizeOffset.Y) }
	end
	info.size = { r2(size.X.Scale), size.X.Offset, r2(size.Y.Scale), size.Y.Offset }
	info.shift = { r2(shift.X), r2(shift.Y), r2(shift.Z) }
	info.spot = { r2(world.X), r2(world.Y), r2(world.Z) }
	return info
end

-- Every step of a gradient's colors, then of how solid it is.
local function inkOf(gradient: UIGradient): (string, string)
	local colors, fades = {}, {}
	for _, point in gradient.Color.Keypoints do
		table.insert(colors, r3(point.Time) .. " " .. hex(point.Value))
	end
	for _, point in gradient.Transparency.Keypoints do
		table.insert(fades, r3(point.Time) .. " " .. r2(1 - point.Value))
	end
	return table.concat(colors, " "), table.concat(fades, " ")
end

-- Beside a phone's notch and under its home bar the game still draws, but Camera.ViewportSize, places of UI and touches all leave
-- that out. A recording counts from the corner of the whole screen, as does the camera's FieldOfView. Only a ScreenGui
-- can tell where that corner is, so an empty one is there for a frame, on touch screens only.
local notch = Vector2.zero
local function corner(): Vector2 -- what to add to a place
	return GuiService:GetGuiInset() + notch
end
local function wholeScreen(viewport: Vector2): Vector2
	if not UserInputService.TouchEnabled then
		return viewport
	end
	local probe = Instance.new("ScreenGui")
	probe.Name = "RohogScreenSize"
	probe.ResetOnSpawn = false
	probe.ScreenInsets = Enum.ScreenInsets.None
	probe:SetAttribute("Rohog", true)
	probe.Parent = playerGui
	task.wait()
	local at, size = probe.AbsolutePosition, probe.AbsoluteSize
	probe:Destroy()
	if size.X < viewport.X or size.Y < viewport.Y then
		return viewport -- not laid out
	end
	local was = notch
	notch = -at - GuiService:GetGuiInset()
	if notch ~= was then
		for object in uiIds do
			if object:IsA("ScreenGui") then
				uiDirty[object] = true
			end
		end
	end
	return size
end

local drawn: any = {} -- pictures a game draws with its own code, see further down
local function describeUi(object: Instance): any
	if signs[object] then
		return describeSign(object)
	end
	if object:IsA("ScreenGui") then
		local inset = corner()
		return {
			type = "layer",
			name = clean(object.Name),
			box = {
				r1(object.AbsolutePosition.X + inset.X),
				r1(object.AbsolutePosition.Y + inset.Y),
				r1(object.AbsoluteSize.X),
				r1(object.AbsoluteSize.Y),
			},
			order = object.DisplayOrder,
			hidden = not object.Enabled,
			flat = object.ZIndexBehavior == Enum.ZIndexBehavior.Global,
		}
	end
	local gui = object :: GuiObject
	local parent = uiParent(object)
	local spot, base = uiSpots[object], if parent then uiSpots[parent] else nil
	local origin = if base then base[1] elseif parent then (parent :: any).AbsolutePosition else Vector2.zero
	if parent and parent:IsA("ScrollingFrame") then -- where it is on the paper, so scrolling changes one number and not every child
		origin -= if base then base[3] else parent.CanvasPosition
	end
	local layer = signOf[object]
	local zoom = if layer then zoomOf(layer) else 1
	local px = layer and signs[layer].px
	local at, size = ((if spot then spot[1] else gui.AbsolutePosition) - origin) * zoom, (if spot then spot[2] else gui.AbsoluteSize) * zoom
	local fill = 1 - gui.BackgroundTransparency
	local info: any = {
		type = "frame",
		-- Rows are often called after the player they are about.
		name = if rows[gui] == "list" or kindOf(gui) == "board" then gui.ClassName else clean(gui.Name),
		box = { r1(at.X), r1(at.Y), r1(size.X), r1(size.Y) },
		z = gui.ZIndex,
		hidden = not gui.Visible,
	}
	if gui.Rotation ~= 0 then
		info.turn = r1(gui.Rotation)
	end
	if gui.ClipsDescendants then
		info.clip = true
	end
	local grow = scaleOf(gui)
	local scale = grow * (if px then 1 else zoom)
	if px and parent and not parent:FindFirstChildWhichIsA("UILayout") then
		local put, big, hold = gui.Position, gui.Size, gui.AnchorPoint
		local wide, tall = big.X.Offset * grow, big.Y.Offset * grow
		local left, top = put.X.Offset * grow - hold.X * wide, put.Y.Offset * grow - hold.Y * tall
		if wide ~= 0 or tall ~= 0 or left ~= 0 or top ~= 0 then
			info.fix = { r1(left), r1(top), r1(wide), r1(tall) }
			info.box = { r1(at.X - left * zoom), r1(at.Y - top * zoom), r1(size.X - wide * zoom), r1(size.Y - tall * zoom) }
		end
	end
	if fill > 0.01 then
		info.fill = hex(gui.BackgroundColor3)
		if fill < 0.995 then
			info.fillAlpha = r2(fill)
		end
	end
	for _, child in gui:GetChildren() do
		if child:IsA("UICorner") then
			local radius = child.CornerRadius
			if px then
				info.corner = if radius.Offset ~= 0 then r1(radius.Offset * scale) else nil
				info.round = if radius.Scale ~= 0 then r2(radius.Scale) else nil
			else
				info.corner = r1(radius.Scale * math.min(size.X, size.Y) + radius.Offset * scale)
			end
		elseif child:IsA("UIStroke") and child.Enabled and child.Transparency < 0.99 then
			local onText = child.ApplyStrokeMode == Enum.ApplyStrokeMode.Contextual
				and (gui:IsA("TextLabel") or gui:IsA("TextButton"))
			local thick = child.Thickness * scale
			if onText and (gui :: any).RichText then -- Roblox leaves out the scale of what rich text sits in, only here
				local own = gui:FindFirstChildOfClass("UIScale")
				thick = child.Thickness * (if own then own.Scale else 1) * (if px then 1 else zoom)
			end
			if (child :: any).StrokeSizingMode == Enum.StrokeSizingMode.ScaledSize then
				thick = child.Thickness * (if onText then (gui :: any).TextBounds.Y * zoom * (if px then unlimited(gui) else 1) else math.min(size.X, size.Y))
				info.grows = if px then true else nil -- unlike other outlines on a billboard, it shrinks along
			end
			local line: { any } = { hex(child.Color), r1(thick), r2(1 - child.Transparency) }
			local place = if onText then "Outer" else (child :: any).BorderStrokePosition.Name
			local join = if child.LineJoinMode == Enum.LineJoinMode.Round then 0 elseif child.LineJoinMode == Enum.LineJoinMode.Bevel then 1 else 2
			if place ~= "Outer" or join > 0 then
				line[4] = if place == "Inner" then -1 elseif place == "Center" then 0 else 1
				line[5] = if join > 0 then join else nil
			end
			if onText then
				info.textStroke = line
			else
				local key = if not info.stroke then "stroke" elseif not info.stroke2 then "stroke2" else "stroke3"
				info[key] = line
				local ink = child:FindFirstChildOfClass("UIGradient")
				if ink and ink.Enabled and key == "stroke" then
					local colors, fades = inkOf(ink)
					info.strokeInk = table.concat({ tostring(r1(ink.Rotation)), colors, fades, tostring(r3(ink.Offset.X)), tostring(r3(ink.Offset.Y)) }, "|")
				end
			end
		elseif child:IsA("UIGradient") and child.Enabled then
			local points = child.Color.Keypoints
			info.gradient = { hex(points[1].Value), hex(points[#points].Value), r1(child.Rotation) }
			-- All the steps, when two colours don't tell the whole story.
			local clear = child.Transparency.Keypoints
			local faded = false
			for _, point in clear do
				faded = faded or point.Value > 0.005
			end
			if #points > 2 or faded or child.Offset ~= Vector2.zero then
				local colors, fades = inkOf(child)
				info.blend = { colors, fades, r3(child.Offset.X), r3(child.Offset.Y) }
			end
		end
	end
	if gui.BorderSizePixel > 0 and fill > 0.01 and not info.corner then
		info.border = { hex(gui.BorderColor3), gui.BorderSizePixel, if gui.BorderMode == Enum.BorderMode.Outline then 1 elseif gui.BorderMode == Enum.BorderMode.Middle then 0 else -1 }
	end
	if gui:IsA("TextLabel") or gui:IsA("TextButton") or gui:IsA("TextBox") then
		info.type = if gui:IsA("TextBox") then "input" elseif gui:IsA("TextButton") then "button" else "text"
		local text = if gui:IsA("TextBox") then string.rep("*", math.min(#gui.Text, 40)) else gui.ContentText
		local ink = gui.TextColor3
		if gui:IsA("TextBox") and gui.Text == "" then
			text, ink = gui.PlaceholderText, gui.PlaceholderColor3
		end
		if text ~= "" and gui.TextTransparency < 0.99 then
			local kind = kindOf(gui)
			local someone = kind ~= "plain" and Common.holdsName(gui)
			if kind == "board" or kind == "card" and someone then
				text = Common.hideNames(clean(text, "board"), someone)
			else
				text = clean(text)
			end
			info.text = if kind == "hide" then hidePeople(text) else text
			info.color = hex(ink)
			if kind == "board" or kind == "card" then
				info.names = true -- other players' names can be in it
			end
			info.textSize = r1(gui.TextSize * scale)
			if gui.TextTransparency > 0.01 then
				info.textAlpha = r2(1 - gui.TextTransparency)
			end
			if gui.TextScaled then
				info.fit = true
			end
			if gui.TextWrapped then
				info.wrap = true
			end
			info.weight = gui.FontFace.Weight.Value
			info.font = string.match(gui.FontFace.Family, "([%w_]+)%.json$") or string.match(gui.FontFace.Family, "%d+$")
			if gui.FontFace.Style == Enum.FontStyle.Italic then
				info.italic = true
			end
			if gui:IsA("TextLabel") and gui.RichText and info.text == gui.ContentText then
				info.inks = inksOf(gui.Text)
				info.styles = stylesOf(gui.Text)
			end
			-- How large the words came out. It settles the size of text that fits its box, and the width where the font isn't known.
			if info.text == (gui :: any).ContentText or gui:IsA("TextBox") and gui.Text == "" then
				local bounds = gui.TextBounds
				local by = if px and not gui.TextScaled then 1 else zoom
				if px and gui.TextScaled then
					by *= unlimited(gui)
					local most = mostOf(gui)
					info.most = if most ~= 100 then most else nil
				end
				info.bounds = { r1(bounds.X * by), r1(bounds.Y * by) }
			end
			local pad = gui:FindFirstChildOfClass("UIPadding")
			if pad then
				local function side(d: UDim, along: number): number
					return r1(d.Scale * along * (if px then 1 / zoom else 1) + d.Offset * scale)
				end
				info.pad = { side(pad.PaddingLeft, size.X), side(pad.PaddingTop, size.Y), side(pad.PaddingRight, size.X), side(pad.PaddingBottom, size.Y) }
			end
			if gui.LineHeight ~= 1 then
				info.lineHeight = r2(gui.LineHeight)
			end
			if gui.TextTruncate ~= Enum.TextTruncate.None then
				info.cut = true
			end
			if gui.MaxVisibleGraphemes >= 0 then
				info.letters = gui.MaxVisibleGraphemes
			end
			if gui.TextStrokeTransparency < 0.99 then
				info.edge = { hex(gui.TextStrokeColor3), r2(1 - gui.TextStrokeTransparency) }
			end
			info.align = gui.TextXAlignment.Name
			info.valign = gui.TextYAlignment.Name
		end
	elseif gui:IsA("ImageLabel") or gui:IsA("ImageButton") then
		info.type = if gui:IsA("ImageButton") then "button" else "image"
		local id = pictureId(gui.Image)
		if drawn.of and id == nil and gui.ImageContent.SourceType == Enum.ContentSourceType.Opaque then
			id = drawn.of(gui)
		end
		local live = id == nil and gui.ImageContent.SourceType ~= Enum.ContentSourceType.None -- the replay leaves it out
		if gui.ImageTransparency < 0.99 and (id ~= nil or live) then
			info.image = id or "live"
			info.imageAlpha = r2(1 - gui.ImageTransparency)
			info.tint = hex(gui.ImageColor3)
			info.mode = gui.ScaleType.Name
			if gui.ResampleMode == Enum.ResamplerMode.Pixelated then
				info.pixel = true
			end
			if gui.ImageRectSize ~= Vector2.zero then
				local offset, area = gui.ImageRectOffset, gui.ImageRectSize
				info.crop = { offset.X, offset.Y, area.X, area.Y }
			end
			if gui.ScaleType == Enum.ScaleType.Tile then
				local tile = gui.TileSize
				info.tile = { r1(tile.X.Scale * size.X + tile.X.Offset * grow * zoom), r1(tile.Y.Scale * size.Y + tile.Y.Offset * grow * zoom) }
			end
			if gui.ScaleType == Enum.ScaleType.Slice then
				local slice = gui.SliceCenter
				info.slice = { slice.Min.X, slice.Min.Y, slice.Max.X, slice.Max.Y, r2(gui.SliceScale * scale) }
			end
		end
	elseif gui:IsA("ViewportFrame") then
		info.type = "view3d"
		if hub.describeView then
			views[gui] = views[gui] or hub.describeView(gui)
			info.view = views[gui]
		end
	elseif gui:IsA("ScrollingFrame") then
		info.type = "scroll"
		local on = gui.CanvasPosition
		if on ~= Vector2.zero then
			info.scroll = { r1(on.X * zoom), r1(on.Y * zoom) }
		end
		local canvas, window, thick = gui.AbsoluteCanvasSize, gui.AbsoluteWindowSize, gui.ScrollBarThickness
		if gui.ScrollingEnabled and thick > 0 and gui.ScrollBarImageTransparency < 0.99 and (canvas.X > window.X + 0.5 or canvas.Y > window.Y + 0.5) then
			info.bar = { r1(thick * grow * zoom), r1(canvas.X * zoom), r1(canvas.Y * zoom), r1(window.X * zoom), r1(window.Y * zoom), if gui.VerticalScrollBarPosition == Enum.VerticalScrollBarPosition.Left then -1 else 1 }
			if gui.ScrollBarImageColor3 ~= Color3.new(1, 1, 1) then
				info.barInk = hex(gui.ScrollBarImageColor3)
			end
			if gui.ScrollBarImageTransparency > 0.01 then
				info.barAlpha = r2(1 - gui.ScrollBarImageTransparency)
			end
		end
	elseif gui:IsA("CanvasGroup") then
		info.type = "group"
		info.alpha = r2(1 - gui.GroupTransparency)
		if gui.GroupColor3 ~= Color3.new(1, 1, 1) then
			info.groupTint = hex(gui.GroupColor3)
		end
	end
	return info
end

local function same(a: any, b: any): boolean
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" or #a ~= #b then
		return false
	end
	for index, value in a do
		if value ~= b[index] then
			return false
		end
	end
	return true
end

-- A sign in the world changes size on screen with every step, so that isn't watched. When the game itself scales or resizes
-- something on one, all that is inside it changes too.
local function markUi(object: Instance, inside: boolean?)
	if inside then
		if signOf[object] then
			for _, child in object:GetDescendants() do
				if uiIds[child] then
					uiDirty[child] = true
				end
			end
		end
		return
	end
	local layer = signOf[object] or object
	if signs[layer] and signs[layer].best == 0 then
		return
	end
	uiDirty[object] = true
end

hub.changed = markUi

local function forgetUi(object: Instance)
	local id = uiIds[object]
	if id and uiSent[object] then
		log({ t = now(), ["do"] = "ui.remove", id = id })
	end
	for _, link in uiLinks[object] or {} do
		link:Disconnect()
	end
	uiLinks[object], uiIds[object], uiSent[object], uiDirty[object] = nil, nil, nil, nil
	signs[object], signOf[object] = nil, nil
	rows[object], kinds[object], views[object] = nil, nil, nil
end

local function watchUi(object: Instance)
	if not RECORD_UI then
		local layer = if object:IsA("LayerCollector") then object else object:FindFirstAncestorWhichIsA("LayerCollector")
		if not RECORD_SIGNS or not layer or not layer:IsA("SurfaceGui") then
			return
		end
	end
	if object:IsA("LayerCollector") or object:IsA("GuiObject") then
		local layer: Instance? = if object:IsA("LayerCollector")
			then object
			else object:FindFirstAncestorWhichIsA("LayerCollector")
		if not layer or layer:GetAttribute("Rohog") then
			return
		end
		if uiIds[object] then
			markUi(object)
			return
		end
		local inWorld = layer:IsA("BillboardGui") or layer:IsA("SurfaceGui")
		if inWorld and object == layer then
			signs[object] = { best = 0, checked = 0, px = layer:IsA("BillboardGui") and (layer.Size.X.Scale ~= 0 or layer.Size.Y.Scale ~= 0) }
		elseif inWorld then
			signOf[object] = layer
		elseif not layer:IsA("ScreenGui") then
			return
		end
		uiIds[object] = newId()
		noticePerson(object)
		local links = {
			object.Changed:Connect(function(property: string)
				if property == "Image" then
					noticePerson(object)
				elseif property == "CurrentCamera" then
					views[object] = nil
				end
				if not inWorld or string.sub(property, 1, 8) ~= "Absolute" and property ~= "CurrentDistance" and property ~= "TextBounds" and property ~= "TextFits" then
					markUi(object)
					if inWorld and property == "Size" then
						markUi(object, true)
					end
				end
			end),
		}
		if object:IsA("GuiButton") then
			table.insert(
				links,
				object.Activated:Connect(function()
					lastFired = { id = uiIds[object], at = os.clock() }
				end)
			)
		end
		uiLinks[object] = links
		markUi(object)
	elseif object:IsA("UIBase") and not uiLinks[object] then
		local function mark()
			local parent = object.Parent
			if parent and uiIds[parent] then
				markUi(parent)
				if object:IsA("UIScale") then
					markUi(parent, true)
				end
			end
		end
		uiLinks[object] = { object.Changed:Connect(mark) }
		mark()
	end
end

local function sendUi(object: Instance, t: number)
	local id = uiIds[object]
	if not id or not (object:IsDescendantOf(playerGui) or object:IsDescendantOf(workspace)) then
		return
	end
	local parent = uiParent(object)
	if parent and not uiSent[parent] then
		sendUi(parent, t)
	end
	local info = describeUi(object)
	info["in"] = if parent and not signs[object] then uiIds[parent] else 0
	local before = uiSent[object]
	-- Far away, a sign is only a few pixels tall and can't be measured well, so its sizes stay as they were.
	local layer: any = if signs[object] then object else signOf[object]
	if before and layer and layer:IsA("BillboardGui") and layer.AbsoluteSize.Y < signs[layer].best / 2 then
		for _, key in { "box", "textSize", "corner" } do
			if info[key] ~= nil and before[key] ~= nil then
				info[key] = before[key]
			end
		end
		for _, key in { "stroke", "textStroke" } do
			if info[key] and before[key] then
				info[key][2] = before[key][2]
			end
		end
	end
	-- Roblox also says text is smaller than it draws it there, so its height stays what it was from the closest look.
	if before and before.bounds and info.bounds and info.fit and layer and layer:IsA("BillboardGui") and layer.AbsoluteSize.Y < signs[layer].best then
		local by = if info.text == before.text then 0 else before.bounds[2] / math.max(info.bounds[2], 1)
		info.bounds = if by == 0 then before.bounds else { r1(info.bounds[1] * by), before.bounds[2] }
	end
	uiSent[object] = info
	info.id, info.t = id, if before then before.t else t
	if not before then
		table.insert(hub.batch.ui, info)
		return
	end
	local set, clear, changed = {}, {}, false
	for key, value in info do
		if not same(value, before[key]) then
			set[key] = value
			changed = true
		end
	end
	for key in before do
		if info[key] == nil then
			table.insert(clear, key)
			changed = true
		end
	end
	if changed then
		log({
			t = t,
			["do"] = "ui.change",
			id = id,
			set = if next(set) then set else nil,
			clear = if #clear > 0 then clear else nil,
		})
	end
end

-- A look at the UI. Where everything is that changed is noted at once, so a window that springs open fits together.
-- Reading the rest is slower, so that is spread over the next frames. It all carries the time of the look.
local lookAtUi, readUi
do
	local queue: { Instance } = {}
	local at, since = 0, 0
	local function note(object: any)
		if not uiSpots[object] and object:IsA("GuiBase2d") then
			uiSpots[object] = { object.AbsolutePosition, object.AbsoluteSize, if object:IsA("ScrollingFrame") then object.CanvasPosition else nil }
		end
	end
	function lookAtUi()
		if at < #queue or next(uiDirty) == nil then
			return -- the last look is still being read
		end
		since = now()
		table.clear(uiScales)
		local began = os.clock()
		for object in uiDirty do
			-- Right after joining everything is new at once, so the rest of that waits for the next look. What was read before never
			-- waits: a window that moves has to stay in one piece.
			if not uiSent[object] and os.clock() - began > 0.0015 then
				continue
			end
			uiDirty[object] = nil
			table.insert(queue, object)
			note(object)
			local parent = uiParent(object)
			if parent then
				note(parent)
			end
			if object:IsA("GuiObject") then
				scaleOf(object)
			end
		end
	end
	function readUi()
		local started, most = os.clock(), Common.room(UI_BUDGET)
		while at < #queue do
			at += 1
			sendUi(queue[at], since)
			if os.clock() - started > most then
				return
			end
		end
		if at > 0 then
			at = 0
			table.clear(queue)
			table.clear(uiSpots)
		end
	end
end

local onBegan, onEnded, sampleCursor, samplePresses, sampleMouse
-- Roblox's own menu. No script can see into it or hears its clicks, but Roblox does tell when it opens and closes, and where
-- the mouse is or the last tap was. The page draws the menu from that. On a phone it stays clear of the notch: area is the
-- part of the screen it has, when that isn't all of it.
local menu = { open = false, tap = "" }
local function mouseSpot(): string
	local at = UserInputService:GetMouseLocation()
	return math.round(at.X + notch.X) .. "," .. math.round(at.Y + notch.Y)
end
function menu.line(t: number): any
	local current, area = workspace.CurrentCamera, nil
	if menu.open and current and UserInputService.TouchEnabled then
		local size = current.ViewportSize
		area = { math.round(notch.X), math.round(notch.Y), math.round(size.X), math.round(size.Y) }
	end
	return { t = t, ["do"] = "menu", open = menu.open, area = area }
end
function menu.turn(open: boolean)
	menu.open = open
	hub.menuOpen = open
	menu.tap = mouseSpot()
	log(menu.line(now()))
end
do
	local function topAt(x: number, y: number): number?
		local ok, list = pcall(function()
			return (playerGui :: any):GetGuiObjectsAtPosition(x, y)
		end)
		if ok then
			for _, object in list do
				if uiIds[object] then
					return uiIds[object]
				end
			end
		end
		return nil
	end

	local pressing: { [any]: any } = {}
	local function screenPoint(position: Vector3): { number }
		local inset = corner()
		return { math.round(position.X + inset.X), math.round(position.Y + inset.Y) }
	end

	local function isPress(input: InputObject): boolean
		return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
	end

	function onBegan(input: InputObject, used: boolean)
		if isPress(input) then
			local key: any = if input.UserInputType == Enum.UserInputType.Touch then input else "mouse"
			pressing[key] = {
				t = now(),
				["do"] = "press",
				at = screenPoint(input.Position),
				on = topAt(input.Position.X, input.Position.Y),
				used = used,
				began = os.clock(),
				touch = if input.UserInputType == Enum.UserInputType.Touch then true else nil,
				input = input,
				path = {},
			}
		elseif input.UserInputType == Enum.UserInputType.Keyboard and not UserInputService:GetFocusedTextBox() then
			log({ t = now(), ["do"] = "key", key = input.KeyCode.Name })
		end
	end

	local function finishPress(key: any, input: InputObject?)
		local press = pressing[key]
		if not press then
			return
		end
		pressing[key] = nil
		local began = press.began
		press.began, press.input, press.told = nil, nil, nil
		if #press.path == 0 then
			press.path = nil
		end
		press.held = r2(os.clock() - began)
		if input then
			local to = screenPoint(input.Position)
			if math.abs(to[1] - press.at[1]) + math.abs(to[2] - press.at[2]) > 12 then
				press.to = to
			end
		end
		-- Activated can arrive just after the release, so give it a moment.
		task.delay(0.08, function()
			local fired = lastFired
			if fired and fired.at >= began then
				press.fired = fired.id
				lastFired = nil
			end
			log(press)
		end)
	end

	function onEnded(input: InputObject)
		if isPress(input) then
			finishPress(if input.UserInputType == Enum.UserInputType.Touch then input else "mouse", input)
		elseif input.UserInputType == Enum.UserInputType.Keyboard and not UserInputService:GetFocusedTextBox() then
			log({ t = now(), ["do"] = "key", key = input.KeyCode.Name, up = true })
		end
	end

	local lastCursor = ""
	function sampleCursor()
		if UserInputService.MouseEnabled and UserInputService:GetLastInputType() ~= Enum.UserInputType.Touch then
			local at = UserInputService:GetMouseLocation()
			local x, y = math.round(at.X), math.round(at.Y)
			local key = x .. "," .. y
			if key ~= lastCursor then
				lastCursor = key
				log({ t = now(), ["do"] = "cursor", at = { x, y } })
			end
		elseif menu.open then
			local spot = mouseSpot()
			if spot ~= menu.tap then
				menu.tap = spot
				local x, y = string.match(spot, "(-?%d+),(-?%d+)")
				log({ t = now(), ["do"] = "menu.tap", at = { tonumber(x), tonumber(y) } })
			end
		end
	end

	-- Where fingers go while they are down. A press is written when it ends, so one that lasts is announced first,
	-- in case the player leaves before it ends.
	function samplePresses()
		for _, press in pressing do
			local held = os.clock() - press.began
			if press.touch then
				local at, path = screenPoint(press.input.Position), press.path
				local last = path[#path] or { 0, press.at[1], press.at[2] }
				if math.abs(at[1] - last[2]) + math.abs(at[2] - last[3]) > 4 and #path < 600 then
					table.insert(path, { r2(held), at[1], at[2] })
				end
			end
			if held > 0.5 and not press.told then
				press.told = true
				log({ t = press.t, ["do"] = "down", at = press.at, touch = press.touch })
			end
		end
	end

	-- Whether the game hides, locks or changes the mouse.
	local lastMouse = ""
	function sampleMouse()
		local behavior = UserInputService.MouseBehavior
		local lock = if behavior == Enum.MouseBehavior.LockCenter
			then "center"
			elseif behavior == Enum.MouseBehavior.LockCurrentPosition then "here"
			else nil
		local shown, icon = UserInputService.MouseIconEnabled, pictureId(UserInputService.MouseIcon)
		local key = `{lock} {shown} {icon}`
		if key ~= lastMouse then
			lastMouse = key
			log({ t = now(), ["do"] = "mouse", lock = lock, shown = shown, icon = icon })
		end
	end
end

-- Pictures a game draws with its own code and then fixes with CreateDataModelContentAsync have no asset id. Each is read
-- once and named after its pixels. They never change, unlike the ones a game keeps drawing on, which are left out.
-- Anything private is left out too, and the server asks for one only when a second player has the very same picture.
-- Off unless a developer sets RecordDrawnPictures: only they know that no picture of theirs shows a player's face or name.
if setting("RecordDrawnPictures", false) then
	local SIDE, MOST = 512, 100
	local names: { [Instance]: { any } } = setmetatable({}, { __mode = "k" }) :: any
	local seen: { { any } } = {} -- content, name (false when it can't be read)
	local waiting: { Instance } = {}
	function drawn.of(gui: any): string?
		local content = gui.ImageContent
		local last = names[gui]
		if last and last[1] == content then
			return last[2] or nil
		end
		if kindOf(gui) ~= "plain" then
			return nil
		end
		for _, one in seen do
			if one[1] == content then
				names[gui] = one
				return one[2] or nil
			end
		end
		if #seen < MOST and not table.find(waiting, gui) then
			table.insert(waiting, gui)
		end
		return nil
	end
	local function read(gui: any, one: { any })
		local image: any = AssetService:CreateEditableImageAsync(one[1])
		if not image then
			return
		end
		local began, size = os.clock(), image.Size
		local fine, problem = pcall(function()
			if math.max(size.X, size.Y) > SIDE then
				return
			end
			-- Width, height and the full size, then the pixels: the same as the server sends for other pictures.
			local pixels = image:ReadPixelsBuffer(Vector2.zero, size)
			local raw = buffer.create(8 + buffer.len(pixels))
			for index, side in { size.X, size.Y, size.X, size.Y } do
				buffer.writeu16(raw, index * 2 - 2, side)
			end
			buffer.copy(raw, 8, pixels)
			spent("pictures", os.clock() - began)
			task.wait()
			began = os.clock()
			local mark = EncodingService:ComputeBufferHash(raw, Enum.HashAlgorithm.Sha256)
			local name = string.format("8%015d", (buffer.readu32(mark, 0) * 2 ^ 21 + buffer.readu32(mark, 4) // 2 ^ 11) % 1e15)
			spent("pictures", os.clock() - began)
			task.wait()
			began = os.clock()
			if not shapes["i" .. name] then
				shapes["i" .. name] = { data = EncodingService:CompressBuffer(raw, Enum.CompressionAlgorithm.Zstd, 3) } :: any
				want("i" .. name, 1)
			end
			one[2] = name
			spent("pictures", os.clock() - began)
		end)
		image:Destroy()
		if not fine then
			error(problem, 0)
		end
	end
	task.spawn(function()
		while true do
			local gui: any = table.remove(waiting, 1)
			if gui and gui.Parent and gui.ImageContent.SourceType == Enum.ContentSourceType.Opaque then
				local one: { any } = { gui.ImageContent, false }
				local known = false
				for _, other in seen do
					known = known or other[1] == one[1]
				end
				if not known then
					table.insert(seen, one)
					local ok, problem = pcall(read, gui, one)
					if not ok then
						trouble("picture", problem)
					end
				end
				markUi(gui)
				for _, other in waiting do
					markUi(other) -- it may be the same picture
				end
			end
			task.wait(if gui then 0.1 else 0.5)
		end
	end)
end

return {
	uiIds = uiIds, uiSent = uiSent, signs = signs, signSpot = signSpot, views = views, same = same,
	wholeScreen = wholeScreen, markUi = markUi, forgetUi = forgetUi, watchUi = watchUi, lookAtUi = lookAtUi, readUi = readUi, onEnded = onEnded,
	samplePresses = samplePresses, sampleMouse = sampleMouse, onBegan = onBegan, sampleCursor = sampleCursor, menu = menu,
}
