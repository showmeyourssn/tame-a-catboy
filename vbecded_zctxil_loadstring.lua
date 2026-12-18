-- vbecded @zctxil
local ok, err = pcall(function()
local fn, e = loadstring([==[
--[[
=====================================================================
  vbecded @zctxil  -  Buy / Throw-Farm / Equip Best / Train / Upgrade / Boost
  Rebuilt from your structure dump:
    * Plots live in Workspace.Plots.<n>; your own props are in Workspace.LocalPlotProps
    * UpgradeButton is a CHILD of TrainingSpot (v1 was spamming it while training - fixed)
    * The game has real remotes: Plot_EquipBest, Training_Bonus, Training_TapBonus,
      Throw_MeterStarted / Throw_Complete / Throw_Resolve
    * A built-in REMOTE SPY records those remotes so the script can learn the exact
      call format and timing from one manual action, instead of guessing.

  SECTIONS
   1. Bootstrap        2. Config         3. Utilities
   4. Shared state     5. Remote spy     6. World registry
   7. Plot detection   8. Currency       9. Interaction helpers
  10. Features (Buy, Farm/Throw, Place, Train, Upgrade, Boost, AntiAFK)
  11. Scheduler        13. GUI        14. Start / Unload
=====================================================================
]]

------------------------------------------------------------------
-- 1. BOOTSTRAP
------------------------------------------------------------------
if not game:IsLoaded() then game.Loaded:Wait() end
local env = (getgenv and getgenv()) or _G
if env.__PlotHubUnload then pcall(env.__PlotHubUnload) end

local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local UIS               = game:GetService("UserInputService")
local TweenService      = game:GetService("TweenService")
local GuiService        = game:GetService("GuiService")
local Workspace         = game:GetService("Workspace")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local VirtualUser       = game:GetService("VirtualUser")
local VIM
pcall(function() VIM = game:GetService("VirtualInputManager") end)

local LP        = Players.LocalPlayer
local PlayerGui = LP:WaitForChild("PlayerGui")
local Camera    = Workspace.CurrentCamera
local Remotes   = ReplicatedStorage:FindFirstChild("Remotes")

local Running = true
local Conns   = {}
local function track(c) Conns[#Conns + 1] = c return c end

local HAS = {
	prompt  = typeof(fireproximityprompt) == "function",
	click   = typeof(fireclickdetector) == "function",
	touch   = typeof(firetouchinterest) == "function",
	signal  = typeof(firesignal) == "function",
	getconn = typeof(getconnections) == "function",
	hook    = typeof(hookmetamethod) == "function" and typeof(getnamecallmethod) == "function",
}

------------------------------------------------------------------
-- 2. CONFIG
------------------------------------------------------------------
local CONFIG = {
	Names = { TrainingSpot = "TrainingSpot", UpgradeButton = "UpgradeButton" },

	PlotKeywords = { "plot", "base", "tycoon", "island", "lot" },
	CashKeywords = { "cash", "money", "coin", "gold", "gem" },

	ShopLeftFraction = 0.40,
	BoostRadius      = 120,

	Intervals = { Buy = 0.8, Farm = 0.4, Place = 1.5, Train = 0.3, Upgrade = 0.8, Boost = 0.35, AntiAfk = 5 },

	-- Throw minigame
	MinigameTarget = 20,
	StartInput     = "Auto",   -- Auto | Click | Space | E | None   (how a throw is started)
	HitInput       = "Click",  -- Click | Space | E                 (how the meter is stopped)
	HitLead        = 0.0,      -- seconds to hit EARLIER than the learned time (or use the -0.01s button)
	WatchWindow    = 5,        -- seconds after starting a throw to look for the meter
	ThrowRestart   = 3.5,      -- seconds between throw attempts when nothing is happening

	PlaceEvery = 5,            -- seconds between "Equip Best" presses
	BuyMode    = "Stat",       -- Stat | Value
	TapSpam    = false,        -- spam Training_TapBonus with learned args
	EnableSpy  = true,
	HideAd     = true,     -- hide the AutoThrow popup window while Auto Throw runs
}

------------------------------------------------------------------
-- 3. UTILITIES
------------------------------------------------------------------
local UI = { gui = nil, status = {}, refresh = {} }

local function log(...) end
local function stripTags(s) return (tostring(s):gsub("<[^>]*>", "")) end

local function matches(name, list)
	local n = string.lower(tostring(name))
	for _, k in ipairs(list) do
		if n:find(k, 1, true) then return true end
	end
	return false
end

local SUFFIX = { K = 1e3, M = 1e6, B = 1e9, T = 1e12, QA = 1e15, QI = 1e18, SX = 1e21, SP = 1e24, OC = 1e27, NO = 1e30, DC = 1e33, UDC = 1e36, DDC = 1e39, TDC = 1e42 }

local function parseNumber(text)
	if type(text) ~= "string" then return nil end
	local clean = stripTags(text):gsub(",", "")
	local num, suf = clean:match("(%d+%.?%d*)%s*(%a*)")
	num = tonumber(num)
	if not num then return nil end
	return num * (SUFFIX[suf:upper()] or 1)
end

local function extractCost(text)
	text = stripTags(text)
	local s = text:match("%$%s*([%d%.,]+%s*%a*)")
	if s then return parseNumber(s) end
	local low = text:lower()
	s = low:match("cost[:%s]*([%d%.,]+%s*%a*)") or low:match("price[:%s]*([%d%.,]+%s*%a*)")
	if s then return parseNumber(s) end
	return nil
end

local function isMine(inst) return UI.gui ~= nil and inst:IsDescendantOf(UI.gui) end
local function setStatus(key, text)
	local l = UI.status[key]
	if l then l.Text = tostring(text) end
end

local function retry(fn, tries, delay)
	local ok, res
	for _ = 1, tries or 3 do
		ok, res = pcall(fn)
		if ok and res ~= false then return true, res end
		task.wait(delay or 0.2)
	end
	return false, res
end

local Lock = { owner = nil, t = 0 }
local function withLock(name, fn)
	local waited = 0
	while Lock.owner and Lock.owner ~= name and (tick() - Lock.t) < 8 and waited < 3 do
		task.wait(0.1)
		waited += 0.1
	end
	if Lock.owner and Lock.owner ~= name and (tick() - Lock.t) < 8 then return false end
	Lock.owner, Lock.t = name, tick()
	local ok, err = pcall(fn)
	if Lock.owner == name then Lock.owner = nil end
	if not ok then log("lock fn error", name, err) end
	return ok
end

local function char() return LP.Character end
local function root()
	local c = LP.Character
	return c and c:FindFirstChild("HumanoidRootPart")
end

local function getPart(o)
	if not o then return nil end
	if o:IsA("BasePart") then return o end
	if o:IsA("Model") then return o.PrimaryPart or o:FindFirstChildWhichIsA("BasePart", true) end
	if o:IsA("ProximityPrompt") or o:IsA("ClickDetector") or o:IsA("Attachment") then return getPart(o.Parent) end
	return o:FindFirstChildWhichIsA("BasePart", true)
end

local function distanceTo(part)
	local r = root()
	if not r or not part then return math.huge end
	return (r.Position - part.Position).Magnitude
end

local function tpNear(part)
	local r = root()
	if not r or not part then return false end
	r.CFrame = CFrame.new(part.Position + Vector3.new(0, 4, 0))
	r.AssemblyLinearVelocity = Vector3.zero
	return true
end

local function collectTexts(rootInst, limit)
	local out, n = {}, 0
	local function add(o)
		if (o:IsA("TextLabel") or o:IsA("TextButton")) and o.Text ~= "" then out[#out + 1] = { inst = o, text = stripTags(o.Text) } end
	end
	add(rootInst)
	for _, d in ipairs(rootInst:GetDescendants()) do
		add(d)
		n += 1
		if n > (limit or 300) then break end
	end
	return out
end

local function isShown(g)
	local o = g
	while o and o ~= PlayerGui do
		if o:IsA("GuiObject") and not o.Visible then return false end
		if o:IsA("LayerCollector") and not o.Enabled then return false end
		o = o.Parent
	end
	return true
end

local function btnTextOf(b)
	local s = b.Name:lower()
	if b:IsA("TextButton") then s ..= " " .. stripTags(b.Text):lower() end
	local n = 0
	for _, d in ipairs(b:GetDescendants()) do
		if d:IsA("TextLabel") then
			s ..= " " .. stripTags(d.Text):lower()
			n += 1
			if n > 5 then break end
		end
	end
	return s
end

local function findGuiButtonByText(words)
	for _, g in ipairs(PlayerGui:GetDescendants()) do
		if g:IsA("GuiButton") and not isMine(g) and g.Visible and isShown(g) and matches(btnTextOf(g), words) then return g end
	end
	return nil
end

local function fmtVal(v, depth)
	local t = typeof(v)
	if t == "string" then return '"' .. v:sub(1, 30) .. '"' end
	if t == "table" then
		if (depth or 0) >= 1 then return "{...}" end
		local p, n = {}, 0
		for k, x in pairs(v) do
			n += 1
			if n > 6 then p[#p + 1] = "..." break end
			p[#p + 1] = tostring(k) .. "=" .. fmtVal(x, (depth or 0) + 1)
		end
		return "{" .. table.concat(p, ", ") .. "}"
	end
	if t == "Instance" then return v.Name end
	return tostring(v)
end
local function fmtArgs(args)
	local p = {}
	for i = 1, args.n do p[i] = fmtVal(args[i]) end
	return table.concat(p, ", ")
end

------------------------------------------------------------------
-- 4. SHARED STATE
------------------------------------------------------------------
local Features = {}
local function defineFeature(key, interval, fn)
	Features[key] = { enabled = false, fn = fn, interval = interval, errors = 0 }
end

local Farm = {
    t0 = nil, meterActive = false, hitDone = false, learn = false, learnT0 = nil,
    learnedDelay = nil, startRec = nil, hitRec = nil, hold = false, recent = {},
    lastStart = 0, lastHit = 0, watchUntil = 0, tracked = nil, prevV = nil, prevT = nil, vel = 0,
    cand = {}, snap = {}, scanAcc = 0, result = nil, throws = 0, adHidden = {},
}
local Boost = { offer = nil, lastTap = 0 }
local Spy = { log = {}, last = {} }

local function resetMeter()
	Farm.meterActive, Farm.hitDone, Farm.tracked = false, false, nil
	Farm.prevV, Farm.prevT, Farm.vel = nil, nil, 0
	Farm.cand, Farm.snap, Farm.t0 = {}, {}, nil
end

------------------------------------------------------------------
-- 5. REMOTE SPY  (records the game's own remotes; learns formats)
------------------------------------------------------------------
local function spyWatch(name)
	return name:find("^Throw_") or name:find("^Training_") or name:find("^Plot_Equip") or name:find("^Plot_Place")
		or name:find("^Shop_Buy") or name:find("^Stand_Upgrade")
end

local function spyLine(s)
	Spy.log[#Spy.log + 1] = ("%7.2f %s"):format(os.clock() % 10000, s)
	if #Spy.log > 80 then table.remove(Spy.log, 1) end
end

local function onRemoteSeen(name, args, own, dir)
	spyLine(("%s %s%s(%s)"):format(dir, own and "[script] " or "", name, fmtArgs(args)))
	if not own and dir == "C>S" then Spy.last[name] = args end

	if name == "Throw_MeterStarted" then
        Farm.t0, Farm.meterActive, Farm.hitDone = tick(), true, false
        if Farm.learn then Farm.learnT0 = Farm.t0 end
    elseif name == "Throw_Resolve" or name == "Throw_Cancel" then
        Farm.result = fmtArgs(args)
        resetMeter()
        Farm.lastStart = tick() - CONFIG.ThrowRestart + 1
    elseif name == "Training_Bonus" and dir == "S>C" then
		Boost.offer = { t = tick(), args = args, handled = false }
	end
end

local function hookIncoming()
	if not Remotes then return end
	local function bind(r)
		if r:IsA("RemoteEvent") and spyWatch(r.Name) then
			track(r.OnClientEvent:Connect(function(...) onRemoteSeen(r.Name, table.pack(...), false, "S>C") end))
		end
	end
	for _, r in ipairs(Remotes:GetChildren()) do bind(r) end
	track(Remotes.ChildAdded:Connect(bind))
end

local function installSpy()
	env.__PlotHubRecord = function(name, args, own) onRemoteSeen(name, args, own, "C>S") end
	if not CONFIG.EnableSpy or not HAS.hook or env.__PlotHubHooked then return end
	env.__PlotHubHooked = true
	local mk = typeof(newcclosure) == "function" and newcclosure or function(f) return f end
	local old
	old = hookmetamethod(game, "__namecall", mk(function(self, ...)
		local m = getnamecallmethod()
		if (m == "FireServer" or m == "InvokeServer") and env.__PlotHubRecord then
			local args = table.pack(...)
			local rec = env.__PlotHubRecord
			pcall(function()
				if typeof(self) == "Instance" and self.Parent == Remotes and spyWatch(self.Name) then
					rec(self.Name, args, typeof(checkcaller) == "function" and checkcaller() or false)
				end
			end)
		end
		return old(self, ...)
	end))
end

local function fireRemote(name, args)
	local r = Remotes and Remotes:FindFirstChild(name)
	if not r then return false end
	args = args or { n = 0 }
	if r:IsA("RemoteEvent") then
		r:FireServer(table.unpack(args, 1, args.n))
	elseif r:IsA("RemoteFunction") then
		task.spawn(function() pcall(function() r:InvokeServer(table.unpack(args, 1, args.n)) end) end)
	else
		return false
	end
	return true
end

------------------------------------------------------------------
-- 6. WORLD REGISTRY
------------------------------------------------------------------
local Registry = { byName = {}, prompts = {}, boosts = {}, ready = false }

local function regAdd(inst)
	if inst:IsA("BasePart") or inst:IsA("Model") or inst:IsA("Folder") or inst:IsA("ProximityPrompt") or inst:IsA("ClickDetector") then
		local n = inst.Name:lower()
		local b = Registry.byName[n]
		if not b then b = {} Registry.byName[n] = b end
		b[inst] = true
		if inst:IsA("ProximityPrompt") then Registry.prompts[inst] = true end
		if (inst:IsA("BasePart") or inst:IsA("Model")) and (n:find("[23]x") or n:find("x[23]") or n:find("bonus") or n:find("boost")) then
			Registry.boosts[inst] = true
		end
	end
end
local function regRemove(inst)
	local b = Registry.byName[inst.Name:lower()]
	if b then b[inst] = nil end
	Registry.prompts[inst] = nil
	Registry.boosts[inst] = nil
end

track(Workspace.DescendantAdded:Connect(regAdd))
track(Workspace.DescendantRemoving:Connect(regRemove))
task.spawn(function()
	local i = 0
	for _, d in ipairs(Workspace:GetDescendants()) do
		regAdd(d)
		i += 1
		if i % 1500 == 0 then task.wait() end
	end
	Registry.ready = true
end)

local function findNamed(name)
	local out, lname = {}, name:lower()
	local set = Registry.byName[lname]
	if set then for inst in pairs(set) do if inst.Parent then out[#out + 1] = inst end end end
	if #out == 0 then
		for n, s in pairs(Registry.byName) do
			if n:find(lname, 1, true) then
				for inst in pairs(s) do if inst.Parent then out[#out + 1] = inst end end
			end
		end
	end
	return out
end

------------------------------------------------------------------
-- 7. PLOT DETECTION
------------------------------------------------------------------
local Plot = { current = nil, conns = {}, dirty = true, checkT = 0 }

local function localProps() return Workspace:FindFirstChild("LocalPlotProps") end
local function isMyObject(o)
	local lpp = localProps()
	if lpp and o:IsDescendantOf(lpp) then return true end
	return Plot.current ~= nil and o:IsDescendantOf(Plot.current)
end

local function ownedByAttrOrValue(inst)
	local uid, name, disp = LP.UserId, LP.Name, LP.DisplayName
    local pidx = LP:GetAttribute("PlotIndex")
    if pidx ~= nil and inst:GetAttribute("PlotIndex") == pidx then return true end
	for _, key in ipairs({ "Owner", "OwnerId", "OwnerUserId", "UserId", "Player", "PlayerName", "OwnerName", "Claimed", "ClaimedBy" }) do
		local a = inst:GetAttribute(key)
		if a ~= nil and (a == uid or a == name or a == disp or a == tostring(uid)) then return true end
	end
	for _, c in ipairs(inst:GetChildren()) do
		if matches(c.Name, { "owner", "player", "user", "claim" }) then
			if c:IsA("ObjectValue") and c.Value == LP then return true end
			if (c:IsA("StringValue") or c:IsA("IntValue") or c:IsA("NumberValue"))
				and (c.Value == name or c.Value == disp or c.Value == uid or c.Value == tostring(uid)) then return true end
		end
	end
	return inst.Name == name or inst.Name == disp
end

local function ownedDeep(c)
	if ownedByAttrOrValue(c) then return true end
	for _, k in ipairs(c:GetChildren()) do
		if ownedByAttrOrValue(k) then return true end
		for _, g in ipairs(k:GetChildren()) do
			if ownedByAttrOrValue(g) then return true end
		end
	end
	return false
end

local function centerOf(inst)
    if inst:IsA("BasePart") then return inst.Position end
	local ok, cf = pcall(function() if inst:IsA("Model") then return inst:GetBoundingBox() end end)
	if ok and cf then return cf.Position end
	local sum, n = Vector3.zero, 0
	for _, d in ipairs(inst:GetDescendants()) do
		if d:IsA("BasePart") then
			sum += d.Position
			n += 1
			if n >= 60 then break end
		end
	end
	if n > 0 then return sum / n end
	return nil
end

local function plotCandidates()
	local folder = Workspace:FindFirstChild("Plots")
	local cands = {}
	if folder then
		for _, k in ipairs(folder:GetChildren()) do
			if k:IsA("Model") or k:IsA("Folder") or k:IsA("BasePart") then cands[#cands + 1] = k end
		end
		if #cands > 0 then return cands end
	end
	local seen = {}
	for name, set in pairs(Registry.byName) do
		if matches(name, CONFIG.PlotKeywords) then
			for inst in pairs(set) do
				if inst.Parent and (inst:IsA("Model") or inst:IsA("Folder")) and not seen[inst] then
					seen[inst] = true
					cands[#cands + 1] = inst
				end
			end
		end
	end
	return cands
end

local function scanPlot()
	local cands = plotCandidates()
	for _, c in ipairs(cands) do if ownedDeep(c) then return c, "owner marker" end end
	-- Your own props are spawned locally inside your plot: pick the plot nearest to them.
	local lpp = localProps()
	if lpp then
		local ref = centerOf(lpp)
		if ref then
			local best, bd
			for _, c in ipairs(cands) do
				local p = centerOf(c)
				if p then
					local d = (p - ref).Magnitude
					if not bd or d < bd then best, bd = c, d end
				end
			end
			if best then return best, "nearest to LocalPlotProps" end
		end
	end
	return nil
end

local function bindPlot(p, why)
	for _, c in ipairs(Plot.conns) do c:Disconnect() end
	Plot.conns, Plot.current, Plot.dirty = {}, p, true
	if p then
		Plot.conns[1] = p.DescendantAdded:Connect(function() Plot.dirty = true end)
		Plot.conns[2] = p.DescendantRemoving:Connect(function() Plot.dirty = true end)
		setStatus("Plot", ("My plot: %s (%s)"):format(p:GetFullName(), why or "?"))
	else
		setStatus("Plot", "Plot not detected (retrying...)")
	end
end

local function refreshPlot(force)
	if not Registry.ready then return end
	if force or not Plot.current or not Plot.current.Parent or tick() - Plot.checkT > 30 then
		Plot.checkT = tick()
		local p, why = scanPlot()
		if p ~= Plot.current or force then bindPlot(p, why) end
	end
end

------------------------------------------------------------------
-- 8. CURRENCY
------------------------------------------------------------------
local Cash = { labels = {}, scanT = 0 }

local function isCashName(n)
    return matches(n, CONFIG.CashKeywords) and not matches(n, { "mult", "rate", "bonus", "index", "power", "per" })
end

local function cashSources()
	local out = {}
	local ls = LP:FindFirstChild("leaderstats")
	if ls then
		for _, v in ipairs(ls:GetChildren()) do
			if v:IsA("ValueBase") and type(v.Value) == "number" then
				out[#out + 1] = { src = "leaderstats." .. v.Name, value = v.Value, kw = isCashName(v.Name) }
			end
		end
	end
	for k, v in pairs(LP:GetAttributes()) do
		if type(v) == "number" then out[#out + 1] = { src = "attribute " .. k, value = v, kw = isCashName(k) } end
	end
	if tick() - Cash.scanT > 5 then
		Cash.scanT, Cash.labels = tick(), {}
		for _, g in ipairs(PlayerGui:GetDescendants()) do
			if (g:IsA("TextLabel") or g:IsA("TextButton")) and not isMine(g) and isCashName(g.Name) then
				Cash.labels[#Cash.labels + 1] = g
			end
		end
	end
	for _, g in ipairs(Cash.labels) do
		if g.Parent then
			local v = parseNumber(g.Text)
			if v then out[#out + 1] = { src = "label " .. g:GetFullName():sub(-45), value = v, kw = true } end
		end
	end
	return out
end

local function getCash()
	local best
	for _, s in ipairs(cashSources()) do
		if s.kw and (not best or s.value > best) then best = s.value end
	end
	return best -- nil = unknown (features then attempt and let the server validate)
end

------------------------------------------------------------------
-- 9. INTERACTION HELPERS
------------------------------------------------------------------
local function vimClick(x, y)
	if not VIM then return false end
	pcall(function()
		VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
		task.wait(0.03)
		VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
	end)
	return true
end
local function vimKey(code)
	if not VIM then return false end
	pcall(function()
		VIM:SendKeyEvent(true, code, false, game)
		task.wait(0.03)
		VIM:SendKeyEvent(false, code, false, game)
	end)
	return true
end
local function screenCenterClick()
	local vp = Camera.ViewportSize
	return vimClick(vp.X / 2, vp.Y / 2)
end

local function guiCenter(g)
	local sg = g:FindFirstAncestorOfClass("ScreenGui")
	local inset = (sg and sg.IgnoreGuiInset) and Vector2.zero or GuiService:GetGuiInset()
	local p, s = g.AbsolutePosition, g.AbsoluteSize
	return p.X + s.X / 2 + inset.X, p.Y + s.Y / 2 + inset.Y
end

local function clickGui(b)
	if not b or not b.Parent then return false end
	local done = false
	if b:IsA("GuiButton") then
		if HAS.signal then
			for _, sig in ipairs({ "MouseButton1Down", "MouseButton1Click", "Activated", "MouseButton1Up" }) do
				pcall(function() firesignal(b[sig]) end)
			end
			done = true
		elseif HAS.getconn then
			for _, sig in ipairs({ "MouseButton1Click", "Activated" }) do
				pcall(function() for _, c in ipairs(getconnections(b[sig])) do c:Fire() end end)
			end
			done = true
		end
	end
	if not done then
		local x, y = guiCenter(b)
		done = vimClick(x, y)
	end
	return done
end

local function touchPart(part)
	local r = root()
	if not r or not part then return false end
	if HAS.touch then
		pcall(function()
			firetouchinterest(r, part, 0)
			firetouchinterest(r, part, 1)
		end)
		return true
	end
	r.CFrame = part.CFrame * CFrame.new(0, part.Size.Y / 2 + 2.5, 0)
	task.wait(0.15)
	return true
end

local function firePrompt(p)
	if not p or not p.Parent or not p.Enabled then return false end
	local part = getPart(p.Parent)
	if part and distanceTo(part) > math.max(p.MaxActivationDistance - 2, 4) then
		tpNear(part)
		task.wait(0.15)
	end
	pcall(function() p.HoldDuration = 0 end)
	if HAS.prompt then pcall(fireproximityprompt, p)
	else pcall(function() p:InputHoldBegin() task.wait(0.05) p:InputHoldEnd() end) end
	return true
end

local function underNamed(o, top, name)
	local x = o
	while x and x ~= top do
		if x.Name == name then return true end
		x = x.Parent
	end
	return false
end

-- Interact with any target. `skipName` ignores descendants under an object with that name.
local function activate(target, skipName)
	if not target or not target.Parent then return false end
	local did = false
	local function visit(o)
		if skipName and underNamed(o, target, skipName) then return end
		if o:IsA("ProximityPrompt") then did = firePrompt(o) or did
		elseif o:IsA("ClickDetector") then
			if HAS.click then pcall(fireclickdetector, o) did = true end
		elseif o:IsA("TouchTransmitter") then did = touchPart(o.Parent) or did
		elseif o:IsA("GuiButton") then did = clickGui(o) or did end
	end
	visit(target)
	local n = 0
	for _, d in ipairs(target:GetDescendants()) do
		visit(d)
		n += 1
		if n > 200 then break end
	end
	if not did and target:IsA("BasePart") then did = touchPart(target) end
	return did
end

local function pickClosest(list, refPos)
	local best, bd
	for _, o in ipairs(list) do
		local p = getPart(o)
		if p then
			local d = refPos and (p.Position - refPos).Magnitude or distanceTo(p)
			if not bd or d < bd then best, bd = o, d end
		end
	end
	return best
end

local Cache = { spot = nil, spotT = 0 }
local function getTrainingSpot()
	if Cache.spot and Cache.spot.Parent and tick() - Cache.spotT < 3 then return Cache.spot end
	local list, mine = findNamed(CONFIG.Names.TrainingSpot), {}
	for _, o in ipairs(list) do if isMyObject(o) then mine[#mine + 1] = o end end
	Cache.spot = pickClosest(#mine > 0 and mine or list)
	Cache.spotT = tick()
	return Cache.spot
end

------------------------------------------------------------------
-- 10. FEATURES
------------------------------------------------------------------

-------------------- 10.1 AUTO BUY BEST -------------------------
local function extractStat(texts, priceInst)
	local best, bestPri
	for _, t in ipairs(texts) do
		if t.inst ~= priceInst and not t.text:find("%$") then
			local n = parseNumber(t.text)
			if n then
				local low = t.text:lower()
				local pri = (low:find("/s") or low:find("per") or low:find("income") or low:find("earn")
					or low:find("%dx") or low:find("x%d") or low:find("%+")) and 2 or 1
				if not best or pri > bestPri or (pri == bestPri and n > best) then best, bestPri = n, pri end
			end
		end
	end
	return best
end

local function scanShopGui()
	local items, seenRoots = {}, {}
	local vp = Camera.ViewportSize
	for _, g in ipairs(PlayerGui:GetDescendants()) do
		if (g:IsA("TextLabel") or g:IsA("TextButton")) and g.Text:find("%$") and not isMine(g) then
			local cx = g.AbsolutePosition.X + g.AbsoluteSize.X / 2
			if cx < vp.X * CONFIG.ShopLeftFraction and isShown(g) then
				local cost = extractCost(g.Text)
				if cost then
					local rootI, o = g, g.Parent
					for _ = 1, 4 do
						if not o or not o:IsA("GuiObject") then break end
						if o.AbsoluteSize.X > vp.X * 0.45 or o.AbsoluteSize.Y > vp.Y * 0.6 then break end
						rootI = o
						if o:IsA("GuiButton") or o:FindFirstChildWhichIsA("GuiButton", true) then break end
						o = o.Parent
					end
					if not seenRoots[rootI] then
						seenRoots[rootI] = true
						local btn
						if rootI:IsA("GuiButton") then btn = rootI
						else
							for _, d in ipairs(rootI:GetDescendants()) do
								if d:IsA("GuiButton") then
									if not btn then btn = d end
									if matches(d.Name .. (d:IsA("TextButton") and d.Text or ""), { "buy", "purchase" }) then btn = d break end
								end
							end
						end
						if btn then
							items[#items + 1] = { cost = cost, stat = extractStat(collectTexts(rootI), g), buy = function() return clickGui(btn) end }
						end
					end
				end
			end
		end
	end
	return items
end

local function scanShopWorld()
	local items, vp = {}, Camera.ViewportSize
	for p in pairs(Registry.prompts) do
		if p.Parent and p.Enabled and matches(p.ActionText .. " " .. p.ObjectText, { "buy", "purchase" }) then
			local part = getPart(p.Parent)
			if part then
				local sp, on = Camera:WorldToViewportPoint(part.Position)
				if on and sp.X < vp.X * CONFIG.ShopLeftFraction then
					local model = p:FindFirstAncestorOfClass("Model") or p.Parent
					local texts = collectTexts(model, 120)
					local cost = extractCost(p.ObjectText .. " " .. p.ActionText)
					local priceInst
					if not cost then
						for _, t in ipairs(texts) do
							cost = extractCost(t.text)
							if cost then priceInst = t.inst break end
						end
					end
					if cost then items[#items + 1] = { cost = cost, stat = extractStat(texts, priceInst), buy = function() return firePrompt(p) end } end
				end
			end
		end
	end
	return items
end

local function chooseBestPurchase(items, cash)
	local pool = {}
	for _, it in ipairs(items) do if not cash or it.cost <= cash then pool[#pool + 1] = it end end
	table.sort(pool, function(a, b)
		local sa, sb = a.stat or 0, b.stat or 0
		if CONFIG.BuyMode == "Value" then
			local va, vb = sa / math.max(a.cost, 1), sb / math.max(b.cost, 1)
			if va ~= vb then return va > vb end
			return a.cost < b.cost
		end
		if sa ~= sb then return sa > sb end
		return a.cost > b.cost
	end)
	return pool[1], #pool
end

defineFeature("Buy", CONFIG.Intervals.Buy, function()
	local items = scanShopGui()
	if #items == 0 then items = scanShopWorld() end
	if #items == 0 then setStatus("Buy", "No shop items found on the left side") return end
	local cash = getCash()
	local best, affordable = chooseBestPurchase(items, cash)
	if not best then setStatus("Buy", ("%d item(s) seen, none affordable (cash read: %s)"):format(#items, tostring(cash))) return end
	local ok = retry(best.buy, 2, 0.15)
	setStatus("Buy", ("%s (stat %s, cost %s) - %d affordable of %d"):format(ok and "Bought" or "Failed", tostring(best.stat), tostring(best.cost), affordable, #items))
end)

-------------------- 10.2 AUTO FARM : THROW METER ---------------
-- How it works (a learned macro; it never clicks GUI buttons, so it can't hit the popup ad):
--  1. LEARN once: press Learn, throw by hand and stop the meter at a perfect 20.
--     The script records how you START the throw, how you STOP it, and the exact delay between
--     the game's own Throw_MeterStarted signal and your stop.
--  2. AUTO: it replays your start input, waits for the game's Throw_MeterStarted signal, then
--     replays your stop input after the same delay. Repeats forever.
--  Fallback with nothing learned: screen-centre click to start, and an on-screen counting number
--  (if the game has one) to stop at 20.
local function sendRec(rec, down)
    if not rec or not VIM then return false end
    pcall(function()
        if rec.kind == "mouse" then VIM:SendMouseButtonEvent(rec.x, rec.y, rec.btn, down, game, 0)
        else VIM:SendKeyEvent(down, rec.code, false, game) end
    end)
    return true
end
local function tapRec(rec)
    sendRec(rec, true)
    task.wait(0.04)
    sendRec(rec, false)
end

local function describeLearned()
    if not Farm.learnedDelay then return "nothing learned yet" end
    local function d(r)
        if not r then return "default" end
        if r.kind == "mouse" then return ("mouse@%d,%d"):format(math.floor(r.x), math.floor(r.y)) end
        return "key " .. tostring(r.code.Name)
    end
    return ("start: %s%s | stop: %s after %.3fs"):format(d(Farm.startRec), Farm.hold and " (hold)" or "", Farm.hold and "release" or d(Farm.hitRec), Farm.learnedDelay)
end

local function pickStartRec(t0)
    for i = #Farm.recent, 1, -1 do
        local r = Farm.recent[i]
        if r.down and r.t >= t0 - 3 and r.t <= t0 + 0.25 then return r end
    end
    return nil
end

local function learnFromInput(rec)
    local t0 = Farm.learnT0
    if not Farm.learn or not t0 then return end
    local d = rec.t - t0
    if d < 0.35 then return end
    local s = pickStartRec(t0)
    local same = s and s.kind == rec.kind and ((s.kind == "mouse" and s.btn == rec.btn) or (s.kind == "key" and s.code == rec.code))
    local hold
    if rec.down then hold = false
    elseif same then hold = true
    else return end
    Farm.startRec, Farm.hitRec, Farm.hold, Farm.learnedDelay = s, rec, hold, d
    Farm.learn, Farm.learnT0 = false, nil
    setStatus("FarmLearn", "Learned - " .. describeLearned())
    setStatus("Farm", "Learned! Now turn Auto Throw on")
end

local function recordInput(i, down)
    local ut = i.UserInputType
    local rec
    if ut == Enum.UserInputType.MouseButton1 or ut == Enum.UserInputType.MouseButton2 or ut == Enum.UserInputType.Touch then
        local p = UIS:GetMouseLocation()
        if ut == Enum.UserInputType.Touch then p = Vector2.new(i.Position.X, i.Position.Y + GuiService:GetGuiInset().Y) end
        rec = { t = tick(), kind = "mouse", btn = (ut == Enum.UserInputType.MouseButton2) and 1 or 0, x = p.X, y = p.Y, down = down }
    elseif ut == Enum.UserInputType.Keyboard then
        rec = { t = tick(), kind = "key", code = i.KeyCode, down = down }
    else
        return
    end
    Farm.recent[#Farm.recent + 1] = rec
    if #Farm.recent > 30 then table.remove(Farm.recent, 1) end
    learnFromInput(rec)
end
track(UIS.InputBegan:Connect(function(i) recordInput(i, true) end))
track(UIS.InputEnded:Connect(function(i) recordInput(i, false) end))

local function sendStart()
    if Farm.startRec then
        if Farm.hold then sendRec(Farm.startRec, true) else tapRec(Farm.startRec) end
        return
    end
    local mode = CONFIG.StartInput
    if mode == "None" then return end
    if mode == "Space" then vimKey(Enum.KeyCode.Space) return end
    if mode == "E" then vimKey(Enum.KeyCode.E) return end
    screenCenterClick()
end

local function sendHit()
    if Farm.hitRec then
        if Farm.hold then sendRec(Farm.startRec, false) else tapRec(Farm.hitRec) end
        return
    end
    local mode = CONFIG.HitInput
    if mode == "Space" then vimKey(Enum.KeyCode.Space) return end
    if mode == "E" then vimKey(Enum.KeyCode.E) return end
    screenCenterClick()
end

-- Every throw begins at this exact spot, wherever you were before.
local THROW_SPOT = CFrame.new(0, 5.77166653, -45, 1, 0, -0, -0, 1, -0, 0, 0, 1)

local function startThrow()
    resetMeter()
    Farm.lastStart = tick()
    Farm.watchUntil = tick() + CONFIG.WatchWindow
    task.spawn(function()
        withLock("Farm", function()
            local r = root()
            if r then
                r.CFrame = THROW_SPOT
                r.AssemblyLinearVelocity = Vector3.zero
            end
            task.wait(0.15)
        end)
        sendStart()
    end)
end

-- Hides the AutoThrow popup so nothing can click it; restored on disable/unload.
local function hideAds()
    for _, g in ipairs(PlayerGui:GetChildren()) do
        if g:IsA("ScreenGui") and not isMine(g) and g.Enabled and g.Name:lower():find("autothrow", 1, true) then
            g.Enabled = false
            Farm.adHidden[g] = true
        end
    end
end

local function farmReleaseAndRestore()
    if Farm.hold and Farm.startRec then sendRec(Farm.startRec, false) end
    for g in pairs(Farm.adHidden) do pcall(function() g.Enabled = true end) end
    Farm.adHidden = {}
end

-- Fallback only: finds an on-screen number that counts upward after a throw starts.
local function numericScan()
    local now = {}
    for _, d in ipairs(PlayerGui:GetDescendants()) do
        if d:IsA("TextLabel") and not isMine(d) and d.Visible then
            local t = stripTags(d.Text)
            local num = t:match("^%s*([%d%.]+)%s*$") or t:match("^%s*([%d%.]+)%s*/%s*%d+%s*$")
            if num and tonumber(num) and isShown(d) then now[d] = tonumber(num) end
        end
    end
    local bestD, bestN
    for d, v in pairs(now) do
        local prev = Farm.snap[d]
        if prev and v ~= prev then
            local c = Farm.cand[d] or { n = 0, up = 0 }
            c.n += 1
            if v > prev then c.up += 1 end
            Farm.cand[d] = c
            if c.n >= 5 and c.up >= c.n * 0.8 and (not bestN or c.n > bestN) then bestD, bestN = d, c.n end
        end
    end
    Farm.snap = now
    if bestD then
        Farm.tracked = bestD
        if not Farm.meterActive then Farm.meterActive, Farm.t0 = true, tick() end
    end
end

track(RunService.Heartbeat:Connect(function(dt)
    local f = Features.Farm
    if not f or not f.enabled or Farm.learn then return end
    local now = tick()
    local useTimer = Farm.learnedDelay ~= nil

    if not useTimer and not Farm.tracked and (now < Farm.watchUntil or Farm.meterActive) then
        Farm.scanAcc += dt
        if Farm.scanAcc >= 0.1 then
            Farm.scanAcc = 0
            pcall(numericScan)
        end
    end
    if Farm.tracked and not Farm.tracked.Parent then Farm.tracked = nil end

    local hitNow = false
    if Farm.meterActive and not Farm.hitDone then
        if useTimer then
            if Farm.t0 and now + dt * 0.5 >= Farm.t0 + Farm.learnedDelay - CONFIG.HitLead then hitNow = true end
        elseif Farm.tracked then
            local v = tonumber(stripTags(Farm.tracked.Text):match("[%d%.]+"))
            if v then
                if Farm.prevV and now > Farm.prevT then
                    Farm.vel = Farm.vel * 0.6 + ((v - Farm.prevV) / (now - Farm.prevT)) * 0.4
                end
                Farm.prevV, Farm.prevT = v, now
                if v + Farm.vel * 0.05 >= CONFIG.MinigameTarget then hitNow = true end
            end
        end
    end

    if hitNow and now - Farm.lastHit > 0.5 then
        Farm.hitDone, Farm.lastHit = true, now
        Farm.throws += 1
        task.spawn(sendHit)
    end
end))

defineFeature("Farm", CONFIG.Intervals.Farm, function()
    local now = tick()
    if CONFIG.HideAd then hideAds() end
    if Farm.learn then
        setStatus("Farm", Farm.learnT0 and "LEARN: now stop the meter at a perfect 20" or "LEARN: start a throw by hand, then stop it at 20")
        return
    end
    if Farm.meterActive then
        if Farm.t0 and now - Farm.t0 > 12 then resetMeter() end
        if Farm.hitDone and now - Farm.lastHit > 2.5 then resetMeter() end
        setStatus("Farm", ("Meter running | throws: %d"):format(Farm.throws))
        return
    end
    if Farm.hold and Farm.startRec and now - Farm.lastStart > CONFIG.WatchWindow then sendRec(Farm.startRec, false) end
    if now - math.max(Farm.lastStart, Farm.lastHit) >= CONFIG.ThrowRestart then
        startThrow()
        setStatus("Farm", "Starting throw...")
    else
        setStatus("Farm", ("Waiting for meter (%s) | throws: %d"):format(Farm.learnedDelay and "learned timing" or "nothing learned - press Learn", Farm.throws))
    end
end)

-------------------- 10.3 AUTO PLACE BEST (EQUIP BEST) ----------
local Place = { last = 0 }
defineFeature("Place", CONFIG.Intervals.Place, function()
	if tick() - Place.last < CONFIG.PlaceEvery then return end
	Place.last = tick()
	local btn = findGuiButtonByText({ "equip best", "equipbest", "equip all" })
	if btn then
		clickGui(btn)
		setStatus("Place", "Pressed the Equip Best button")
		return
	end
	if fireRemote("Plot_EquipBest", Spy.last["Plot_EquipBest"]) then
		setStatus("Place", "Fired Plot_EquipBest" .. (Spy.last["Plot_EquipBest"] and " (learned args)" or ""))
	else
		setStatus("Place", "No Equip Best button or remote found")
	end
end)

-------------------- 10.4 AUTO STRENGTH / AFK -------------------
-- UpgradeButton sits INSIDE TrainingSpot, so it is explicitly skipped here.
defineFeature("Train", CONFIG.Intervals.Train, function()
	if Features.Farm.enabled then setStatus("Train", "Paused while Auto Throw is running") return end
	local spot = getTrainingSpot()
	if not spot then setStatus("Train", "TrainingSpot not found") return end
	local ok = withLock("Train", function()
		local part = getPart(spot)
		if part and distanceTo(part) > 8 then
			tpNear(part)
			task.wait(0.2)
		end
		if part then touchPart(part) end
		activate(spot, CONFIG.Names.UpgradeButton)
		setStatus("Train", "Training on TrainingSpot")
	end)
	if not ok then setStatus("Train", "Waiting for another feature to finish") end
end)

-------------------- 10.5 AUTO UPGRADE --------------------------
local function upgradeInfo(btn)
	local texts = collectTexts(btn, 80)
	local parent = btn.Parent
	if parent and parent:IsA("Model") then
		for _, t in ipairs(collectTexts(parent, 120)) do texts[#texts + 1] = t end
	end
	local cost, gain
	for _, t in ipairs(texts) do
		cost = cost or extractCost(t.text)
		if not gain and (t.text:find("%+") or t.text:lower():find("strength") or t.text:find("%dx")) and not t.text:find("%$") then
			gain = parseNumber(t.text)
		end
	end
	return cost, gain
end

defineFeature("Upgrade", CONFIG.Intervals.Upgrade, function()
	local list = findNamed(CONFIG.Names.UpgradeButton)
	if #list == 0 then setStatus("Upgrade", "UpgradeButton not found") return end
	local mine = {}
	local lpp = localProps()
    for _, b in ipairs(list) do if lpp and b:IsDescendantOf(lpp) then mine[#mine + 1] = b end end
    if #mine == 0 then
        for _, b in ipairs(list) do if isMyObject(b) then mine[#mine + 1] = b end end
    end
	if #mine == 0 then
		local sp = getTrainingSpot()
		local spp = sp and getPart(sp)
		for _, b in ipairs(list) do
			local part = getPart(b)
			if part and spp and (part.Position - spp.Position).Magnitude < 60 then mine[#mine + 1] = b end
		end
	end
	if #mine == 0 then setStatus("Upgrade", "No UpgradeButton belongs to you") return end

	local bought, lastCost = 0, nil
	for _ = 1, 3 do
		local cash, cands = getCash(), {}
		for _, b in ipairs(mine) do
			local cost, gain = upgradeInfo(b)
			lastCost = cost or lastCost
			if not cash or not cost or cost <= cash then cands[#cands + 1] = { b = b, cost = cost, gain = gain } end
		end
		table.sort(cands, function(a, b)
			local ga, gb = a.gain or 0, b.gain or 0
			if ga ~= gb then return ga > gb end
			return (a.cost or 0) < (b.cost or 0)
		end)
		local top = cands[1]
		if not top then break end
		local ok = withLock("Upgrade", function()
			local part = getPart(top.b)
			if part and distanceTo(part) > 30 then tpNear(part) task.wait(0.15) end
			activate(top.b)
		end)
		if not ok then break end
		bought += 1
		task.wait(0.25)
	end
	setStatus("Upgrade", ("%d attempt(s) | next cost %s | cash read %s"):format(bought, tostring(lastCost), tostring(getCash())))
end)

-------------------- 10.6 AUTO BOOST (2x / 3x) ------------------
-- Three routes, all active together:
--  1. On-screen 2x/3x buttons or icons -> clicked (3x first)
--  2. The game's Training_Bonus offer -> answered with Training_TapBonus using the args you
--     taught it (tap one manually once) or, failing that, the offer's own args
--  3. 2x/3x/bonus objects in the world around the bar -> touched / prompted
local lastBoost = setmetatable({}, { __mode = "k" })

local function scanBonusGui()
	local out = {}
	for _, g in ipairs(PlayerGui:GetDescendants()) do
		if g:IsA("GuiObject") and not isMine(g) and g.Visible then
			local txt = g.Name:lower()
			if g:IsA("TextLabel") or g:IsA("TextButton") then txt ..= " " .. stripTags(g.Text):lower() end
			if (txt:find("[23]x") or txt:find("x[23]")) and isShown(g) then
				local btn = g:IsA("GuiButton") and g or g:FindFirstAncestorWhichIsA("GuiButton") or g:FindFirstChildWhichIsA("GuiButton", true)
				if btn or matches(g.Name, { "bonus", "boost", "tap" }) then
					out[#out + 1] = { obj = g, btn = btn, mult = (txt:find("3x") or txt:find("x3")) and 3 or 2 }
				end
			end
		end
	end
	table.sort(out, function(a, b) return a.mult > b.mult end)
	return out
end

local function boostVisible(b)
	if b:GetAttribute("Available") == false or b:GetAttribute("Active") == false then return false end
	if b:IsA("BasePart") then return b.Transparency < 0.9 end
	for _, d in ipairs(b:GetDescendants()) do
		if d:IsA("BasePart") and d.Transparency < 0.9 then return true end
	end
	return false
end

defineFeature("Boost", CONFIG.Intervals.Boost, function()
	-- 1. GUI
	for _, e in ipairs(scanBonusGui()) do
		if tick() - (lastBoost[e.obj] or 0) > 0.4 then
			lastBoost[e.obj] = tick()
			if e.btn then clickGui(e.btn) else local x, y = guiCenter(e.obj) vimClick(x, y) end
			setStatus("Boost", ("Clicked on-screen %dx bonus"):format(e.mult))
			return
		end
	end

	-- 2. Remote offer
	local offer = Boost.offer
	if offer and not offer.handled and tick() - offer.t < 8 then
		offer.handled = true
		local args = Spy.last["Training_TapBonus"] or offer.args
		local ok = fireRemote("Training_TapBonus", args)
		setStatus("Boost", ok and ("Answered Training_Bonus offer (%s)"):format(Spy.last["Training_TapBonus"] and "learned args" or "offer args") or "Training_TapBonus remote not found")
		return
	end
	if CONFIG.TapSpam and Spy.last["Training_TapBonus"] and tick() - Boost.lastTap > 0.5 then
		Boost.lastTap = tick()
		fireRemote("Training_TapBonus", Spy.last["Training_TapBonus"])
		setStatus("Boost", "Tap spam (learned args)")
		return
	end

	-- 3. World objects
	local spot = getTrainingSpot()
	local sp = spot and getPart(spot)
	local list = {}
	for b in pairs(Registry.boosts) do
		if b.Parent then
			local part = getPart(b)
			if part and boostVisible(b) and (not sp or (part.Position - sp.Position).Magnitude <= CONFIG.BoostRadius) then
				local low = b.Name:lower()
				list[#list + 1] = { inst = b, part = part, mult = (low:find("3x") or low:find("x3")) and 3 or 2, d = distanceTo(part) }
			end
		end
	end
	table.sort(list, function(a, b)
		if a.mult ~= b.mult then return a.mult > b.mult end
		return a.d < b.d
	end)
	for _, e in ipairs(list) do
		if tick() - (lastBoost[e.inst] or 0) > 2 then
			lastBoost[e.inst] = tick()
			withLock("Boost", function()
				local r = root()
				local back = r and r.CFrame
				activate(e.inst)
				task.wait(0.4)
				if e.inst.Parent and boostVisible(e.inst) then
					tpNear(e.part)
					task.wait(0.35)
					if r and back then r.CFrame = back end
				end
			end)
			setStatus("Boost", ("Collected %dx boost (%s)"):format(e.mult, e.inst.Name))
			return
		end
	end
	setStatus("Boost", offer and "Waiting for next bonus offer" or "Waiting for a bonus (none seen yet)")
end)

-------------------- 10.7 ANTI-AFK ------------------------------
track(LP.Idled:Connect(function()
	if Features.AntiAfk and Features.AntiAfk.enabled then
		pcall(function()
			VirtualUser:CaptureController()
			VirtualUser:ClickButton2(Vector2.new())
		end)
	end
end))
defineFeature("AntiAfk", CONFIG.Intervals.AntiAfk, function() setStatus("AntiAfk", "Active") end)

------------------------------------------------------------------
-- 11. SCHEDULER (error handling, retry, exponential backoff)
------------------------------------------------------------------
for key, f in pairs(Features) do
	task.spawn(function()
		while Running do
			if f.enabled then
				if not Registry.ready then
					setStatus(key, "Indexing the game world...")
					task.wait(0.5)
				else
					local ok, err = pcall(f.fn)
					if ok then f.errors = 0
					else
						f.errors += 1
						setStatus(key, ("Error (retry %d): %s"):format(f.errors, tostring(err):sub(1, 70)))
						log(key, err)
					end
					task.wait((CONFIG.Intervals[key] or f.interval) * math.min(1 + f.errors, 8))
				end
			else
				task.wait(0.3)
			end
		end
	end)
end

task.spawn(function()
	while Running do
		pcall(refreshPlot)
		pcall(function() setStatus("Cash", "Cash read: " .. tostring(getCash())) end)
		task.wait(3)
	end
end)

------------------------------------------------------------------
-- 13. GUI
------------------------------------------------------------------
local THEME = {
	bg = Color3.fromRGB(20, 22, 30), panel = Color3.fromRGB(30, 33, 45), accent = Color3.fromRGB(99, 102, 241),
	on = Color3.fromRGB(52, 211, 153), off = Color3.fromRGB(70, 74, 92), text = Color3.fromRGB(236, 239, 246),
	sub = Color3.fromRGB(150, 156, 176), danger = Color3.fromRGB(239, 68, 68),
}

local function make(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props or {}) do o[k] = v end
	o.Parent = parent
	return o
end
local function corner(o, r) return make("UICorner", { CornerRadius = UDim.new(0, r or 8) }, o) end

local function guiParent()
	if typeof(gethui) == "function" then
		local ok, r = pcall(gethui)
		if ok and r then return r end
	end
	local ok, cg = pcall(function() return game:GetService("CoreGui") end)
	if ok and cg then return cg end
	return PlayerGui
end

local gui = make("ScreenGui", { Name = "vbecded", ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 999 }, guiParent())
UI.gui = gui

local FULL, MINI = UDim2.fromOffset(560, 380), UDim2.fromOffset(560, 40)
local main = make("Frame", { Size = FULL, Position = UDim2.new(0.5, -280, 0.5, -190), BackgroundColor3 = THEME.bg, BorderSizePixel = 0, ClipsDescendants = true }, gui)
corner(main, 12)
make("UIStroke", { Color = THEME.accent, Thickness = 1, Transparency = 0.5 }, main)

local top = make("Frame", { Size = UDim2.new(1, 0, 0, 40), BackgroundColor3 = THEME.panel, BorderSizePixel = 0 }, main)
make("TextLabel", { Text = "  vbecded @zctxil", Font = Enum.Font.GothamBold, TextSize = 16, TextColor3 = THEME.text, TextXAlignment = Enum.TextXAlignment.Left, BackgroundTransparency = 1, Size = UDim2.new(1, -90, 1, 0) }, top)
local minBtn = make("TextButton", { Text = "-", Font = Enum.Font.GothamBold, TextSize = 20, TextColor3 = THEME.text, BackgroundColor3 = THEME.off, Size = UDim2.fromOffset(28, 24), Position = UDim2.new(1, -68, 0.5, -12) }, top)
corner(minBtn, 6)
local closeBtn = make("TextButton", { Text = "X", Font = Enum.Font.GothamBold, TextSize = 14, TextColor3 = THEME.text, BackgroundColor3 = THEME.danger, Size = UDim2.fromOffset(28, 24), Position = UDim2.new(1, -34, 0.5, -12) }, top)
corner(closeBtn, 6)

local body = make("Frame", { Position = UDim2.new(0, 0, 0, 40), Size = UDim2.new(1, 0, 1, -40), BackgroundTransparency = 1 }, main)
local sidebar = make("Frame", { Size = UDim2.new(0, 140, 1, 0), BackgroundColor3 = THEME.panel, BorderSizePixel = 0 }, body)
make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, sidebar)
make("UIPadding", { PaddingTop = UDim.new(0, 8), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, sidebar)
local pagesHolder = make("Frame", { Position = UDim2.new(0, 148, 0, 0), Size = UDim2.new(1, -156, 1, 0), BackgroundTransparency = 1 }, body)

do
	local dragging, startPos, startMouse
	track(top.InputBegan:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
			dragging, startMouse, startPos = true, i.Position, main.Position
			i.Changed:Connect(function() if i.UserInputState == Enum.UserInputState.End then dragging = false end end)
		end
	end))
	track(UIS.InputChanged:Connect(function(i)
		if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
			local d = i.Position - startMouse
			main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end))
end

local minimized = false
minBtn.MouseButton1Click:Connect(function()
	minimized = not minimized
	body.Visible = not minimized
	TweenService:Create(main, TweenInfo.new(0.2), { Size = minimized and MINI or FULL }):Play()
end)
track(UIS.InputBegan:Connect(function(i, gp)
	if not gp and i.KeyCode == Enum.KeyCode.RightShift then gui.Enabled = not gui.Enabled end
end))

local tabs, tabButtons = {}, {}
local function selectTab(name)
	for n, p in pairs(tabs) do p.Visible = (n == name) end
	for n, b in pairs(tabButtons) do b.BackgroundColor3 = (n == name) and THEME.accent or THEME.bg end
end
local function newTab(name, order)
	local b = make("TextButton", { Text = name, Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = THEME.text, BackgroundColor3 = THEME.bg, Size = UDim2.new(1, 0, 0, 34), LayoutOrder = order, AutoButtonColor = false }, sidebar)
	corner(b, 8)
	local page = make("ScrollingFrame", { Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Visible = false }, pagesHolder)
	make("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, page)
	make("UIPadding", { PaddingTop = UDim.new(0, 8), PaddingRight = UDim.new(0, 6) }, page)
	tabs[name], tabButtons[name] = page, b
	b.MouseButton1Click:Connect(function() selectTab(name) end)
	return page
end

local function row(page, h)
	local f = make("Frame", { Size = UDim2.new(1, -4, 0, h or 58), BackgroundColor3 = THEME.panel, BorderSizePixel = 0 }, page)
	corner(f, 8)
	return f
end
local function lbl(parent, text, size, color, pos, sz, font)
	return make("TextLabel", { Text = text, Font = font or Enum.Font.Gotham, TextSize = size, TextColor3 = color, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, TextWrapped = true, BackgroundTransparency = 1, Position = pos, Size = sz }, parent)
end

local function addSwitch(page, id, title, desc, get, set)
	local f = row(page, 58)
	lbl(f, title, 14, THEME.text, UDim2.fromOffset(12, 8), UDim2.new(1, -80, 0, 18), Enum.Font.GothamBold)
	lbl(f, desc, 11, THEME.sub, UDim2.fromOffset(12, 28), UDim2.new(1, -80, 0, 26))
	local sw = make("TextButton", { Text = "", Size = UDim2.fromOffset(46, 24), Position = UDim2.new(1, -58, 0.5, -12), BackgroundColor3 = THEME.off, AutoButtonColor = false }, f)
	corner(sw, 12)
	local knob = make("Frame", { Size = UDim2.fromOffset(18, 18), Position = UDim2.fromOffset(3, 3), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, sw)
	corner(knob, 9)
	UI.refresh[id] = function()
		local on = get()
		TweenService:Create(sw, TweenInfo.new(0.15), { BackgroundColor3 = on and THEME.on or THEME.off }):Play()
		TweenService:Create(knob, TweenInfo.new(0.15), { Position = UDim2.fromOffset(on and 25 or 3, 3) }):Play()
	end
	sw.MouseButton1Click:Connect(function() set(not get()) UI.refresh[id]() end)
	UI.refresh[id]()
end

local function setEnabled(key, v)
	Features[key].enabled = v
	Features[key].errors = 0
	setStatus(key, v and "Starting..." or "Off")
	if key == "Farm" then
        if v then resetMeter() Farm.lastStart = 0 else farmReleaseAndRestore() end
    end
	if UI.refresh[key] then UI.refresh[key]() end
end

local function addFeatureToggle(page, key, title, desc)
	addSwitch(page, key, title, desc, function() return Features[key].enabled end, function(v) setEnabled(key, v) end)
end
local function addStatus(page, key, text)
	local f = row(page, 34)
	UI.status[key] = lbl(f, text or "Off", 12, THEME.sub, UDim2.fromOffset(12, 8), UDim2.new(1, -24, 0, 22))
end
local function addCycle(page, title, options, get, set)
	local f = row(page, 40)
	lbl(f, title, 13, THEME.text, UDim2.fromOffset(12, 11), UDim2.new(1, -150, 0, 18), Enum.Font.GothamMedium)
	local b = make("TextButton", { Text = get(), Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = THEME.text, BackgroundColor3 = THEME.accent, Size = UDim2.fromOffset(120, 26), Position = UDim2.new(1, -132, 0.5, -13) }, f)
	corner(b, 6)
	b.MouseButton1Click:Connect(function()
		local idx = table.find(options, get()) or 0
		set(options[(idx % #options) + 1])
		b.Text = get()
	end)
end
local function addAction(page, title, desc, text, cb, color)
	local f = row(page, 52)
	lbl(f, title, 13, THEME.text, UDim2.fromOffset(12, 7), UDim2.new(1, -150, 0, 18), Enum.Font.GothamBold)
	lbl(f, desc, 11, THEME.sub, UDim2.fromOffset(12, 26), UDim2.new(1, -150, 0, 24))
	local b = make("TextButton", { Text = text, Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = THEME.text, BackgroundColor3 = color or THEME.accent, Size = UDim2.fromOffset(120, 28), Position = UDim2.new(1, -132, 0.5, -14) }, f)
	corner(b, 6)
	b.MouseButton1Click:Connect(cb)
end

local pBuy   = newTab("Auto Buy Best", 1)
local pFarm  = newTab("Auto Farm", 2)
local pPlace = newTab("Auto Place Best", 3)
local pTrain = newTab("Strength / AFK", 4)
local pUpg   = newTab("Auto Upgrade", 5)
local pSet   = newTab("Settings", 6)

addFeatureToggle(pBuy, "Buy", "Auto Buy Best", "Reads left-side shop items, buys the best one you can afford.")
addStatus(pBuy, "Buy")
addCycle(pBuy, "Best means", { "Stat", "Value" }, function() return CONFIG.BuyMode end, function(v) CONFIG.BuyMode = v end)

addFeatureToggle(pFarm, "Farm", "Auto Throw (perfect 20)", "Replays your learned throw: same start, same stop timing, repeated.")
addStatus(pFarm, "Farm")
addStatus(pFarm, "FarmLearn", "Nothing learned yet - press Learn first")
addAction(pFarm, "1. Learn perfect throw", "Press, then do ONE throw by hand and stop it at a perfect 20.", "Learn", function()
    resetMeter()
    Farm.learn, Farm.learnT0 = true, nil
    setStatus("Farm", "LEARN: start a throw by hand, then stop it at 20")
end)
addAction(pFarm, "Hit earlier (-0.01s)", "Fine-tune if you land at 19.", "-0.01s", function()
    if Farm.learnedDelay then
        Farm.learnedDelay = math.max(0.05, Farm.learnedDelay - 0.01)
        setStatus("FarmLearn", "Tuned - " .. describeLearned())
    else setStatus("FarmLearn", "Nothing learned yet") end
end)
addAction(pFarm, "Hit later (+0.01s)", "Fine-tune if you overshoot.", "+0.01s", function()
    if Farm.learnedDelay then
        Farm.learnedDelay += 0.01
        setStatus("FarmLearn", "Tuned - " .. describeLearned())
    else setStatus("FarmLearn", "Nothing learned yet") end
end)
addSwitch(pFarm, "hidead", "Hide AutoThrow popup", "Hides the AutoThrow ad window. Turn off if the meter disappears.", function() return CONFIG.HideAd end, function(v)
    CONFIG.HideAd = v
    if not v then farmReleaseAndRestore() end
end)
addCycle(pFarm, "Fallback start", { "Auto", "Click", "Space", "E", "None" }, function() return CONFIG.StartInput end, function(v) CONFIG.StartInput = v end)
addCycle(pFarm, "Fallback stop", { "Click", "Space", "E" }, function() return CONFIG.HitInput end, function(v) CONFIG.HitInput = v end)

addFeatureToggle(pPlace, "Place", "Auto Place Best", "Presses the game's own Equip Best so your top animals are placed.")
addStatus(pPlace, "Place")

addFeatureToggle(pTrain, "Train", "Auto Strength / AFK", "Stays on TrainingSpot and keeps training. Anti-AFK is built in.")
addStatus(pTrain, "Train")
addFeatureToggle(pTrain, "Boost", "Auto 2x / 3x Boost", "Clicks 2x/3x bonuses on screen and answers the game's bonus offers.")
addStatus(pTrain, "Boost")
addSwitch(pTrain, "tapspam", "Tap spam (learned)", "After you tap a bonus once by hand, repeat that tap automatically.", function() return CONFIG.TapSpam end, function(v) CONFIG.TapSpam = v end)

addFeatureToggle(pUpg, "Upgrade", "Auto Upgrade Training Bar", "Buys your UpgradeButton upgrades whenever you can afford them.")
addStatus(pUpg, "Upgrade")

addStatus(pSet, "Plot", "Plot: scanning...")
addStatus(pSet, "Cash", "Cash read: ...")
addFeatureToggle(pSet, "AntiAfk", "Anti-AFK", "Prevents the idle kick.")
addStatus(pSet, "AntiAfk")
addAction(pSet, "Rescan my plot", "Re-detect which plot belongs to you.", "Rescan", function() refreshPlot(true) end)
addAction(pSet, "Unload script", "Stops everything and removes the GUI. RightShift hides/shows it.", "Unload", function() env.__PlotHubUnload() end, THEME.danger)

selectTab("Auto Buy Best")

------------------------------------------------------------------
-- 14. START / UNLOAD
------------------------------------------------------------------
local function unload()
	Running = false
	for _, f in pairs(Features) do f.enabled = false end
	env.__PlotHubRecord = nil
    pcall(farmReleaseAndRestore)
	for _, c in ipairs(Conns) do pcall(function() c:Disconnect() end) end
	for _, c in ipairs(Plot.conns) do pcall(function() c:Disconnect() end) end
	if gui then gui:Destroy() end
	env.__PlotHubUnload = nil
end
closeBtn.MouseButton1Click:Connect(unload)
env.__PlotHubUnload = unload

installSpy()
hookIncoming()
setEnabled("AntiAfk", true)
for _, k in ipairs({ "Buy", "Farm", "Place", "Train", "Boost", "Upgrade" }) do setStatus(k, "Off") end

]==])
if not fn then error(e) end
fn()
end)
if not ok then warn("vbecded @zctxil failed to load: " .. tostring(err)) end
