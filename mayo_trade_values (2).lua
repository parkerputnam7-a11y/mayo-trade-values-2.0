-- Mayo Trade Values: MM2 value labels and trade balance panel.
-- Read-only: never fires remotes, never sends data, only downloads the value list.
local VALUES_URL = "https://raw.githubusercontent.com/Namedadude/Supreme-Values-MM2-Scraper/refs/heads/main/scraper/values.json"
local TOGGLE_KEY = Enum.KeyCode.RightShift

local Players = game:GetService("Players")
local HttpService = game:GetService("HttpService")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local env = (type(getgenv) == "function" and getgenv()) or _G
if env.MayoValuesStop then pcall(env.MayoValuesStop) end

local alive, showLabels = true, true
local connections, labels = {}, {}
local values, byName = {}, {}
local kinds, cache = {}, {} -- knife/gun per game item, remembered prices

----------------------------------------------------------------- data
local function norm(s)
	s = tostring(s or ""):lower():gsub("’", "'")
	s = s:gsub("%b()", ""):gsub("^chroma%s+", ""):gsub("%s*x%s*%d+%s*$", "")
	s = s:gsub("%s+knife%s*$", ""):gsub("%s+gun%s*$", ""):gsub("[%s%-]", "")
	return s
end

local function loadValues()
	local ok, data = pcall(function()
		return HttpService:JSONDecode(game:HttpGet(VALUES_URL .. "?t=" .. os.time()))
	end)
	if not ok or type(data) ~= "table" then return false end
	local fresh, count = {}, 0
	for key, info in pairs(data.items or data) do
		if type(info) == "table" then
			local name = info.name or tostring(key)
			local raw = tostring(info.value or "")
			local num = tonumber(info.numericValue) or tonumber((raw:gsub(",", "")))
			if raw:lower():match("^x") or raw:lower():find("t1") then num = nil end
			local rarity = tostring(info.rarity or ""):lower()
			local n = norm(name)
			fresh[n] = fresh[n] or {}
			table.insert(fresh[n], {
				value = num,
				chroma = info.isChroma == true or rarity == "chroma" or tostring(key):lower():find("^chroma") ~= nil,
				type = tostring(info.type or ""):lower(),
				gunName = name:lower():find("%s+gun%s*$") ~= nil,
				rarity = rarity,
				trend = tostring(info.stability or ""),
				year = tonumber(info.year),
			})
			count += 1
		end
	end
	if count == 0 then return false end
	values, cache = fresh, {}
	return true, count
end

local function imageId(s)
	s = tostring(s or ""):lower()
	-- Take the asset id, not the width or height at the end of a thumbnail link.
	return s:match("assetid=(%d+)") or s:match("[?&:/]id=(%d+)") or s:match("rbxassetid://(%d+)") or s:match("^(%d+)$")
end

task.spawn(function()
	local ok, sync = pcall(function()
		return require(RS:WaitForChild("Database", 10):WaitForChild("Sync", 10))
	end)
	if not ok or type(sync) ~= "table" then return end
	for _, bag in pairs(sync) do
		if type(bag) == "table" then
			for key, item in pairs(bag) do
				if type(item) == "table" and (item.ItemName or item.Name) then
					local n = norm(item.ItemName or item.Name)
					byName[n] = byName[n] or {}
					table.insert(byName[n], item)
					local t = tostring(item.ItemType or item.Type or ""):lower()
					if t ~= "knife" and t ~= "gun" then
						local k = tostring(key):lower()
						t = (k:find("knife") or k:find("_k$") or k:find("_k_")) and "knife"
							or (k:find("gun") or k:find("_g$") or k:find("_g_")) and "gun" or t
					end
					kinds[item] = t
				end
			end
		end
	end
	cache = {}
end)

-- The game item must match the shown name. The picture only breaks ties.
local function findItem(name, icon)
	local pool = byName[norm(name)]
	if not pool then return nil end
	local id = icon and imageId(icon.Image)
	local same = {}
	for _, item in ipairs(pool) do
		if id and imageId(item.Image) == id then table.insert(same, item) end
	end
	if #same > 0 then pool = same end
	for _, item in ipairs(pool) do
		if item.Rarity ~= pool[1].Rarity or item.Chroma ~= pool[1].Chroma then return nil end
	end
	return pool[1]
end

-- Returns value (or nil if unknown) and whether it is uncertain.
local function price(name, icon)
	local item = findItem(name, icon)
	local real = item and (item.ItemName or item.Name) or name
	local pool = values[norm(real)]
	if not pool then return nil, false end
	local chroma = tostring(name):lower():find("chroma") ~= nil
		or (item and (item.Chroma == true or tostring(item.Rarity):lower() == "chroma")) or false
	if not item and not chroma then
		for _, e in ipairs(pool) do
			if e.chroma then return nil, true end
		end
	end
	local function narrow(test)
		local out = {}
		for _, e in ipairs(pool) do
			if test(e) then table.insert(out, e) end
		end
		if #out > 0 then pool = out end
	end
	-- Never give a chroma the normal price, or the reverse.
	local matched = {}
	for _, e in ipairs(pool) do
		if e.chroma == chroma then table.insert(matched, e) end
	end
	if #matched == 0 then return nil, false end
	pool = matched
	if item then
		local t = kinds[item] or tostring(item.ItemType or item.Type or ""):lower()
		local r = tostring(item.Rarity or ""):lower()
		narrow(function(e) return e.rarity == r end)
		narrow(function(e) return e.type == t end)
		if t == "knife" then
			narrow(function(e) return e.type ~= "gun" and not e.gunName end)
		elseif t == "gun" then
			narrow(function(e) return e.type ~= "knife" end)
		end
		if tonumber(item.Year) then narrow(function(e) return e.year == tonumber(item.Year) end) end
	end
	-- If matches still disagree, do not guess.
	for _, e in ipairs(pool) do
		if e.value ~= pool[1].value then return nil, true end
	end
	return pool[1].value, false, pool[1].trend
end

local function fmt(n)
	local v = string.format("%.3f", math.abs(n))
	local whole, frac = v:match("^(%d+)%.(%d+)$")
	frac = frac:gsub("0+$", "")
	whole = whole:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
	return (n < 0 and "-" or "") .. whole .. (frac ~= "" and "." .. frac or "")
end

----------------------------------------------------------------- interface
local INK, PANEL = Color3.fromRGB(19, 10, 14), Color3.fromRGB(52, 22, 30)
local TEXT, MUTED = Color3.fromRGB(240, 228, 212), Color3.fromRGB(170, 140, 138)
local BLOOD = Color3.fromRGB(165, 18, 36)
local YOU, THEM = Color3.fromRGB(236, 64, 72), Color3.fromRGB(78, 160, 255) -- murderer, sheriff
local GOOD, BAD = Color3.fromRGB(92, 214, 120), Color3.fromRGB(255, 92, 92)     -- innocent, caught

local function make(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props) do o[k] = v end
	o.Parent = parent
	return o
end
local function round(o, r) make("UICorner", { CornerRadius = UDim.new(0, r) }, o) end
local function text(parent, str, x, y, w, h, size, color, align)
	return make("TextLabel", {
		BackgroundTransparency = 1, Text = str, TextSize = size, TextColor3 = color,
		Font = Enum.Font.GothamBold, Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h),
		TextXAlignment = align or Enum.TextXAlignment.Left,
	}, parent)
end

local gui = make("ScreenGui", { Name = "MayoValues", ResetOnSpawn = false, DisplayOrder = 50 }, playerGui)
local panel = make("Frame", { Size = UDim2.fromOffset(280, 198), Position = UDim2.new(1, -296, 0, 80), BackgroundColor3 = INK, Active = true }, gui)
round(panel, 14)
make("UIStroke", { Color = BLOOD, Thickness = 2 }, panel)
-- Blood dripping from the title bar.
make("Frame", { Position = UDim2.fromOffset(10, 37), Size = UDim2.fromOffset(260, 3), BackgroundColor3 = BLOOD, BorderSizePixel = 0 }, panel)
for i, d in ipairs({ { 26, 9 }, { 37, 5 }, { 118, 7 }, { 205, 10 }, { 216, 4 }, { 252, 6 } }) do
	local drip = make("Frame", { Position = UDim2.fromOffset(d[1], 37), Size = UDim2.fromOffset(i % 2 == 0 and 3 or 5, d[2]), BackgroundColor3 = BLOOD, BorderSizePixel = 0 }, panel)
	round(drip, 3)
end
-- A small knife beside the title.
local function piece(x, y, w, h, color)
	local f = make("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), Rotation = -45, BackgroundColor3 = color, BorderSizePixel = 0 }, panel)
	round(f, 2)
end
piece(25, 16, 18, 5, Color3.fromRGB(215, 220, 228))
piece(18, 23, 3, 11, TEXT)
piece(15, 26, 8, 5, BLOOD)
local scale = make("UIScale", {}, panel)
if UIS.TouchEnabled then scale.Scale = 0.75 end

local header = text(panel, "Mayo values", 40, 7, 190, 26, 23, TEXT)
header.Font = Enum.Font.Creepster
header.Active = true
local mini = make("TextButton", { Text = "–", TextSize = 18, Font = Enum.Font.GothamBold, TextColor3 = TEXT, BackgroundColor3 = PANEL, Position = UDim2.fromOffset(242, 8), Size = UDim2.fromOffset(26, 24) }, panel)
round(mini, 7)
local body = make("Frame", { BackgroundTransparency = 1, Position = UDim2.fromOffset(0, 50), Size = UDim2.fromOffset(280, 148) }, panel)

text(body, "You give", 14, 0, 120, 16, 12, MUTED)
text(body, "You get", 146, 0, 120, 16, 12, MUTED, Enum.TextXAlignment.Right)
local youNum = text(body, "0", 14, 17, 126, 26, 22, YOU)
local themNum = text(body, "0", 140, 17, 126, 26, 22, THEM, Enum.TextXAlignment.Right)
local bar = make("Frame", { Position = UDim2.fromOffset(14, 49), Size = UDim2.fromOffset(252, 8), BackgroundColor3 = PANEL, BorderSizePixel = 0 }, body)
local youBar = make("Frame", { Size = UDim2.fromScale(0.5, 1), BackgroundColor3 = YOU, BorderSizePixel = 0 }, bar)
local themBar = make("Frame", { Position = UDim2.fromScale(0.5, 0), Size = UDim2.fromScale(0.5, 1), BackgroundColor3 = THEM, BorderSizePixel = 0 }, bar)
local verdict = text(body, "Open a trade to compare", 14, 63, 252, 18, 13, TEXT, Enum.TextXAlignment.Center)
local notice = text(body, "Loading values...", 14, 82, 252, 28, 11, MUTED, Enum.TextXAlignment.Center)
notice.TextWrapped = true

local function button(str, x)
	local b = make("TextButton", { Text = str, TextSize = 12, Font = Enum.Font.GothamBold, TextColor3 = TEXT, BackgroundColor3 = PANEL, Position = UDim2.fromOffset(x, 114), Size = UDim2.fromOffset(80, 26) }, body)
	round(b, 8)
	return b
end
local labelsBtn, refreshBtn, closeBtn = button("Hide labels", 14), button("Refresh", 100), button("Unload", 186)

local function setMin()
	body.Visible = not body.Visible
	panel.Size = UDim2.fromOffset(280, body.Visible and 198 or 50)
	mini.Text = body.Visible and "–" or "+"
end
local function clearLabels()
	for l in pairs(labels) do l:Destroy() end
	labels = {}
end
local loading = false
local function refresh()
	if loading then return end
	loading = true
	notice.Text = "Loading values..."
	local ran, ok, count = pcall(loadValues)
	ok = ran and ok
	notice.Text = ok and (count .. " values loaded") or "Could not load values. Press Refresh to retry."
	loading = false
end

mini.Activated:Connect(setMin)
labelsBtn.Activated:Connect(function()
	showLabels = not showLabels
	labelsBtn.Text = showLabels and "Hide labels" or "Show labels"
	if not showLabels then clearLabels() end
end)
refreshBtn.Activated:Connect(function() task.spawn(refresh) end)

local dragFrom, startPos
header.InputBegan:Connect(function(i)
	if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
		dragFrom, startPos = i.Position, panel.Position
	end
end)
table.insert(connections, UIS.InputChanged:Connect(function(i)
	if dragFrom and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
		local d = i.Position - dragFrom
		panel.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
	end
end))
table.insert(connections, UIS.InputEnded:Connect(function(i)
	if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragFrom = nil end
end))
table.insert(connections, UIS.InputBegan:Connect(function(i, typing)
	if not typing and i.KeyCode == TOGGLE_KEY then panel.Visible = not panel.Visible end
end))

local function stop()
	alive = false
	for _, c in ipairs(connections) do c:Disconnect() end
	clearLabels()
	gui:Destroy()
end
env.MayoValuesStop = stop
closeBtn.Activated:Connect(stop)

----------------------------------------------------------------- reading the game
local function visible(o)
	while o and o:IsA("GuiObject") do
		if not o.Visible then return false end
		o = o.Parent
	end
	return o == nil or not o:IsA("ScreenGui") or o.Enabled
end

local function scan(root)
	local total, unknown, unsure, items = 0, 0, 0, {}
	local slots = {}
	local function walk(parent)
		for _, child in ipairs(parent:GetChildren()) do
			if child:IsA("GuiObject") then
				if not child.Visible then continue end
				if child:FindFirstChild("Container") then table.insert(slots, child) end
			end
			walk(child)
		end
	end
	if visible(root) and (not root:IsA("ScreenGui") or root.Enabled) then walk(root) end
	for _, slot in ipairs(slots) do
		local box = slot:FindFirstChild("Container")
		local icon = box and (box:FindFirstChild("Icon") or box:FindFirstChild("ItemIcon"))
		if not icon or not icon:IsA("ImageLabel") or icon.Image == "" or not icon.Visible or not box.Visible then
			local old = box and box:FindFirstChild("MayoTag")
			if old then old:Destroy() end
			continue
		end
		local label = slot:FindFirstChild("ItemName") or box:FindFirstChild("ItemName")
		if label and not label:IsA("TextLabel") then label = label:FindFirstChildWhichIsA("TextLabel") end
		if not label then continue end
		if label.Text == "" or label.Text == "Loading..." then
			unknown += 1
			continue
		end
		local amount = slot:FindFirstChild("Amount", true)
		local n = amount and amount:IsA("TextLabel") and amount.Visible and tonumber((amount.Text:gsub(",", ""):match("%d+")))
		n = n or tonumber(label.Text:match("[xX]%s*(%d+)%s*$")) or 1
		local key = label.Text .. "|" .. icon.Image
		local hit = cache[key]
		if not hit then
			hit = { price(label.Text, icon) }
			cache[key] = hit
		end
		local v, q, trend = hit[1], hit[2], hit[3]
		if v then total += v * n else unknown += 1 end
		if q then unsure += 1 end
		table.insert(items, label.Text .. ":" .. n .. ":" .. icon.Image)
		if showLabels then
			local tag = box:FindFirstChild("MayoTag")
			if not tag then
				tag = make("TextLabel", { Name = "MayoTag", Position = UDim2.fromOffset(3, 3), Size = UDim2.new(0.8, 0, 0, 15), BackgroundColor3 = INK, BackgroundTransparency = 0.25, TextColor3 = TEXT, TextScaled = true, Font = Enum.Font.GothamBold, ZIndex = 150 }, box)
				round(tag, 4)
				labels[tag] = true
				tag.Destroying:Connect(function() labels[tag] = nil end)
			end
			tag.Text = v and fmt(v * n) or "?"
			-- Trend from the value list, shown under the price.
			local line = tag:FindFirstChild("Trend")
			if not line then
				line = make("TextLabel", { Name = "Trend", Position = UDim2.new(0, 0, 1, 1), Size = UDim2.new(1, 0, 0, 12), BackgroundColor3 = INK, BackgroundTransparency = 0.25, TextScaled = true, Font = Enum.Font.GothamBold, ZIndex = 150 }, tag)
				round(line, 3)
			end
			trend = trend or ""
			local t = trend:lower()
			local falling = t:find("decreas") or t:find("drop") or t:find("underpaid")
			local rising = t:find("increas") or t:find("rising") or t:find("doing well") or t:find("overpaid")
			line.Text, line.Visible = trend, trend ~= "" and trend ~= "N/A"
			line.TextColor3 = falling and BAD or rising and GOOD or TEXT
		end
	end
	table.sort(items)
	return total, unknown, unsure, table.concat(items, "|")
end

local tradeFrame
local function findTrade()
	if tradeFrame and tradeFrame:IsDescendantOf(playerGui) and visible(tradeFrame) then return tradeFrame end
	for _, name in ipairs({ "TradeGUI", "TradeGUI_Phone" }) do
		local g = playerGui:FindFirstChild(name)
		if not g or not g.Enabled then continue end
		for _, d in ipairs(g:GetDescendants()) do
			if d.Name == "Trade" and d:IsA("GuiObject") and d:FindFirstChild("YourOffer") and d:FindFirstChild("TheirOffer") and visible(d) then
				tradeFrame = d
				return d
			end
		end
	end
	return nil
end

local lastTheirs, warnUntil = nil, 0
local function update()
	-- Label inventory screens too.
	if showLabels then
		for _, g in ipairs(playerGui:GetChildren()) do
			if g.Name == "MainGUI" or g.Name:find("Inventory") or g.Name:find("TradeGUI") then scan(g) end
		end
	end
	local trade = findTrade()
	if not trade then
		lastTheirs, warnUntil = nil, 0
		youNum.Text, themNum.Text = "0", "0"
		youBar.Size, themBar.Size, themBar.Position = UDim2.fromScale(0.5, 1), UDim2.fromScale(0.5, 1), UDim2.fromScale(0.5, 0)
		verdict.Text, verdict.TextColor3 = "Open a trade to compare", TEXT
		if not loading and next(values) then notice.Text, notice.TextColor3 = "Right Shift hides this panel", MUTED end
		return
	end
	local you, u1, q1 = scan(trade.YourOffer)
	local them, u2, q2, theirs = scan(trade.TheirOffer)
	if lastTheirs ~= nil and theirs ~= lastTheirs then warnUntil = os.clock() + 5 end
	lastTheirs = theirs
	youNum.Text, themNum.Text = fmt(you), fmt(them)
	local share = (you + them > 0) and you / (you + them) or 0.5
	youBar.Size = UDim2.fromScale(share, 1)
	themBar.Position, themBar.Size = UDim2.fromScale(share, 0), UDim2.fromScale(1 - share, 1)
	local diff, missing = math.floor((them - you) * 1000 + 0.5) / 1000, u1 + u2
	if missing > 0 then
		verdict.Text, verdict.TextColor3 = "Incomplete: " .. missing .. " item(s) unpriced", YOU
	elseif you == 0 and them == 0 then
		verdict.Text, verdict.TextColor3 = "Nothing of value offered yet", TEXT
	elseif diff == 0 then
		verdict.Text, verdict.TextColor3 = "Even trade", TEXT
	else
		verdict.Text = (diff > 0 and "You gain " or "You lose ") .. fmt(math.abs(diff))
		verdict.TextColor3 = diff > 0 and GOOD or BAD
	end
	if not next(values) then
		notice.Text, notice.TextColor3 = "Values not loaded. Press Refresh.", BAD
	elseif os.clock() < warnUntil then
		notice.Text, notice.TextColor3 = "Their offer changed. Check it again.", BAD
	elseif u1 + u2 > 0 then
		notice.Text, notice.TextColor3 = "? means unknown value. Check Supreme Values", YOU
	else
		notice.Text, notice.TextColor3 = "Check big trades on Supreme Values", MUTED
	end
end

task.spawn(function()
	refresh()
	while alive do
		local ok, err = pcall(update)
		if not ok then warn("[MayoValues] " .. tostring(err)) end
		task.wait(0.5)
	end
end)

-- Download fresh values every 10 minutes.
task.spawn(function()
	while alive do
		task.wait(600)
		if alive then refresh() end
	end
end)
