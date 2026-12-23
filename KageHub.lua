--[[ KAGE HUB
     Contrato (Kagemura) + Boss / Mamute
]]
((getgenv and getgenv()) or _G).KHUB_MOBILE = nil
local function ContractModule(API, S)
    local MOVE_MODE, FLY_SPEED, FLY_HEIGHT, ANTI_STUN, LOOT_BAGS = "hybrid", 70, 2.5, true, true
    local NO_FIGHT = false -- "sem combate": nunca para pra matar maldicao, so pega o objetivo
    local SEARCH_RADIUS = 60
    local DEBUG       = true
    local VEIL_WORDS  = {"véu","veu","veil","clear this side","limpe este lado","holds you in","te mantém preso"}
    local CAR_WORDS   = {"leaves in","sai em"}
    local function refreshCfg()
        MOVE_MODE = S.c_move or "hybrid"
        FLY_SPEED = S.c_speed or 70
        FLY_HEIGHT = (MOVE_MODE == "walk") and 0 or 2.5
        ANTI_STUN = S.antistun ~= false
        LOOT_BAGS = true
        NO_FIGHT = S.c_nofight == true
    end
    refreshCfg()
    local Players = game:GetService("Players")
    local RS      = game:GetService("ReplicatedStorage")
    local RunS    = game:GetService("RunService")
    local UIS     = game:GetService("UserInputService")
    local PFS     = game:GetService("PathfindingService")
    local VIM     = game:GetService("VirtualInputManager")
    local pl      = Players.LocalPlayer

    local env = (getgenv and getgenv()) or _G
    -- nome de carro aprendido pelo chute antigo (podia ser um carro qualquer da cidade): esquece
    if S.c_carscan ~= true then env.KAGE_CARNAME = nil end

    local alive, running = true, false
    local conns = {}
    local function C(c) conns[#conns+1] = c return c end

    ---------------- REMOTES ----------------
    local Titan   = RS:WaitForChild("Titan")
    local Remotes = Titan:WaitForChild("Remotes")
    local function fire(name, ...)
        local r = Remotes:FindFirstChild(name)
        if r then pcall(r.FireServer, r, ...) end
    end

    ---------------- PIN (objetivo) ----------------
    env.KAGE_PIN = env.KAGE_PIN or {}
    if not env.KAGE_HOOK17 and hookmetamethod and getnamecallmethod then
        env.KAGE_HOOK17 = true
        local old
        old = hookmetamethod(game, "__namecall", function(self, ...)
            if getnamecallmethod() == "FireServer" and typeof(self) == "Instance" and self.Name == "MissionAction" then
                local a = {...}
                if a[1] == "route" and typeof(a[3]) == "Vector3" then
                    local P = env.KAGE_PIN
                    P.kind = tostring(a[2]); P.pos = a[3]; P.t = os.clock()
                end
            end
            return old(self, ...)
        end)
    end
    -- reserva: le o marcador do objetivo na tela (MissionMarkers)
    local function pinFromGui()
        local pg = pl:FindFirstChild("PlayerGui")
        local mm = pg and pg:FindFirstChild("MissionMarkers")
        if not mm then return nil end
        for _, o in ipairs(mm:GetDescendants()) do
            if o:IsA("BillboardGui") then
                local a = o.Adornee or o.Parent
                if a and a:IsA("BasePart") then return a.Position end
                if a and a:IsA("Attachment") then return a.WorldPosition end
            end
        end
        for _, o in ipairs(mm:GetDescendants()) do
            if o:IsA("Vector3Value") then return o.Value end
            local v = o:GetAttribute("Position") or o:GetAttribute("Pos") or o:GetAttribute("World")
            if typeof(v) == "Vector3" then return v end
        end
    end
    local function pin(maxAge)
        local P = env.KAGE_PIN
        if P.pos and P.t and os.clock() - P.t <= (maxAge or 12) then return P end
        local g = pinFromGui()
        if g then
            P.pos = g; P.t = os.clock(); P.kind = P.kind or "item_search"
            return P
        end
    end

    local function status(s)
        API.status("contract", s)
    end

    ---------------- PERSONAGEM ----------------
    local function char() return pl.Character end
    local function hrp() local c = char() return c and c:FindFirstChild("HumanoidRootPart") end
    local function hum() local c = char() return c and c:FindFirstChildOfClass("Humanoid") end
    local function myPos() local r = hrp() return r and r.Position end

    ---------------- VEU ----------------
    local veilAt = 0
    local function isVeilText(t)
        t = tostring(t or ""):lower()
        for _, w in ipairs(VEIL_WORDS) do if t:find(w, 1, true) then return true end end
        return false
    end
    C(pl:WaitForChild("PlayerGui").DescendantAdded:Connect(function(o)
        if o:IsA("TextLabel") then
            task.defer(function() if o.Parent and isVeilText(o.Text) then veilAt = os.clock() end end)
            local c; c = o:GetPropertyChangedSignal("Text"):Connect(function()
                if isVeilText(o.Text) then veilAt = os.clock() end
            end)
            task.delay(8, function() if c then c:Disconnect() end end)
        end
    end))

    local veilSeen = {}
    task.spawn(function()
        while alive do
            task.wait(0.7)
            if running then
                local now = {}
                for _, o in ipairs(pl.PlayerGui:GetDescendants()) do
                    if o:IsA("TextLabel") and o.Visible and o.Text ~= "" and o.TextTransparency < 0.9 and isVeilText(o.Text) then
                        local sg = o:FindFirstAncestorWhichIsA("ScreenGui")
                        if not sg or sg.Enabled then
                            now[o] = true
                            if not veilSeen[o] then veilAt = os.clock() end
                        end
                    end
                end
                veilSeen = now
            end
        end
    end)

    ---------------- VOO + NOCLIP ----------------
    -- MOVE_MODE "walk" = anda como player normal (correndo com Shift) pelo caminho:
    --   o servidor sempre sabe onde voce esta -> portas e itens funcionam de primeira.
    -- MOVE_MODE "fly"  = voo rapido com noclip (pode dessincronizar com o servidor).
    local flying = false
    local bv, bg
    local sprinting = false
    local function sprint(on)
        if on == sprinting then return end
        sprinting = on
        pcall(function() VIM:SendKeyEvent(on, Enum.KeyCode.LeftShift, false, game) end)
    end
    -- confere se esta correndo de verdade; se nao, aperta Shift de novo
    local lastSprintFix = 0
    local function keepSprint()
        sprint(true)
        local h = hum()
        if h and h.MoveDirection.Magnitude > 0.1 and h.WalkSpeed <= 16.5 and os.clock() - lastSprintFix > 1 then
            lastSprintFix = os.clock()
            pcall(function()
                VIM:SendKeyEvent(false, Enum.KeyCode.LeftShift, false, game)
                task.wait(0.05)
                VIM:SendKeyEvent(true, Enum.KeyCode.LeftShift, false, game)
            end)
        end
    end
    local function ensureFly()
        local r = hrp(); if not r then return false end
        if MOVE_MODE == "walk" then return true end
        if not bv or bv.Parent ~= r then
            if bv then pcall(function() bv:Destroy() end) end
            bv = Instance.new("BodyVelocity"); bv.Name = "KageFlyV"
            bv.MaxForce = Vector3.new(1e9, 1e9, 1e9); bv.Velocity = Vector3.zero; bv.Parent = r
        end
        if not bg or bg.Parent ~= r then
            if bg then pcall(function() bg:Destroy() end) end
            bg = Instance.new("BodyGyro"); bg.Name = "KageFlyG"
            bg.MaxTorque = Vector3.new(1e9, 1e9, 1e9); bg.P = 9e4; bg.CFrame = r.CFrame; bg.Parent = r
        end
        flying = true
        return true
    end
    local function hover()
        if bv then bv.Velocity = Vector3.zero end
        if MOVE_MODE == "walk" then
            local h, p = hum(), myPos()
            if h and p then h:MoveTo(p) end
        end
    end
    local function stopFly()
        flying = false
        sprint(false)
        if bv then pcall(function() bv:Destroy() end) bv = nil end
        if bg then pcall(function() bg:Destroy() end) bg = nil end
        local r = hrp(); if r then r.AssemblyLinearVelocity = Vector3.zero end
    end
    C(RunS.Stepped:Connect(function()
        if not flying then return end
        local c = char(); if not c then return end
        for _, p in ipairs(c:GetChildren()) do
            if p:IsA("BasePart") then p.CanCollide = false end
        end
    end))

    local lastGood
    -- andar normal ate pos: true / "stuck" / "veil" / false
    local function walkStep(pos, timeout, arrive)
        local h = hum(); if not h then return false end
        if flying then stopFly() end
        sprint(true)
        local t0 = os.clock(); local best = math.huge; local lastProg = os.clock()
        local jumped, side = false, false
        local r0 = myPos()
        timeout = math.max(timeout or 6, (r0 and (r0 - pos).Magnitude / 12 or 0) + 2)
        while alive and running do
            local r = hrp(); if not r then return false end
            if veilAt > t0 then return "veil" end
            local d = pos - r.Position
            local flat = Vector3.new(d.X, 0, d.Z).Magnitude
            if flat <= arrive and math.abs(d.Y) < 9 then return true end
            if flat < best - 0.4 then best = flat; lastProg = os.clock() end
            if os.clock() - lastProg > 0.9 then
                if not jumped then
                    jumped = true; h.Jump = true; lastProg = os.clock()
                elseif not side then
                    -- da um passo pro lado (igual voce fez na mao)
                    side = true
                    local sideDir = r.CFrame.RightVector * (math.random() < 0.5 and -4 or 4)
                    h:MoveTo(r.Position + sideDir); task.wait(0.4)
                    lastProg = os.clock()
                else
                    return "stuck"
                end
            end
            if os.clock() - t0 > timeout then return "stuck" end
            h:MoveTo(pos)
            keepSprint()
            task.wait(0.08)
        end
        return false
    end
    local function flyTo(pos, timeout, arrive)
        arrive = arrive or 3; timeout = timeout or 8
        if MOVE_MODE == "walk" then return walkStep(pos, timeout, arrive) end
        local t0 = os.clock(); local best = math.huge; local lastProg = os.clock()
        while alive and running do
            if not ensureFly() then return false end
            local r = hrp()
            if veilAt > t0 then hover() return "veil" end
            local d = pos - r.Position
            local m = d.Magnitude
            if m <= arrive then hover() return true end
            if m < best - 0.4 then best = m; lastProg = os.clock() end
            if os.clock() - lastProg > 1.2 or os.clock() - t0 > timeout then hover() return "stuck" end
            bv.Velocity = d.Unit * math.min(FLY_SPEED, m * 6 + 8)
            local flat = Vector3.new(d.X, 0, d.Z)
            if flat.Magnitude > 0.5 then bg.CFrame = CFrame.lookAt(r.Position, r.Position + flat) end
            RunS.Heartbeat:Wait()
        end
        return false
    end

    local function goBack()
        if lastGood then
            status("Caminho errado (veu) - voltando")
            veilAt = 0
            local r = flyTo(lastGood, 6, 3)
            veilAt = 0
            return r
        end
    end

    ---------------- ANTI STUN ----------------
    local lastAS = 0
    C(RunS.Heartbeat:Connect(function()
        if not (ANTI_STUN and running) then return end
        if os.clock() - lastAS < 0.1 then return end
        lastAS = os.clock()
        local h, r, c = hum(), hrp(), char()
        if not (h and r and c) then return end
        pcall(function()
            h:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false)
            h:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
            if h.WalkSpeed < 10 then h.WalkSpeed = 16 end
            if not flying then h.PlatformStand = false end
            for _, o in ipairs(r:GetChildren()) do
                if (o:IsA("BodyMover") or o:IsA("LinearVelocity") or o:IsA("AlignPosition") or o:IsA("VectorForce"))
                    and o.Name ~= "KageFlyV" and o.Name ~= "KageFlyG" then
                    o:Destroy()
                end
            end
            for _, p in ipairs(c:GetChildren()) do
                if p:IsA("BasePart") and p.Anchored then p.Anchored = false end
            end
        end)
    end))

    ---------------- REGIOES (mapa de salas do jogo) ----------------
    local REG = {}
    local function xz(p)
        local ty = typeof(p)
        if ty == "Vector2" then return p.X, p.Y end
        if ty == "Vector3" then return p.X, p.Z end
        if type(p) == "table" then return p[1] or p.X or p.x, p[2] or p.Y or p.y end
    end
    local function addRegion(name, data)
        if type(data) ~= "table" then return end
        local R = {name = tostring(data.Name or name), parent = data.Parent}
        R.lname = R.name:lower()
        if type(data.Box) == "table" and #data.Box >= 4 then
            local b = data.Box
            R.x1, R.x2 = math.min(b[1], b[2]), math.max(b[1], b[2])
            R.z1, R.z2 = math.min(b[3], b[4]), math.max(b[3], b[4])
        elseif type(data.Poly) == "table" and #data.Poly >= 3 then
            R.poly = {}
            R.x1, R.x2, R.z1, R.z2 = math.huge, -math.huge, math.huge, -math.huge
            for _, pt in ipairs(data.Poly) do
                local x, z = xz(pt)
                if x and z then
                    R.poly[#R.poly+1] = {x, z}
                    R.x1 = math.min(R.x1, x); R.x2 = math.max(R.x2, x)
                    R.z1 = math.min(R.z1, z); R.z2 = math.max(R.z2, z)
                end
            end
        else
            return
        end
        if type(data.Y) == "table" then
            local y1, y2 = xz(data.Y)
            if y1 and y2 then R.y1, R.y2 = math.min(y1, y2), math.max(y1, y2) end
        end
        R.area = tonumber(data._area) or (R.x2 - R.x1) * (R.z2 - R.z1)
        REG[#REG+1] = R
    end
    local function loadRegions()
        local mod = Titan:FindFirstChild("Regions") or Titan:FindFirstChild("Regions", true)
        if mod and mod:IsA("ModuleScript") then
            local ok, data = pcall(require, mod)
            if ok and type(data) == "table" and type(data.byName) == "table" then
                for k, v in pairs(data.byName) do pcall(addRegion, k, v) end
            end
        end
        if #REG == 0 then -- reserva: Dreno Profundo
            addRegion("The Deep Drain",    {Box = {-3330, -2570, 2880, 3170}, Y = {-30, 110}})
            addRegion("The Pump Gallery",  {Box = {-2850, -2660, 2915, 3045}, Y = {-30, 110}, Parent = "The Deep Drain"})
            addRegion("The Outfall",       {Box = {-2660, -2580, 2915, 3045}, Y = {-30, 110}, Parent = "The Deep Drain"})
            addRegion("The Settling Hall", {Box = {-3320, -3050, 2895, 3160}, Y = {-30, 110}, Parent = "The Deep Drain"})
        end
        status("Regioes carregadas: " .. #REG)
    end
    loadRegions()

    local function inPoly(px, pz, poly)
        local inside, j = false, #poly
        for i = 1, #poly do
            local xi, zi = poly[i][1], poly[i][2]
            local xj, zj = poly[j][1], poly[j][2]
            if ((zi > pz) ~= (zj > pz)) and (px < (xj - xi) * (pz - zi) / (zj - zi) + xi) then inside = not inside end
            j = i
        end
        return inside
    end
    local function inRegion(R, pos)
        if R.y1 and (pos.Y < R.y1 - 8 or pos.Y > R.y2 + 8) then return false end
        if pos.X < R.x1 or pos.X > R.x2 or pos.Z < R.z1 or pos.Z > R.z2 then return false end
        if R.poly then return inPoly(pos.X, pos.Z, R.poly) end
        return true
    end
    local function regionAt(pos)
        if not pos then return nil end
        local best
        for _, R in ipairs(REG) do
            if inRegion(R, pos) and (not best or R.area < best.area) then best = R end
        end
        return best
    end
    local function regionDist(R, pos)
        local dx = math.max(R.x1 - pos.X, 0, pos.X - R.x2)
        local dz = math.max(R.z1 - pos.Z, 0, pos.Z - R.z2)
        return math.sqrt(dx*dx + dz*dz)
    end
    local function norm(s)
        s = tostring(s or ""):lower()
        s = (s:gsub("^%s+", ""))
        s = (s:gsub("%s+$", ""))
        return s
    end
    local function regionByName(txt)
        local n = norm(txt); if n == "" then return nil end
        local nt = (n:gsub("^the%s+", ""))
        for _, R in ipairs(REG) do if R.lname == n then return R end end
        for _, R in ipairs(REG) do if (R.lname:gsub("^the%s+", "")) == nt then return R end end
        for _, R in ipairs(REG) do
            if #nt >= 4 and (R.lname:find(nt, 1, true) or nt:find((R.lname:gsub("^the%s+", "")), 1, true)) then return R end
        end
    end

    ---------------- PROMPTS / PORTAS ----------------
    local function promptPos(pp)
        local p = pp and pp.Parent
        if not p then return nil end
        if p:IsA("BasePart") then return p.Position end
        if p:IsA("Attachment") then return p.WorldPosition end
        if p:IsA("Model") then local ok, cf = pcall(p.GetPivot, p) if ok then return cf.Position end end
        local bp = p:FindFirstAncestorWhichIsA("BasePart")
        return bp and bp.Position
    end
    local function isMine(pp)
        local f = pp:GetAttribute("For")
        return f == nil or tostring(f) == tostring(pl.UserId)
    end
    local function isDoorPrompt(pp)
        local a = (pp.ActionText or ""):lower()
        if a:find("go through", 1, true) or a:find("passar", 1, true) then return true end
        local anc = pp.Parent
        while anc and anc ~= workspace do
            if anc.Name == "Doors" then return true end
            anc = anc.Parent
        end
        return false
    end
    local function isNpcPrompt(pp)
        local m = pp:FindFirstAncestorWhichIsA("Model")
        while m do
            if m:FindFirstChildOfClass("Humanoid") then return true end
            m = m.Parent and m.Parent:FindFirstAncestorWhichIsA("Model")
        end
        return false
    end
    local function missionsFolder()
        local w = workspace:FindFirstChild("World")
        return w and w:FindFirstChild("Missions")
    end

    -- prompts da minha missao: "door", "loot", "item"
    local function missionPrompts(kind)
        local out = {}
        local mf = missionsFolder()
        if not mf then return out end
        for _, o in ipairs(mf:GetDescendants()) do
            if o:IsA("ProximityPrompt") and o.Enabled and isMine(o) then
                local k
                if isDoorPrompt(o) then k = "door"
                elseif o:GetAttribute("LootPrompt") or (o.ActionText or ""):lower() == "loot" then k = "loot"
                else k = "item" end
                if k == kind then out[#out+1] = o end
            end
        end
        return out
    end

    local usedDoor = {}
    local doorTrail = {}   -- portas usadas nesta missao: {arrive=pos, text=...}
    local function getDoors()
        local list = {}
        for _, pp in ipairs(missionPrompts("door")) do
            local pos = promptPos(pp)
            if pos then
                list[#list+1] = {prompt = pp, pos = pos, text = pp.ObjectText,
                                 from = regionAt(pos), to = regionByName(pp.ObjectText)}
            end
        end
        return list
    end

    -- BFS pelas portas: escolhe a primeira porta do caminho ate a sala mais perto do alvo
    local function routeDoor(target, bad)
        local me = myPos(); if not me then return nil end
        local myR, tR = regionAt(me), regionAt(target)
        if not myR then return nil end
        if tR and tR == myR then return nil, "mesma sala" end
        local doors = getDoors()
        local first, depth = {[myR.name] = false}, {[myR.name] = 0}
        local regs = {[myR.name] = myR}
        local q = {myR.name}
        while #q > 0 do
            local cur = table.remove(q, 1)
            for _, d in ipairs(doors) do
                if d.from and d.to and d.from.name == cur and first[d.to.name] == nil and not (bad and (bad[d.prompt] or 0) >= 3) then
                    first[d.to.name] = first[cur] or d
                    depth[d.to.name] = depth[cur] + 1
                    regs[d.to.name] = d.to
                    q[#q+1] = d.to.name
                end
            end
        end
        local bestName, bestDist = myR.name, regionDist(myR, target)
        if tR and first[tR.name] ~= nil then
            bestName, bestDist = tR.name, 0
        else
            for name, R in pairs(regs) do
                local dd = regionDist(R, target)
                if dd < bestDist - 5 or (dd == 0 and bestDist == 0 and depth[name] < depth[bestName]) then
                    bestName, bestDist = name, dd
                end
            end
        end
        if bestName == myR.name then return nil, "sem porta melhor" end
        return first[bestName], bestName
    end

    -- reserva quando nao tem regiao: porta perto que aproxima do alvo
    local function heuristicDoor(target)
        local me = myPos(); if not me then return nil end
        local best, bs
        for _, d in ipairs(getDoors()) do
            local dm = (d.pos - me).Magnitude
            if dm < 200 and not (usedDoor[d.prompt] and os.clock() - usedDoor[d.prompt] < 25) then
                local s = (d.pos - target).Magnitude + dm * 0.5
                if not bs or s < bs then best, bs = d, s end
            end
        end
        return best
    end
    local function doorNear(pos, rad)
        local best, bd
        for _, d in ipairs(getDoors()) do
            local dd = (d.pos - pos).Magnitude
            if dd <= rad and (not bd or dd < bd) then best, bd = d, dd end
        end
        return best
    end

    local function pressE(hold)
        pcall(function()
            VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game)
            task.wait(hold or 0.05)
            VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game)
        end)
    end

    local function usePrompt(pp, far)
        if not (pp and pp.Parent) then return end
        hover()
        local oldD = pp.MaxActivationDistance
        pcall(function() pp.RequiresLineOfSight = false end)
        if far then pcall(function() pp.MaxActivationDistance = 1e5 end) end
        local hd = pp.HoldDuration or 0
        if fireproximityprompt then pcall(fireproximityprompt, pp) end
        pcall(function()
            pp:InputHoldBegin()
            task.wait(hd + 0.15)
            pp:InputHoldEnd()
        end)
        if far then pcall(function() pp.MaxActivationDistance = oldD end) end
    end

    -- espera o personagem ser levado pela porta (pulo de posicao)
    local function waitJump(before, sec)
        local t0 = os.clock()
        while os.clock() - t0 < sec do
            task.wait(0.1)
            local p = myPos()
            if p and before and (p - before).Magnitude > 20 then return p end
        end
    end

    ---------------- CAMINHO ----------------
    local function computePath(a, b)
        local path = PFS:CreatePath({AgentRadius = 2, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 8})
        local ok = pcall(path.ComputeAsync, path, a, b)
        if ok and path.Status == Enum.PathStatus.Success then return path:GetWaypoints() end
    end

    -- caminho dentro da mesma sala (sem portas)
    local function travelLocal(target, arrive)
        arrive = arrive or 4
        for attempt = 1, 2 do
            local me = myPos(); if not me then return false end
            if (me - target).Magnitude <= arrive then return true end
            local wps = computePath(me - Vector3.new(0, FLY_HEIGHT, 0), target)
            if wps then
                local okAll = true
                for i = 2, #wps do
                    local p = wps[i].Position + Vector3.new(0, FLY_HEIGHT, 0)
                    local last = (i == #wps)
                    local r = flyTo(p, 6, last and arrive or 3.5)
                    if r == "veil" then return "veil" end
                    if r ~= true then okAll = false break end
                    if veilAt == 0 or os.clock() - veilAt > 2 then lastGood = p end
                end
                if okAll then
                    local me2 = myPos()
                    if me2 and (me2 - target).Magnitude <= arrive + 4 then return true end
                end
            else
                local me2 = myPos()
                if me2 and (me2 - target).Magnitude < 35 then
                    local r = flyTo(target + Vector3.new(0, FLY_HEIGHT, 0), 4, arrive)
                    if r == true or r == "veil" then return r end
                end
                return false
            end
        end
        return false
    end

    -- um passo seguindo as setas do jogo
    local function getArrows()
        local g = workspace:FindFirstChild("MissionGuide")
        local t = {}
        if not g then return t end
        for _, a in ipairs(g:GetChildren()) do
            if a:IsA("BasePart") and a.Transparency < 1 then t[#t+1] = a.Position end
        end
        return t
    end
    local function arrowStep()
        local me = myPos(); if not me then return false end
        local arr = getArrows()
        if #arr == 0 then return "none" end
        table.sort(arr, function(a, b) return (a - me).Magnitude < (b - me).Magnitude end)
        local far = arr[#arr]
        if (far - me).Magnitude < 6 then return "end", far end
        local pick = arr[math.min(#arr, 3)]
        local r = flyTo(pick + Vector3.new(0, FLY_HEIGHT, 0), 4, 3)
        if r == true and (veilAt == 0 or os.clock() - veilAt > 2) then lastGood = pick + Vector3.new(0, FLY_HEIGHT, 0) end
        return r, far
    end

    -- PORTAS v17: 3 jeitos, o script aprende qual funciona e lembra
    --  1) ativar a porta DE LONGE (sem andar ate ela)
    --  2) teleportar na frente da porta e ativar
    --  3) ir voando pelo caminho (jeito antigo)
    ---------------- LIMPAR O LADO (so quando a porta estiver trancada) ----------------
    -- ataca SO quem tem Faction = "Curse" (nunca civis)
    local function curseList(rad)
        local me = myPos(); if not me then return {} end
        local out = {}
        local w = workspace:FindFirstChild("World")
        local ents = w and w:FindFirstChild("Entities")
        if not ents then return out end
        local myR = regionAt(me)
        for _, m in ipairs(ents:GetChildren()) do
            if m:IsA("Model") and m ~= char() and m:GetAttribute("Faction") == "Curse" then
                local h = m:FindFirstChildOfClass("Humanoid")
                local r = m:FindFirstChild("HumanoidRootPart")
                if h and r and h.Health > 0 then
                    local d = (r.Position - me).Magnitude
                    if d <= rad and (not myR or regionAt(r.Position) == myR or d < 60) then
                        out[#out+1] = {m = m, h = h, r = r, d = d}
                    end
                end
            end
        end
        table.sort(out, function(a, b) return a.d < b.d end)
        return out
    end
    local function m1()
        pcall(function()
            local cam = workspace.CurrentCamera
            local v = cam.ViewportSize
            local x, y = v.X / 2, v.Y / 2
            if API.clickAt then x, y = API.clickAt(x, y, true) if not x then return end end
            VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
            task.wait(0.03)
            VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
        end)
    end
    local function key(k)
        pcall(function()
            VIM:SendKeyEvent(true, k, false, game)
            task.wait(0.05)
            VIM:SendKeyEvent(false, k, false, game)
        end)
    end
    local SKILLS = {Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three}
    -- LUTA DO CONTRATO (pedido: farmar o maximo de maldicoes, nao terminar rapido)
    --  * maldicao normal: chega perto e bate direto
    --  * grau especial (atributo CurseGrade >= S.c_sg; 6 = "Special Grade" em Titan.Goodwill.GradeNames): fica longe
    --    (S.c_far studs da borda do corpo), na mesma altura, e muda de posicao o tempo todo
    --  * vida abaixo de S.c_low %: recua pra longe das maldicoes e espera voltar acima de S.c_safe %
    --  * a lista e relida a cada 0,5 s: maldicao nova entra na luta na hora
    local FIGHT = {busy = false, hunt = false, spent = 0, rcp = RaycastParams.new()}
    FIGHT.rcp.FilterType = Enum.RaycastFilterType.Exclude
    -- tamanho da maldicao: a distancia conta da BORDA do corpo, nao do centro (maldicao grande = colado)
    function FIGHT.bodyR(tr)
        local ok, ext = pcall(function() return tr.Parent:GetExtentsSize() end)
        if ok and ext then return math.min(math.max(ext.X, ext.Z) / 2, 20) end
        return 2
    end
    function FIGHT.grade(tg) return tonumber(tg.m:GetAttribute("CurseGrade")) or 0 end
    function FIGHT.special(tg) return FIGHT.grade(tg) >= (S.c_sg or 6) end
    function FIGHT.hp()
        local h = hum()
        if not h or h.MaxHealth <= 0 then return 1 end
        return h.Health / h.MaxHealth
    end
    -- linha livre (sem parede) entre dois pontos
    function FIGHT.clear(a, b, ignore)
        FIGHT.rcp.FilterDescendantsInstances = {char(), ignore}
        return workspace:Raycast(a, b - a, FIGHT.rcp) == nil
    end
    -- LUGAR FECHADO (predio): so luta com maldicao que da pra ver (linha livre de voce ate ela) e no mesmo andar.
    -- Maldicao atras de parede/porta ou em outro andar fica pra quando o caminho da missao passar por ela.
    FIGHT.skip = {}
    function FIGHT.usable(tg, me)
        if (FIGHT.skip[tg.m] or 0) > os.clock() then return false end
        if math.abs(tg.r.Position.Y - me.Y) > 9 then return false end
        return FIGHT.clear(me, tg.r.Position, tg.m)
    end
    function FIGHT.targets(rad)
        local me = myPos()
        if not me then return {} end
        local out = {}
        for _, tg in ipairs(curseList(rad or 200)) do
            if FIGHT.usable(tg, me) then out[#out+1] = tg end
        end
        return out
    end
    -- tem chao embaixo do ponto (nao fica em cima de vao de escada / buraco)?
    function FIGHT.floorAt(p)
        FIGHT.rcp.FilterDescendantsInstances = {char()}
        return workspace:Raycast(p, Vector3.new(0, -9, 0), FIGHT.rcp) ~= nil
    end
    -- ponto ATRAS da maldicao (contrario de pra onde ela olha) a dist studs. Na sala fechada o ponto tem que:
    -- ter linha livre ate a maldicao, ter linha livre de VOCE ate ele (sem atravessar parede) e ter chao.
    -- Sem espaco pra dist inteira, tenta 75% e 55% (minimo 7). Nada serve -> nil (fica onde esta atirando).
    function FIGHT.spot(tr, me, dist, off)
        local look = Vector3.new(tr.CFrame.LookVector.X, 0, tr.CFrame.LookVector.Z)
        local a0 = (look.Magnitude > 0.1 and math.atan2(-look.Z, -look.X) or 0) + (off or 0)
        local c = Vector3.new(tr.Position.X, me.Y, tr.Position.Z)
        for _, k in ipairs({1, 0.75, 0.55}) do
            local dd = math.max(dist * k, 7)
            for _, da in ipairs({0, 0.5, -0.5, 1.0, -1.0, 1.6, -1.6}) do
                local a = a0 + da
                local p = c + Vector3.new(math.cos(a) * dd, 0, math.sin(a) * dd)
                if FIGHT.clear(c, p, tr.Parent) and FIGHT.clear(me, p, tr.Parent) and FIGHT.floorAt(p) then return p end
            end
        end
        -- sala pequena (nenhum ponto na distancia cabe): vai pro ponto da sala MAIS LONGE dela que ainda tem
        -- linha livre ate ela e chao, em volta de voce (16 direcoes x 5/10/15 studs). So muda se ficar mais longe.
        local best, bd = nil, (Vector3.new(me.X, 0, me.Z) - Vector3.new(c.X, 0, c.Z)).Magnitude
        for i = 0, 15 do
            local a = i * math.pi / 8
            for _, rr in ipairs({5, 10, 15}) do
                local p = me + Vector3.new(math.cos(a) * rr, 0, math.sin(a) * rr)
                local dp = (Vector3.new(p.X, 0, p.Z) - Vector3.new(c.X, 0, c.Z)).Magnitude
                if dp > bd + 1 and FIGHT.clear(me, p, tr.Parent) and FIGHT.clear(c, p, tr.Parent) and FIGHT.floorAt(p) then
                    best, bd = p, dp
                end
            end
        end
        return best
    end
    -- atira NA maldicao: clica no ponto dela na tela (a camera numa sala pequena fica colada na cabeca,
    -- entao clicar no centro da tela nao acerta). Fora da tela -> vira a camera pra ela e clica no centro.
    function FIGHT.shoot(tr)
        local cam = workspace.CurrentCamera
        local ok, v, on = pcall(function() return cam:WorldToViewportPoint(tr.Position) end)
        if ok and on and v.Z > 0 then
            pcall(function()
                -- mesmas coordenadas do m1 (viewport), que ja funcionava; em cima da janela do hub -> clique normal
                local x, y = v.X, v.Y
                if API.clickAt then x, y = API.clickAt(x, y, false) if not x then m1() return end end
                VIM:SendMouseMoveEvent(x, y, game)
                VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
                task.wait(0.03)
                VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
            end)
        else
            pcall(function() cam.CFrame = CFrame.new(cam.CFrame.Position, tr.Position) end)
            m1()
        end
    end
    -- pesado (R) no contrato e no farm de area: a arma mira no cursor, entao poe ele em cima do alvo
    function FIGHT.heavy(tg, farm)
        local tr = tg.r
        return API.heavy({farm = farm, h = tg.h, nm = "Maldicao grau " .. FIGHT.grade(tg),
            ready = function()
                local me, range = myPos(), API.gunRange()
                return me and (not range or (tr.Position - me).Magnitude <= range + FIGHT.bodyR(tr)) and FIGHT.clear(me, tr.Position, tr.Parent)
            end,
            aim = function()
                local cam = workspace.CurrentCamera
                local v, on = cam:WorldToViewportPoint(tr.Position)
                if not (on and v.Z > 0) then
                    cam.CFrame = CFrame.new(cam.CFrame.Position, tr.Position)
                    v = cam.ViewportSize / 2
                end
                local x, y = API.clickAt(v.X, v.Y, false)
                if not x then return false end
                VIM:SendMouseMoveEvent(x, y, game)
            end})
    end
    -- esta atras dela? (angulo entre a frente dela e voce maior que ~110 graus)
    function FIGHT.behind(tr, me)
        local look = Vector3.new(tr.CFrame.LookVector.X, 0, tr.CFrame.LookVector.Z)
        local to = Vector3.new(me.X - tr.Position.X, 0, me.Z - tr.Position.Z)
        if look.Magnitude < 0.1 or to.Magnitude < 0.1 then return true end
        return look.Unit:Dot(to.Unit) < -0.35
    end
    -- vai direto ate p (o ponto ja foi checado: linha livre, mesma sala). Sem navegacao por portas aqui.
    function FIGHT.go(p, face)
        if not p then return end
        if MOVE_MODE == "walk" then
            walkStep(p, 2, 2)
        else
            local r = hrp()
            if r then ensureFly(); r.CFrame = CFrame.new(p, Vector3.new(face.X, p.Y, face.Z)) end
        end
    end
    -- caido/nocauteado: o jogo tem finalizacao de quem esta no chao (atributos DownKill nos NPCs).
    -- O nome do atributo do jogador caido NAO foi medido: procura qualquer atributo true com "down"/"knock" no nome.
    function FIGHT.downed()
        local c = char()
        if not c then return false end
        for k, v in pairs(c:GetAttributes()) do
            local n = k:lower()
            if v == true and ((n:find("down") and not n:find("cooldown") and not n:find("countdown")) or n:find("knock")) then return true end
        end
        return false
    end
    -- RASTRO DA MISSAO: a cada 1 s guarda onde voce passou (lugares que com certeza da pra chegar, em qualquer andar).
    -- Na fuga ele volta/avanca por esse rastro ate o ponto mais longe das maldicoes.
    FIGHT.crumbs = {}
    task.spawn(function()
        while alive do
            task.wait(1)
            local me = running and FIGHT.hunt and not FIGHT.fleeing and myPos()
            local h = hum()
            if me and h and h.Health > 0 then
                local last = FIGHT.crumbs[#FIGHT.crumbs]
                if not last or (last - me).Magnitude > 6 then
                    FIGHT.crumbs[#FIGHT.crumbs+1] = me
                    if #FIGHT.crumbs > 400 then table.remove(FIGHT.crumbs, 1) end
                end
            end
        end
    end)
    -- quao seguro e um ponto: distancia (3D, conta andar) ate a maldicao mais perto de TODAS do predio
    function FIGHT.safety(p, list)
        local best = math.huge
        for _, tg in ipairs(list) do
            local d = (tg.r.Position - p).Magnitude
            if d < best then best = d end
        end
        return best
    end
    -- PERIGO (vida baixa ou caido): lugar fechado -> foge pelo rastro da missao (outra sala, andar de cima ou de baixo)
    -- ate o ponto mais longe das maldicoes e fica la curando ate a vida ENCHER. Se uma maldicao chegar a menos de
    -- S.c_flee studs, foge de novo pro proximo ponto mais longe. Sem rastro: sobe ate logo abaixo do teto.
    -- CURA (CT Invertido) com energia. Medido no dump (ReplicatedStorage.Titan.Config.CursedEnergy.Costs):
    --   "Reversed Cursed Technique" = Cast 10, PerSecond 10, Limb 40 (membro perdido custa +40); Reversed.RegrowTime 3.5 s
    --   atributos do jogador: CursedEnergy / MaxCursedEnergy / RCTEfficiency (0..30 s; Efficiency.FightRefill = false)
    --   carregar energia: segurar C (Utilities.Enums.Keybinds.Charge = KeyCode.C)
    -- NAO medido: como o jogo marca o membro perdido. Uso: parte R6 (Left/Right Arm/Leg) sumiu do boneco ou ficou invisivel.
    local HB_KEYS = {Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four, Enum.KeyCode.Five,
        Enum.KeyCode.Six, Enum.KeyCode.Seven, Enum.KeyCode.Eight, Enum.KeyCode.Nine, Enum.KeyCode.Zero}
    FIGHT.H = {charging = false, holding = false, until_ = 0, warnAt = {}}
    function FIGHT.attr(n)
        local v = pl:GetAttribute(n)
        if v == nil and char() then v = char():GetAttribute(n) end
        return v
    end
    function FIGHT.ce() return tonumber(FIGHT.attr("CursedEnergy")) or 0 end
    function FIGHT.ceMax() return math.max(tonumber(FIGHT.attr("MaxCursedEnergy")) or 100, 1) end
    function FIGHT.limbGone(armsOnly)
        local c = char(); if not c then return nil end
        for _, n in ipairs(armsOnly and {"Left Arm", "Right Arm"} or {"Left Arm", "Right Arm", "Left Leg", "Right Leg"}) do
            local p = c:FindFirstChild(n)
            if not p or (p:IsA("BasePart") and p.Transparency >= 1) then return n end
        end
        return nil
    end
    -- tecla do CT Invertido pela hotbar do jogo (atributo Hotbar, JSON); nao achou -> 6
    function FIGHT.healKey()
        local ok, bar = pcall(function() return game:GetService("HttpService"):JSONDecode(tostring(FIGHT.attr("Hotbar") or "[]")) end)
        if ok and type(bar) == "table" then
            for i, nm in pairs(bar) do
                if nm == "Reversed Cursed Technique" and HB_KEYS[tonumber(i)] then return HB_KEYS[tonumber(i)], true end
            end
            return Enum.KeyCode.Six, false
        end
        return Enum.KeyCode.Six, nil
    end
    -- energia necessaria pra uma cura: cast 10 + 1,5 s segurando (15) + 40 se tiver membro perdido
    function FIGHT.healCost() return 25 + (FIGHT.limbGone() and 40 or 0) end
    -- mostra um problema no status/log (no maximo a cada 6 s cada um)
    function FIGHT.warn(id, msg)
        if os.clock() - (FIGHT.H.warnAt[id] or 0) > 6 then FIGHT.H.warnAt[id] = os.clock() status("AVISO: " .. msg) end
    end
    function FIGHT.healRelease()
        local H = FIGHT.H
        if H.charging then pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.C, false, game) end) H.charging = false end
        if H.holding then pcall(function() VIM:SendKeyEvent(false, H.key, false, game) end) H.holding = false end
    end
    -- chamado a cada passo da fuga: carrega energia ate dar pra curar, depois segura a cura
    function FIGHT.healTick()
        local H = FIGHT.H
        if S.b_heal == false then return end
        local ce, mx = FIGHT.ce(), FIGHT.ceMax()
        local limb = FIGHT.limbGone()
        local cost = math.min(FIGHT.healCost(), mx)
        local danger = curseList(S.c_flee or 30)[1] ~= nil
        if H.holding then
            if os.clock() > H.until_ or ce < 3 then pcall(function() VIM:SendKeyEvent(false, H.key, false, game) end) H.holding = false end
            return
        end
        if H.charging then
            -- carrega ate o custo + folga (ou 95%); maldicao chegou perto: solta pra fugir rapido
            if ce >= math.min(cost + 25, mx * 0.95) or danger then
                pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.C, false, game) end) H.charging = false
            else
                status(string.format("Carregando energia pra cura: %d/%d", math.floor(ce), cost))
            end
            return
        end
        local eff = tonumber(FIGHT.attr("RCTEfficiency"))
        if eff and eff < 3 then FIGHT.warn("eff", "CT Invertido sem eficiencia (" .. math.floor(eff) .. "/30) - so recarrega fora de luta, cura vai ser fraca") end
        local k, onBar = FIGHT.healKey()
        if onBar == false then FIGHT.warn("bar", "CT Invertido nao esta na hotbar - tentando a tecla 6") end
        if limb then FIGHT.warn("limb", "Sem membro (" .. limb .. ") - armas travadas; curando pra recuperar (custa +40 de energia)") end
        if ce < cost then
            FIGHT.warn("ce", string.format("Energia baixa pra cura (%d, precisa %d)", math.floor(ce), cost))
            if not danger then
                pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.C, false, game) end)
                H.charging = true
            end
            return
        end
        if FIGHT.hp() < (S.c_safe or 100) / 100 or limb then
            H.key = k
            pcall(function() VIM:SendKeyEvent(true, k, false, game) end)
            H.holding, H.until_ = true, os.clock() + (limb and 4.5 or 2.5)   -- membro: RegrowTime 3,5 s + folga
        end
    end
    function FIGHT.retreat()
        local h, r = hum(), hrp()
        if not (h and r) or h.Health <= 0 then return end
        local t0, lastHeal, lastPlan = os.clock(), 0, 0
        local from0 = r.Position
        local mm = MOVE_MODE
        MOVE_MODE = "fly"                      -- fuga voando (atravessa moveis), mesmo no modo Andar
        FIGHT.fleeing = true
        ensureFly()
        local path, pi = nil, 1
        local function plan()
            lastPlan = os.clock()
            local me = myPos(); if not me then return end
            local list = curseList(600)
            local C = FIGHT.crumbs
            if #C < 2 then
                -- sem rastro: logo abaixo do teto
                FIGHT.rcp.FilterDescendantsInstances = {char()}
                local ceil = workspace:Raycast(me, Vector3.new(0, (S.c_up or 120) + 5, 0), FIGHT.rcp)
                path, pi = {ceil and Vector3.new(me.X, math.max(me.Y, ceil.Position.Y - 3.5), me.Z) or (me + Vector3.new(0, S.c_up or 120, 0))}, 1
                return
            end
            -- ponto do rastro mais perto de voce = de onde parte; destino = ponto mais seguro do rastro
            local i0, d0 = 1, math.huge
            for i, p in ipairs(C) do local d = (p - me).Magnitude if d < d0 then i0, d0 = i, d end end
            local best, bs = i0, FIGHT.safety(C[i0], list)
            for i, p in ipairs(C) do
                local s = FIGHT.safety(p, list)
                if s > bs + 5 then best, bs = i, s end
            end
            path = {}
            local step = best >= i0 and 1 or -1
            for i = i0, best, step do path[#path+1] = C[i] end
            pi = 1
            status("Fugindo pro ponto mais longe das maldicoes (" .. math.floor(bs) .. " studs) - curando")
        end
        status("Perigo (vida " .. math.floor(FIGHT.hp() * 100) .. "%) - fugindo pra longe")
        plan()
        while alive and running and os.clock() - t0 < (S.c_heal_t or 120) do
            h, r = hum(), hrp()
            if not (h and r) or h.Health <= 0 then break end
            if FIGHT.hp() >= (S.c_safe or 100) / 100 and not FIGHT.downed() and not FIGHT.limbGone(true) then break end
            ensureFly()
            -- maldicao chegou perto do lugar onde voce esta curando -> foge de novo
            local near = curseList(S.c_flee or 30)[1]
            if near and (not path or pi > #path) and os.clock() - lastPlan > 1 then plan() end
            local goal = path and path[math.min(pi, #path)]
            if goal then
                local d = goal - r.Position
                if d.Magnitude > 3 then
                    r.CFrame = CFrame.new(r.Position + d.Unit * math.min(d.Magnitude, 6))
                elseif pi <= #path then
                    pi = pi + 1
                end
            end
            if bv then bv.Velocity = Vector3.zero end
            FIGHT.healTick()
            task.wait(0.08)
        end
        FIGHT.healRelease()
        -- saiu por tempo ainda sem braco: nao volta a fugir por causa do braco por 60 s (senao fica preso fugindo)
        if hum() and hum().Health > 0 and FIGHT.limbGone(true) then FIGHT.limbOff = os.clock() + 60 FIGHT.warn("limb2", "Braco nao voltou no tempo maximo - continuando assim") end
        -- vida cheia mas pouca energia: completa a energia antes de voltar (proxima cura garantida)
        local ct = os.clock()
        while alive and running and hum() and hum().Health > 0 and S.b_heal ~= false and FIGHT.ce() < math.min(FIGHT.healCost() + 25, FIGHT.ceMax() * 0.9)
            and not curseList(S.c_flee or 30)[1] and os.clock() - ct < 8 do
            if not FIGHT.H.charging then pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.C, false, game) end) FIGHT.H.charging = true end
            status(string.format("Carregando energia antes de voltar: %d", math.floor(FIGHT.ce())))
            task.wait(0.15)
        end
        FIGHT.healRelease()
        FIGHT.fleeing = false
        MOVE_MODE = mm
        if MOVE_MODE == "walk" then stopFly() else hover() end
        veilAt = 0
        -- vida cheia: VOLTA pelo rastro pro lugar onde estava lutando (antes ficava parado no esconderijo)
        r = hrp()
        if r and hum() and hum().Health > 0 then
            status("Voltando pra luta (vida " .. math.floor(FIGHT.hp() * 100) .. "%)")
            FIGHT.walkCrumbs(from0, true)
        end
        -- nao volta pro ponto antigo: a luta continua de onde esta (a proxima maldicao a vista)
    end
    -- anda pelo RASTRO da missao ate o ponto do rastro mais perto de goal (caminho que voce ja fez: passa pelas
    -- portas/escadas certas). Voando (atravessa movel). Para se aparecer maldicao a vista (stopOnSight).
    function FIGHT.walkCrumbs(goal, stopOnSight)
        local C = FIGHT.crumbs
        local me = myPos()
        if not me or #C < 2 then return false end
        local i0, i1, d0, d1 = 1, 1, math.huge, math.huge
        for i, p in ipairs(C) do
            local a, b = (p - me).Magnitude, (p - goal).Magnitude
            if a < d0 then i0, d0 = i, a end
            if b < d1 then i1, d1 = i, b end
        end
        local mm = MOVE_MODE
        MOVE_MODE = "fly"
        ensureFly()
        local step = i1 >= i0 and 1 or -1
        for i = i0, i1, step do
            local tgt = C[i]
            for _ = 1, 40 do
                local r = hrp()
                if not (alive and running and r) then break end
                local d = tgt - r.Position
                if d.Magnitude < 3 then break end
                r.CFrame = CFrame.new(r.Position + d.Unit * math.min(d.Magnitude, 6), r.Position + Vector3.new(d.X, 0, d.Z) + d.Unit * 0.01)
                if bv then bv.Velocity = Vector3.zero end
                task.wait(0.06)
            end
            if stopOnSight and #FIGHT.targets(S.c_kill_r or 200) > 0 then break end
        end
        MOVE_MODE = mm
        if MOVE_MODE == "walk" then stopFly() else hover() end
        return true
    end
    -- tem maldicao viva no predio que ainda nao foi deixada de lado (pra ir atras)?
    function FIGHT.hiddenLeft(rad)
        if os.clock() - (FIGHT.seekAt or 0) < 6 then return false end
        for _, x in ipairs(curseList(rad or 200)) do
            if (FIGHT.skip[x.m] or 0) < os.clock() then return true end
        end
        return false
    end
    -- maldicao viva no predio mas fora da vista (outra sala/andar): vai atras dela.
    -- Pelo rastro se ja passou perto dela; senao pela navegacao com portas. Nao alcancou -> deixa de lado 30 s.
    function FIGHT.seek(rad)
        local me = myPos(); if not me then return false end
        local tg
        for _, x in ipairs(curseList(rad or 200)) do
            if (FIGHT.skip[x.m] or 0) < os.clock() then tg = x break end
        end
        if not tg then return false end
        FIGHT.seekAt = os.clock()
        local tp = tg.r.Position
        status("Indo atras da maldicao (grau " .. FIGHT.grade(tg) .. ") em outra sala - " .. math.floor(tg.d) .. " studs")
        local near = false
        for _, p in ipairs(FIGHT.crumbs) do if (p - tp).Magnitude < 25 then near = true break end end
        if near then
            FIGHT.walkCrumbs(tp, true)
        elseif FIGHT.nav then
            FIGHT.nav(tp, 18, 25, function() return #FIGHT.targets(rad) > 0 end)
        end
        if #FIGHT.targets(rad) == 0 then FIGHT.skip[tg.m] = os.clock() + 30 end
        return true
    end
    -- timer do carro (PlayerGui.PickupTimer.Countdown, texto "Time" tipo "1:00"): falta pouco pro carro sair?
    function FIGHT.carSoon()
        local pt = pl.PlayerGui:FindFirstChild("PickupTimer")
        local cd = pt and pt:FindFirstChild("Countdown")
        if not (cd and cd:IsA("BillboardGui") and cd.Enabled) then return false end
        local t = cd:FindFirstChild("Time", true)
        local m, s = tostring(t and t:IsA("TextLabel") and t.Text or ""):match("(%d+):(%d+)")
        return m ~= nil and tonumber(m) * 60 + tonumber(s) < 25
    end
    -- escolhe o alvo: normais primeiro (mais perto), especial depois
    function FIGHT.pick(list)
        for _, tg in ipairs(list) do if not FIGHT.special(tg) then return tg end end
        return list[1]
    end
    function FIGHT.loop(maxTime, rad)
        local t0, lastSkill, si, lastPick, lastMove, off = os.clock(), 0, 1, 0, 0, 0
        local tg, killed, n, tgT, tgHp, seeks = nil, 0, 0, 0, 0, 0
        FIGHT.seen = os.clock()
        while alive and running and os.clock() - t0 < maxTime do
            local h = hum()
            if not h or h.Health <= 0 then break end
            if FIGHT.hp() < (S.c_low or 35) / 100 or FIGHT.downed()
                or (FIGHT.limbGone(true) and os.clock() > (FIGHT.limbOff or 0)) then FIGHT.retreat() tg = nil end
            if tg and (tg.h.Health <= 0 or not tg.m.Parent) then killed = killed + 1 tg = nil end
            if not tg or os.clock() - lastPick > 0.5 then
                lastPick = os.clock()
                local list = FIGHT.targets(rad)
                n = #list
                if n > 0 then
                    FIGHT.seen = os.clock()
                else
                    tg = nil
                    -- nada a vista: espera 3 s no lugar (a maldicao costuma voltar pra vista) e so depois vai atras,
                    -- no maximo 1 busca a cada 6 s e 4 por luta (antes buscava toda hora e ficava teleportando sem atirar)
                    if seeks >= 4 or not FIGHT.hiddenLeft(rad) then break end
                    if os.clock() - (FIGHT.seen or 0) > 3 and os.clock() - (FIGHT.seekAt or 0) > 6 then
                        seeks = seeks + 1
                        FIGHT.seek(rad)
                        list = FIGHT.targets(rad)
                        n = #list
                        if n > 0 then FIGHT.seen = os.clock() end
                    end
                end
                local nt = n > 0 and FIGHT.pick(list)
                if nt and nt ~= tg then tg, tgT, tgHp = nt, os.clock(), nt.h.Health end
            end
            local tr, me = tg and tg.r, myPos()
            if tg then
                -- 12 s sem tirar vida (tiro nao pega: parede fina, outro andar...) -> deixa ela de lado por 20 s
                if tg.h.Health < tgHp - 0.5 then tgT, tgHp = os.clock(), tg.h.Health end
                if os.clock() - tgT > 12 then FIGHT.skip[tg.m] = os.clock() + 20 tg = nil lastPick = 0 end
            end
            if tg and me then
                local sp = FIGHT.special(tg)
                local dNow = (Vector3.new(me.X, 0, me.Z) - Vector3.new(tr.Position.X, 0, tr.Position.Z)).Magnitude
                local want = FIGHT.bodyR(tr) + (sp and (S.c_far or 28) or (S.c_gun or 12))
                if sp then
                    status("Grau especial (" .. FIGHT.grade(tg) .. "): longe e se mexendo - " .. n .. " maldicao(oes)")
                    if dNow < want - 4 or os.clock() - lastMove > 1.5 then
                        lastMove = os.clock()
                        off = (math.random() - 0.5) * 1.6
                        FIGHT.go(FIGHT.spot(tr, me, want, off), tr.Position)
                    end
                else
                    status("Matando maldicao (grau " .. FIGHT.grade(tg) .. "): " .. n .. " perto")
                    -- nas costas, distancia boa pra atirar; ela virou ou chegou perto -> reposiciona (no maximo a cada 0,6 s)
                    if (dNow < want * 0.55 or dNow > want + 6 or not FIGHT.behind(tr, me)) and os.clock() - lastMove > 0.6 then
                        lastMove = os.clock()
                        FIGHT.go(FIGHT.spot(tr, me, want, 0), tr.Position)
                    end
                end
                if MOVE_MODE ~= "walk" then ensureFly() end
                hover()
                local r = hrp()
                if r then r.CFrame = CFrame.new(r.Position, Vector3.new(tr.Position.X, r.Position.Y, tr.Position.Z)) end
                local hv = FIGHT.heavy(tg, "contrato")
                if not hv then FIGHT.shoot(tr) end
                if not hv and os.clock() - lastSkill > 1.2 then
                    lastSkill = os.clock()
                    key(SKILLS[si]); si = si % #SKILLS + 1
                end
            end
            task.wait(0.12)
        end
        return killed
    end
    local function clearSide(maxTime, rad)
        if NO_FIGHT then
            -- sem combate: so desvia e segue (o veu as vezes libera sozinho)
            status("Sem combate: ignorando as maldicoes")
            veilAt = 0
            task.wait(1)
            return
        end
        -- navegacao chamada de dentro da luta (porta trancada) nao abre outra luta por cima
        if FIGHT.busy then return end
        FIGHT.busy = true
        local fs = os.clock()
        local ok, res = pcall(FIGHT.loop, maxTime or 120, rad)
        FIGHT.busy = false
        FIGHT.spent = FIGHT.spent + (os.clock() - fs)
        hover()
        veilAt = 0
        if not ok then error(res, 0) end
        status("Lado limpo (" .. tostring(res) .. " mortas)")
        task.wait(0.3)
    end

    -- PORTAS v18: o problema era o SERVIDOR achar que voce estava em outro lugar
    -- (voo rapido/teleporte => posicao no servidor atrasada => "veil holds you in").
    -- Agora: chega voando, ANDA normal os ultimos metros, fica parado pra sincronizar
    -- e so entao aperta. Se vier a mensagem do veu, espera sincronizar e tenta de novo.
    local function groundUnder(pos)
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {char()}
        local hit = workspace:Raycast(pos + Vector3.new(0, 4, 0), Vector3.new(0, -25, 0), rp)
        return hit and hit.Position
    end
    local function walkTo(pos, sec)
        stopFly()
        local h = hum(); if not h then return end
        local t0 = os.clock()
        h:MoveTo(pos)
        local jumped = false
        local best, lastProg = math.huge, os.clock()
        while os.clock() - t0 < (sec or 3) do
            local me = myPos()
            if not me then break end
            local fd = (Vector3.new(me.X, 0, me.Z) - Vector3.new(pos.X, 0, pos.Z)).Magnitude
            if fd < 2.5 then break end
            if fd < best - 0.3 then best = fd; lastProg = os.clock() end
            if os.clock() - lastProg > 0.7 and not jumped then jumped = true; h.Jump = true end
            h:MoveTo(pos)
            keepSprint()
            task.wait(0.08)
        end
        sprint(false)
        h:MoveTo(myPos() or pos)
    end
    local function doorOk(d, p)
        usedDoor[d.prompt] = os.clock()
        if not d.back then doorTrail[#doorTrail+1] = {arrive = p, text = d.text} end
        lastGood = p; veilAt = 0
        task.wait(0.25)
        return true
    end
    local function pressDoor(pp)
        local hd = pp.HoldDuration or 0
        pcall(function() pp.RequiresLineOfSight = false end)
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
        pcall(function() pp:InputHoldBegin() end)
        task.wait(hd + 0.35)
        pcall(function() pp:InputHoldEnd() end)
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
        if fireproximityprompt then pcall(fireproximityprompt, pp) end
    end
    local function useDoor(d)
        if not (d and d.prompt and d.prompt.Parent) then return false end
        status("Porta -> " .. tostring(d.text))
        -- 1) chegar perto voando pelo caminho
        local me = myPos(); if not me then return false end
        if (me - d.pos).Magnitude > 16 then travelLocal(d.pos, 14) end
        -- 2) ponto em pe na frente da porta, do lado em que estou
        me = myPos(); if not me then return false end
        local flat = Vector3.new(me.X - d.pos.X, 0, me.Z - d.pos.Z)
        local dir = flat.Magnitude > 0.1 and flat.Unit or Vector3.new(0, 0, 1)
        local spot = d.pos + dir * 3.5
        local g = groundUnder(spot)
        local stand = g and (g + Vector3.new(0, 3, 0)) or spot
        -- desce no chao perto e anda normal ate a porta
        if (me - stand).Magnitude > 22 then
            ensureFly(); flyTo(stand + dir * 12, 4, 3)
        end
        status("Porta -> andando normal os ultimos metros")
        walkTo(stand, 3.5)
        local before = myPos()
        for attempt = 1, 6 do
            if not (alive and running) then return false end
            -- fica parado pro servidor alcancar sua posicao
            status("Porta -> " .. tostring(d.text) .. " (sincronizando " .. attempt .. "/6)")
            local h = hum()
            task.wait(attempt == 1 and 0.8 or 1.5)
            local rr = hrp()
            if rr then
                rr.CFrame = CFrame.new(rr.Position, Vector3.new(d.pos.X, rr.Position.Y, d.pos.Z))
            end
            local tPress = os.clock()
            veilAt = 0
            pressDoor(d.prompt)
            local p = waitJump(before, 2)
            if p then return doorOk(d, p) end
            if veilAt >= tPress then
                -- mensagem do veu: servidor ainda acha que voce esta longe, ou o lado nao esta limpo
                if attempt >= 4 and #curseList(200) > 0 and not NO_FIGHT then
                    status("Porta trancada mesmo: limpando maldicoes")
                    return "locked"
                end
                -- da uma andadinha (gera movimento normal pro servidor)
                local m2 = myPos()
                if m2 and h then
                    walkTo(m2 + dir * 3, 0.8)
                    walkTo(stand, 1)
                end
            end
        end
        usedDoor[d.prompt] = os.clock()
        return false
    end

    -- NAVEGACAO principal: portas certas + setas + pathfinding
    local function navigate(target, arrive, maxTime, abort)
        arrive = arrive or 5; maxTime = maxTime or 60
        local t0 = os.clock()
        local bad = {}
        local fails = 0
        while alive and running and os.clock() - t0 < maxTime do
            local me = myPos()
            if not me then task.wait(0.5) else
                if (me - target).Magnitude <= arrive then hover() return true end
                if abort and abort() then hover() return "abort" end
                -- modo farm: maldicao que aparece no caminho entra na luta (a luta acha o caminho de volta sozinha)
                if FIGHT.hunt and not FIGHT.busy and os.clock() - (FIGHT.lastNav or 0) > 0.6 then
                    FIGHT.lastNav = os.clock()
                    if #FIGHT.targets(S.c_kill_r or 200) > 0 then clearSide(90, S.c_kill_r or 200) end
                end

                -- 1) porta certa pelo mapa de salas
                local d, why = routeDoor(target, bad)
                if d then
                    status("Rota: porta para " .. tostring(d.text) .. " (tentativa " .. ((bad[d.prompt] or 0) + 1) .. ")")
                    local ud = useDoor(d)
                    if ud == "locked" then clearSide()
                    elseif not ud then bad[d.prompt] = (bad[d.prompt] or 0) + 1 end
                else
                    -- 2) setas do jogo (sabem passar pelas portas)
                    local res, far = "none", nil
                    if (me - target).Magnitude > 25 then res, far = arrowStep() end
                    if res == "veil" then
                        goBack(); fails = fails + 1
                    elseif res == "end" then
                        local dn = far and doorNear(far, 14)
                        if dn and (bad[dn.prompt] or 0) < 3 then
                            local ud = useDoor(dn)
                            if ud == "locked" then clearSide()
                            elseif not ud then bad[dn.prompt] = (bad[dn.prompt] or 0) + 1 end
                        else
                            local r = travelLocal(target, arrive)
                            if r == "veil" then goBack(); fails = fails + 1 end
                        end
                    elseif res == true then
                        fails = 0
                    elseif res == "stuck" then
                        fails = fails + 1
                        local r = travelLocal(target, arrive)
                        if r == "veil" then goBack() end
                    else
                        -- 3) sem setas: pathfinding
                        local r = travelLocal(target, arrive)
                        if r == true then
                            fails = 0
                        else
                            if r == "veil" then goBack() end
                            fails = fails + 1
                            local hd = heuristicDoor(target)
                            if hd and (bad[hd.prompt] or 0) < 3 and fails >= 1 then
                                local ud = useDoor(hd)
                                if ud == "locked" then clearSide()
                                elseif not ud then bad[hd.prompt] = (bad[hd.prompt] or 0) + 1 end
                            end
                        end
                    end
                    if fails >= 6 then
                        -- nada de voar reto (sai da area): tenta limpar e a porta de novo
                        status("Travado - limpando e tentando a porta de novo")
                        if #curseList(200) > 0 then clearSide(60) end
                        bad = {}
                        fails = 2
                    end
                end
            end
        end
        hover()
        return false
    end
    FIGHT.nav = navigate

    ---------------- MISSAO: estado ----------------
    local function objectivesVisible()
        local g = pl.PlayerGui:FindFirstChild("Missions")
        if not g or (g:IsA("ScreenGui") and not g.Enabled) then return false end
        local root = g:FindFirstChild("Root")
        if root and root:IsA("GuiObject") and not root.Visible then return false end
        local list = root and root:FindFirstChild("Objectives") and root.Objectives:FindFirstChild("List")
        if not list then return false end
        for _, o in ipairs(list:GetDescendants()) do
            if o:IsA("TextLabel") and o.Text ~= "" and o.Visible then return true end
        end
        return false
    end
    local function inMission() return objectivesVisible() or pin(10) ~= nil end

    ---------------- CARRO ----------------
    local function guiWorldPos(b)
        local a = b.Adornee or b.Parent
        if not a then return nil end
        if a:IsA("BasePart") then return a.Position end
        if a:IsA("Attachment") then return a.WorldPosition end
        if a:IsA("Model") then local ok, cf = pcall(a.GetPivot, a) if ok then return cf.Position end end
    end
    local carCache, carT = nil, 0
    local function labelIsCar(o)
        local t = (o.Text or ""):lower():gsub("%s+", "")
        if t:find("leavesin", 1, true) then return true end
        t = (o.Text or ""):lower()
        for _, w in ipairs(CAR_WORDS) do if t:find(w, 1, true) then return true end end
        return t == "entre" or t == "enter"
    end
    local CAR_NAME_WORDS = {"car", "limo", "vehicle", "sedan", "black", "carro", "ride"}
    local function carModelPos(m)
        -- procura o anel / zona de entrada dentro do carro
        for _, p in ipairs(m:GetDescendants()) do
            if p:IsA("BasePart") then
                local n = p.Name:lower()
                if n:find("ring") or n:find("enter") or n:find("zone") or n:find("trigger") or n:find("board") or n:find("anel") then
                    return p.Position
                end
            end
        end
        local ok, cf = pcall(m.GetPivot, m)
        return ok and cf.Position or nil
    end
    local function findCarRaw()
        local me = myPos()
        local best, bd
        local markerSeen = false
        -- 0) jeito certo (descoberto no diagnostico): Workspace.PickupClient.MissionLimo_xxx
        --    e o timer PlayerGui.PickupTimer.Countdown (Adornee = Root do carro)
        local pt = pl.PlayerGui:FindFirstChild("PickupTimer")
        local cd = pt and pt:FindFirstChild("Countdown")
        if cd and cd:IsA("BillboardGui") and cd.Enabled and cd.Adornee then
            local p = guiWorldPos(cd)
            if p then return p end
        end
        local pc = workspace:FindFirstChild("PickupClient")
        if pc then
            for _, m in ipairs(pc:GetChildren()) do
                if m:IsA("Model") and m.Name:lower():find("limo") then
                    local root = m:FindFirstChild("Root", true)
                    if root and root:IsA("BasePart") then return root.Position end
                    local ok, cf = pcall(m.GetPivot, m)
                    if ok then return cf.Position end
                end
            end
        end
        -- 1) marcador "Entre / LEAVES IN" (pode estar no PlayerGui ou no workspace)
        local function scanLabels(root)
            for _, o in ipairs(root:GetDescendants()) do
                if o:IsA("TextLabel") and o.Text ~= "" and labelIsCar(o) then
                    markerSeen = true
                    local b = o:FindFirstAncestorWhichIsA("BillboardGui")
                    local p = b and guiWorldPos(b)
                    if p then
                        local d = me and (p - me).Magnitude or 0
                        if not bd or d < bd then best, bd = p, d end
                    end
                end
            end
        end
        scanLabels(pl.PlayerGui)
        if best then return best end
        -- Daqui pra baixo sao chutes que varrem o workspace inteiro (e rodam varias vezes por segundo durante a
        -- navegacao): pegavam um carro qualquer da cidade como "carro do contrato" e davam lag. Desligado por padrao.
        if S.c_carscan ~= true then return nil end
        scanLabels(workspace)
        if best then return best end
        -- 2) nome lembrado
        if env.KAGE_CARNAME then
            local m = workspace:FindFirstChild(env.KAGE_CARNAME, true)
            if m and m:IsA("Model") then local p = carModelPos(m) if p then return p end end
        end
        -- 3) procura o modelo do carro (nome ou banco de veiculo) perto
        if not me then return nil end
        for _, m in ipairs(workspace:GetDescendants()) do
            if m:IsA("Model") and not Players:GetPlayerFromCharacter(m) and not m:FindFirstChildOfClass("Humanoid") then
                local n = m.Name:lower()
                local hit = m:FindFirstChildWhichIsA("VehicleSeat", true) ~= nil
                if not hit then
                    for _, w in ipairs(CAR_NAME_WORDS) do
                        if n == w or n:find("^" .. w) or n:find(w .. "$") then hit = true break end
                    end
                end
                if hit then
                    local ok, cf, size = pcall(function() local c, s2 = m:GetBoundingBox() return c, s2 end)
                    if ok and cf and size and size.Magnitude > 10 and size.Magnitude < 80 then
                        local d = (cf.Position - me).Magnitude
                        if d < 600 and (not bd or d < bd) then best, bd = m, d end
                    end
                end
            end
        end
        if best then
            env.KAGE_CARNAME = best.Name
            print("[Kage] carro achado pelo modelo: " .. best:GetFullName())
            return carModelPos(best)
        end
        if markerSeen then
            print("[Kage] marcador do carro na tela, mas sem posicao no mundo")
            if not env.KAGE_CARDIAG and writefile then
                env.KAGE_CARDIAG = true
                task.spawn(function()
                    local out = {}
                    local function add(x) out[#out+1] = x end
                    local function at(o)
                        local t = {}
                        for k, v in pairs(o:GetAttributes()) do t[#t+1] = k .. "=" .. tostring(v) end
                        return table.concat(t, ", ")
                    end
                    add("== GUIs com o texto do carro ==")
                    for _, root in ipairs({pl.PlayerGui, workspace}) do
                        for _, o in ipairs(root:GetDescendants()) do
                            if o:IsA("TextLabel") and o.Text ~= "" and labelIsCar(o) then
                                add(o:GetFullName() .. ' "' .. o.Text .. '"')
                                local p = o.Parent
                                for i = 1, 5 do
                                    if not p then break end
                                    add("   pai " .. i .. ": " .. p.ClassName .. " " .. p:GetFullName() .. " | attrs: " .. at(p) ..
                                        ((p:IsA("BillboardGui")) and (" | Adornee=" .. tostring(p.Adornee)) or ""))
                                    for _, c in ipairs(p:GetChildren()) do
                                        if c:IsA("ValueBase") then add("      valor " .. c.Name .. " = " .. tostring(c.Value)) end
                                    end
                                    p = p.Parent
                                end
                            end
                        end
                    end
                    add("== MissionMarkers ==")
                    local mm = pl.PlayerGui:FindFirstChild("MissionMarkers")
                    if mm then
                        for _, o in ipairs(mm:GetDescendants()) do
                            add(o.ClassName .. " " .. o:GetFullName() .. " | " .. at(o) ..
                                (o:IsA("TextLabel") and (' "' .. o.Text .. '"') or "") ..
                                (o:IsA("BillboardGui") and (" Adornee=" .. tostring(o.Adornee)) or ""))
                        end
                    end
                    add("== modelos grandes a ate 400 studs (fora do mapa fixo) ==")
                    local me = myPos()
                    local list = {}
                    for _, m in ipairs(workspace:GetDescendants()) do
                        if m:IsA("Model") and me and not m:IsDescendantOf(workspace:FindFirstChild("Map") or game) then
                            local ok, cf, sz = pcall(function() local c, z = m:GetBoundingBox() return c, z end)
                            if ok and cf and sz and sz.Magnitude > 8 and sz.Magnitude < 100 then
                                local d = (cf.Position - me).Magnitude
                                if d < 400 then list[#list+1] = {m = m, d = d, sz = sz} end
                            end
                        end
                    end
                    table.sort(list, function(a2, b2) return a2.d < b2.d end)
                    for i = 1, math.min(#list, 40) do
                        local e = list[i]
                        add(string.format("%.0f studs | %s | tam %.0f,%.0f,%.0f | %s", e.d, e.m:GetFullName(), e.sz.X, e.sz.Y, e.sz.Z, at(e.m)))
                    end
                    writefile("GameDump_" .. game.PlaceId .. "/carro.txt", table.concat(out, "\n"))
                    print("[Kage] diagnostico do carro salvo em carro.txt")
                end)
            end
        end
    end
    local function findCar()
        if os.clock() - carT > 0.5 then carT = os.clock(); carCache = findCarRaw() end
        return carCache
    end

    -- espera o carro PARAR (ele chega andando) e sempre usa a posicao atual dele
    local function waitCarStopped(maxT)
        local t0 = os.clock()
        local last = findCarRaw()
        local still = 0
        while alive and running and os.clock() - t0 < (maxT or 20) do
            task.wait(0.3)
            local p = findCarRaw()
            if not p then return last end
            if last and (p - last).Magnitude < 0.8 then
                still = still + 0.3
                if still >= 0.9 then return p end
            else
                still = 0
                status("Esperando o carro estacionar...")
            end
            last = p
        end
        return last
    end
    local function enterCar(carPos)
        carPos = waitCarStopped(20) or carPos
        if not carPos then return end
        status("Indo ate o carro")
        for tries = 1, 3 do
            local target = carPos
            navigate(target, 15, 40, function()
                local p = findCarRaw()
                if p and (p - target).Magnitude > 8 then carPos = p return true end
            end)
            local p = findCarRaw()
            if p and (p - carPos).Magnitude > 8 then
                carPos = waitCarStopped(10) or p
            else
                break
            end
        end
        walkTo(findCarRaw() or carPos, 3)
        local h = hum()
        for i = 1, 25 do
            if not (alive and running) then return end
            carPos = findCarRaw() or carPos
            if h then h:MoveTo(carPos) end
            local r = hrp()
            if r and MOVE_MODE == "fly" and (r.Position - carPos).Magnitude > 4 then
                r.CFrame = r.CFrame:Lerp(CFrame.new(carPos + Vector3.new(0, 2.5, 0)), 0.5)
            end
            fire("MissionAction", "black")
            task.wait(0.4)
            if objectivesVisible() and i > 5 then return true end
        end
    end

    ---------------- ACEITAR / PEDIR ----------------
    local function acceptCall(sec)
        status("Aceitando ligacao (E + remotes)")
        local t0, lastR = os.clock(), 0
        while alive and running and os.clock() - t0 < sec do
            pressE(0.05)
            if os.clock() - lastR > 1 then
                lastR = os.clock()
                fire("MissionAction", "answer")
                fire("MissionAction", "go")
            end
            if inMission() then return "mission" end
            if os.clock() - t0 > 2 and findCar() then return "car" end
            task.wait(0.25)
        end
    end
    ---------------- JUJUTSU TECH (subir grade) ----------------
    -- Conta "enrolled" (feiticeiro): o trabalho vem batendo ponto no celular (N -> app Jujutsu Tech -> Clock In)
    -- e o Ijichi liga quando tem job (Titan.Library/Guide). Jobs dao grade EXP; a avaliacao de grade tambem
    -- e um job depois de bater ponto. O remote do Clock In (Remotes.Job) nao foi medido: aperta o botao da
    -- tela por dentro (conexoes do botao), pelo texto.
    local JT = {lastClock = 0}
    function JT.shown(o)
        while o and o:IsA("GuiObject") do
            if not o.Visible then return false end
            o = o.Parent
        end
        return o ~= nil and (not o:IsA("LayerCollector") or o.Enabled)
    end
    function JT.textOf(b)
        local t = b:IsA("TextButton") and b.Text or ""
        for _, d in ipairs(b:GetDescendants()) do
            if d:IsA("TextLabel") or d:IsA("TextButton") then t = t .. " " .. d.Text end
        end
        return t:lower()
    end
    function JT.button(words, notWords)
        for _, b in ipairs(pl.PlayerGui:GetDescendants()) do
            if b:IsA("GuiButton") and b.AbsoluteSize.X > 10 and JT.shown(b) then
                local t = JT.textOf(b)
                local bad = false
                for _, w in ipairs(notWords or {}) do if t:find(w, 1, true) then bad = true break end end
                if not bad then
                    for _, w in ipairs(words) do if t:find(w, 1, true) then return b, t end end
                end
            end
        end
    end
    function JT.press(b)
        local n = 0
        if getconnections then
            for _, sig in ipairs({"MouseButton1Down", "MouseButton1Up", "MouseButton1Click", "Activated"}) do
                local okS, s = pcall(function() return b[sig] end)
                if okS and typeof(s) == "RBXScriptSignal" then
                    local okL, list = pcall(getconnections, s)
                    for _, cn in ipairs((okL and type(list) == "table") and list or {}) do
                        if pcall(function() cn:Fire() end) or (cn.Function and pcall(cn.Function)) then n = n + 1 end
                    end
                end
            end
        end
        if n == 0 and firesignal then
            pcall(firesignal, b.MouseButton1Click); pcall(firesignal, b.Activated)
            n = 1
        end
        return n > 0
    end
    function JT.visibleButtons()
        local out = {}
        for _, b in ipairs(pl.PlayerGui:GetDescendants()) do
            if b:IsA("GuiButton") and JT.shown(b) then
                local t = JT.textOf(b):gsub("%s+", " ")
                if t ~= "" and t ~= " " then out[#out+1] = b:GetFullName() .. ' "' .. t:sub(1, 60) .. '"' end
            end
        end
        return out
    end
    function JT.clockIn()
        status("Jujutsu Tech: batendo ponto (Clock In)")
        local b = JT.button({"clock in"}, {"clock out"})
        local opened = false
        if not b then
            key(Enum.KeyCode.N)   -- abre o celular
            opened = true
            local t0 = os.clock()
            while alive and running and os.clock() - t0 < 3 do
                b = JT.button({"clock in"}, {"clock out"})
                if b then break end
                if JT.button({"clock out"}) then
                    status("Ja esta com o ponto batido - esperando o Ijichi ligar")
                    task.wait(0.4) key(Enum.KeyCode.N)
                    return true
                end
                local app = JT.button({"jujutsu"}, {"clock out"})
                if app then JT.press(app) task.wait(0.6) end
                task.wait(0.3)
            end
        end
        if b then
            JT.press(b)
            status("Clock In apertado - esperando o Ijichi ligar")
        else
            -- nao achou: grava os botoes visiveis pra medir o nome certo
            local list = JT.visibleButtons()
            pcall(function()
                writefile("GameDump_" .. game.PlaceId .. "/celular_botoes.txt", table.concat(list, "\n"))
            end)
            status("Clock In nao achado no celular - botoes visiveis salvos em celular_botoes.txt")
        end
        if opened then task.wait(0.4) key(Enum.KeyCode.N) end   -- fecha o celular
        return b ~= nil
    end

    local function requestContract()
        if S.c_source == "jujutsu" then
            -- bate ponto de novo so de tempos em tempos (depois de bater, o jogo liga quando tem job)
            if os.clock() - JT.lastClock > 240 then
                JT.lastClock = os.clock()
                JT.clockIn()
            else
                status("Ponto batido - esperando o Ijichi ligar")
            end
            return
        end
        status("Pedindo contrato Kagemura")
        fire("Contracts", "Side")
    end

    ---------------- ITEM ----------------
    local promptCache, promptT = {}, 0
    local function allPrompts()
        if os.clock() - promptT > 3 then
            promptT = os.clock()
            local t = {}
            for _, o in ipairs(workspace:GetDescendants()) do
                if o:IsA("ProximityPrompt") then t[#t+1] = o end
            end
            promptCache = t
        end
        return promptCache
    end
    local function itemPromptNear(center, rad)
        local best, bd
        for _, pp in ipairs(missionPrompts("item")) do
            local p = promptPos(pp)
            if p then
                local d = (p - center).Magnitude
                if d <= rad and (not bd or d < bd) then best, bd = pp, d end
            end
        end
        if best then return best end
        -- reserva: qualquer prompt perto que nao seja porta/loot/npc
        for _, o in ipairs(allPrompts()) do
            if o.Parent and o.Enabled and isMine(o) and not isDoorPrompt(o)
                and not o:GetAttribute("LootPrompt") and not isNpcPrompt(o) then
                local p = promptPos(o)
                if p then
                    local d = (p - center).Magnitude
                    if d <= math.min(rad, 30) and (not bd or d < bd) then best, bd = o, d end
                end
            end
        end
        return best
    end

    -- fica em pe do lado do prompt e segura E de verdade (rapido)
    local function standAndHold(pp, p)
        local r = hrp(); if not r then return end
        local me = r.Position
        local flat = Vector3.new(me.X - p.X, 0, me.Z - p.Z)
        local dir = flat.Magnitude > 0.1 and flat.Unit or Vector3.new(0, 0, 1)
        local spot = p + dir * 2.5
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {char()}
        local hit = workspace:Raycast(spot + Vector3.new(0, 4, 0), Vector3.new(0, -20, 0), rp)
        local stand = hit and (hit.Position + Vector3.new(0, 3, 0)) or (spot + Vector3.new(0, 1.5, 0))
        if (me - stand).Magnitude > 22 then ensureFly(); flyTo(stand + dir * 12, 4, 3) end
        walkTo(stand, 3.5)
        local rr = hrp()
        if rr then rr.CFrame = CFrame.new(rr.Position, Vector3.new(p.X, rr.Position.Y, p.Z)) end
        task.wait(0.4)
        local hd = pp.HoldDuration or 0
        pcall(function() pp.RequiresLineOfSight = false end)
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
        pcall(function() pp:InputHoldBegin() end)
        if fireproximityprompt then pcall(fireproximityprompt, pp) end
        task.wait(hd + 0.35)
        pcall(function() pp:InputHoldEnd() end)
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
    end

    local function grabItem(pp)
        local p = promptPos(pp); if not p then return false end
        status("Pegando objeto: " .. tostring(pp.ObjectText) .. " (hold " .. tostring(pp.HoldDuration) .. "s)")
        local me = myPos()
        -- se esta longe, chega perto pelo caminho (portas incluidas)
        if me and (me - p).Magnitude > 25 then navigate(p, 12, 25) end
        for i = 1, 4 do
            if not (pp and pp.Parent and pp.Enabled) then return true end
            standAndHold(pp, p)
            task.wait(0.2)
            if not (pp.Parent and pp.Enabled) then return true end
            local P = pin(5)
            if P and P.kind:find("exit") then return true end
        end
        return not (pp.Parent and pp.Enabled)
    end

    local function searchArea(center)
        status("Procurando objeto na area")
        local cR = regionAt(center)
        local ring, ang = 12, 0
        local t0 = os.clock()
        while alive and running and os.clock() - t0 < 60 do
            local pp = itemPromptNear(myPos() or center, 45) or itemPromptNear(center, SEARCH_RADIUS)
            if pp then return pp end
            local P = pin(5)
            if P and not P.kind:find("search") then return nil end
            local pt = center + Vector3.new(math.cos(ang) * ring, 0, math.sin(ang) * ring)
            ang = ang + math.pi / 3
            if ang >= math.pi * 2 then ang = 0; ring = ring + 12 end
            if ring > SEARCH_RADIUS then ring = 12 end
            if not cR or regionAt(pt) == cR then
                local r = travelLocal(pt, 5)
                if r == "veil" then goBack() end
            end
        end
    end

    local function lootBags()
        if not LOOT_BAGS then return end
        local me = myPos(); if not me then return end
        local myR = regionAt(me)
        for _, pp in ipairs(missionPrompts("loot")) do
            local p = promptPos(pp)
            if p and (p - me).Magnitude < 150 and (not myR or regionAt(p) == myR) then
                status("Loot: " .. tostring(pp.ObjectText))
                if travelLocal(p, 5) == true then usePrompt(pp) task.wait(0.3) end
            end
        end
    end

    ---------------- MISSAO ----------------
    -- volta pelas mesmas portas que entrou (a porta de volta fica perto de onde chegou)
    local function retraceDoors()
        local tries = 0
        while alive and running and #doorTrail > 0 and tries < 8 do
            tries = tries + 1
            local step = doorTrail[#doorTrail]
            local back = doorNear(step.arrive, 45)
            if not back then
                -- reserva: porta da sala atual mais perto do ponto de chegada
                local me = myPos(); local myR = me and regionAt(me)
                local bd
                for _, d in ipairs(getDoors()) do
                    if (not myR or d.from == myR) then
                        local dd = (d.pos - step.arrive).Magnitude
                        if not bd or dd < bd then back, bd = d, dd end
                    end
                end
            end
            if not back then table.remove(doorTrail) break end
            status("Voltando pela porta: " .. tostring(back.text))
            back.back = true
            if not (env.KAGE_DOORFAR or env.KAGE_DOORTP) then
                local ok = travelLocal(step.arrive + Vector3.new(0, FLY_HEIGHT, 0), 5)
                if ok == "veil" then goBack() end
            end
            local ud = useDoor(back)
            if ud == "locked" then
                clearSide()
            elseif ud then
                table.remove(doorTrail)
            else
                usedDoor[back.prompt] = nil
            end
        end
    end

    local function doMission()
        local t0, lastReady, lastCurse = os.clock(), 0, 0
        doorTrail = {}
        FIGHT.spent = 0
        FIGHT.crumbs = {}
        FIGHT.hunt = not NO_FIGHT and S.c_kill ~= false
        -- o tempo lutando nao conta no limite de 6 min da missao (teto absoluto de 20 min)
        while alive and running and os.clock() - t0 - FIGHT.spent < 360 and os.clock() - t0 < 1200 do
            -- maldicoes da area: mata TODAS antes de pegar o objetivo (a menos que "Sem combate" esteja ligado)
            if FIGHT.hunt and os.clock() - lastCurse > 0.4 then
                lastCurse = os.clock()
                if #FIGHT.targets(S.c_kill_r or 200) > 0 or FIGHT.hiddenLeft(S.c_kill_r or 200) then clearSide(90, S.c_kill_r or 200) end
            end
            local P = pin(12)
            if not P then
                if not objectivesVisible() then return end
                if os.clock() - lastReady > 3 then lastReady = os.clock() fire("MissionAction", "ready") end
                local pp = itemPromptNear(myPos() or Vector3.zero, 60)
                if pp then grabItem(pp) else status("Esperando objetivo") task.wait(0.5) end
            else
                local kind, pos = P.kind, P.pos
                local function changed()
                    local Q = pin(12)
                    return Q ~= nil and Q.kind ~= kind
                end
                if kind:find("exit") then
                    -- item ja pego: fica farmando as maldicoes que forem aparecendo antes de ir embora.
                    -- Sai quando ficar S.c_linger s sem maldicao, se o timer do carro estiver acabando, ou depois de 4 min.
                    if FIGHT.hunt and S.c_farm ~= false then
                        local quiet, tl = os.clock(), os.clock()
                        while alive and running and os.clock() - quiet < (S.c_linger or 20) and os.clock() - tl < 240 and not FIGHT.carSoon() do
                            if #FIGHT.targets(S.c_kill_r or 200) > 0 or FIGHT.hiddenLeft(S.c_kill_r or 200) then
                                clearSide(90, S.c_kill_r or 200)
                                quiet = os.clock()
                            else
                                status("Farm: esperando maldicao nova (" .. math.floor((S.c_linger or 20) - (os.clock() - quiet)) .. " s)")
                                task.wait(0.5)
                            end
                        end
                    end
                    FIGHT.hunt = false
                    if FIGHT.crumbs[1] then status("Voltando pela entrada (rastro da missao)") FIGHT.walkCrumbs(FIGHT.crumbs[1]) end
                    lootBags()
                    retraceDoors()
                    status("Voltando ao carro")
                    local car = findCar() or pos
                    navigate(car, 8, 60)
                    enterCar(findCar() or car)
                    local tw = os.clock()
                    while alive and running and objectivesVisible() and os.clock() - tw < 15 do
                        fire("MissionAction", "black") task.wait(0.5)
                    end
                    status("Contrato concluido")
                    return true
                elseif kind:find("item_item") or (kind:find("item") and not kind:find("search")) then
                    status("Indo ao objeto")
                    local pp = itemPromptNear(pos, 25)
                    if not pp then
                        navigate(pos, 6, 60, function() return changed() or itemPromptNear(pos, 25) ~= nil end)
                        pp = itemPromptNear(pos, 25)
                    end
                    if pp then grabItem(pp) else task.wait(0.3) end
                else
                    status("Indo a area de busca")
                    local pp
                    local nr = navigate(pos, 8, 60, function()
                        return changed() or itemPromptNear(myPos() or pos, 30) ~= nil
                    end)
                    pp = itemPromptNear(myPos() or pos, 30)
                    if not pp and nr ~= "abort" then pp = searchArea(pos) end
                    if pp then grabItem(pp) end
                end
            end
            task.wait(0.05)
        end
    end

    ---------------- CICLO ----------------
    local function detectState()
        if inMission() then return "mission" end
        if findCar() then return "car" end
        return "idle"
    end

    local function runContract()
        local st = detectState()
        status("Etapa detectada: " .. st)
        if st == "idle" and API.bankHold and API.bankHold() then
            status("Peca pra guardar no cofre - indo ao bau antes do proximo contrato")
            task.wait(0.5)
            return
        end
        if st == "idle" then
            requestContract()
            st = acceptCall(S.c_source == "jujutsu" and 45 or 15) or "idle"
            if st == "idle" then
                local t0 = os.clock()
                while alive and running and os.clock() - t0 < 10 do
                    if findCar() then st = "car" break end
                    if inMission() then st = "mission" break end
                    pressE(0.05); fire("MissionAction", "answer"); fire("MissionAction", "go")
                    task.wait(0.5)
                end
            end
        end
        if st ~= "idle" then FIGHT.phase = st end   -- chamada aceita / carro / missao: nao pode ser interrompido
        if st == "car" then
            local car = findCar()
            if car then
                enterCar(car)
                local t0 = os.clock()
                while alive and running and not inMission() and os.clock() - t0 < 25 do
                    fire("MissionAction", "ready"); fire("MissionAction", "black")
                    task.wait(1)
                end
                if inMission() then st = "mission" end
            end
        end
        if st == "mission" then
            doMission()
            FIGHT.hunt = false
            stopFly()
            task.wait(1.5)
        else
            task.wait(1)
        end
        FIGHT.phase = "idle"
    end

    ---------------- CONTROLE (hub) ----------------
    local M = {}
    function M.setRunning(v)
        FIGHT.area = false
        running = v
        if v then refreshCfg() status("ligado") else FIGHT.healRelease() stopFly() status("parado") end
    end
    -- contrato em andamento (carro chegando, dentro do carro ou na missao): o modo automatico nao interrompe.
    -- inMission le a tela do jogo, entao vale tambem pra missao que voce comecou na mao.
    function M.busy()
        return (running and (FIGHT.phase or "idle") ~= "idle") or inMission()
    end
    function M.kill()
        alive = false; running = false
        FIGHT.healRelease()
        stopFly()
        for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
    end
    -- AUTO FARM DE AREA: voa a uma boa distancia acima/atras do inimigo mais perto e atira ate morrer; proximo.
    -- Inimigos: modelos em workspace.World.Entities com Humanoid vivo que nao sao jogadores.
    -- "So maldicoes" (padrao): so Faction = "Curse" (medido). Desligado: qualquer NPC ali (inclui gente da cidade!).
    function FIGHT.enemies(rad)
        local me = myPos(); if not me then return {} end
        local out = {}
        local w = workspace:FindFirstChild("World")
        local ents = w and w:FindFirstChild("Entities")
        if not ents then return out end
        local P = game:GetService("Players")
        for _, m in ipairs(ents:GetChildren()) do
            if m:IsA("Model") and m ~= char() and not P:GetPlayerFromCharacter(m)
                and (S.a_curse == false and m:GetAttribute("Faction") ~= "Civilian" or m:GetAttribute("Faction") == "Curse")
                and (FIGHT.skip[m] or 0) < os.clock() then
                local h = m:FindFirstChildOfClass("Humanoid")
                local r = m:FindFirstChild("HumanoidRootPart")
                if h and r and h.Health > 0 then
                    local d = (r.Position - me).Magnitude
                    if d <= rad then out[#out+1] = {m = m, h = h, r = r, d = d} end
                end
            end
        end
        table.sort(out, function(a, b) return a.d < b.d end)
        return out
    end
    function FIGHT.areaStep()
        local A = FIGHT.A
        local h = hum()
        if not h or h.Health <= 0 then status("Morto - esperando renascer") task.wait(1) return end
        if FIGHT.hp() < (S.c_low or 35) / 100 or (FIGHT.limbGone(true) and os.clock() > (FIGHT.limbOff or 0)) then
            FIGHT.retreat() A.tg = nil return
        end
        local list = FIGHT.enemies(S.a_rad or 150)
        if A.tg and (A.tg.h.Health <= 0 or not A.tg.m.Parent) then A.kills = A.kills + 1 A.tg = nil end
        if not A.tg or os.clock() - A.pick > 1 then
            A.pick = os.clock()
            local nt = list[1]
            if nt and (not A.tg or nt.m ~= A.tg.m) then A.tg, A.t, A.hp = nt, os.clock(), nt.h.Health end
        end
        local tg = A.tg
        local r = hrp()
        if not tg or not r then
            ensureFly(); hover()
            status("Auto farm: nenhum inimigo em " .. (S.a_rad or 150) .. " studs - esperando (" .. A.kills .. " mortos)")
            task.wait(0.4) return
        end
        -- 10 s sem tirar vida -> pula esse por 15 s
        if tg.h.Health < A.hp - 0.5 then A.t, A.hp = os.clock(), tg.h.Health end
        if os.clock() - A.t > 10 then FIGHT.skip[tg.m] = os.clock() + 15 A.tg = nil return end
        -- posicao: acima e um pouco atras, na distancia escolhida (gira devagar pra nao ficar parado num lugar so)
        local tp = tg.r.Position
        -- por tipo de inimigo: grau especial (CurseGrade >= "Grau especial a partir de") e inimigo rapido (dash)
        -- ficam mais longe e mais alto; inimigo que te alcancou (colado) -> distancia extra por 5 s
        local hgt, dist = S.a_h or 25, (S.a_dist or 18) + FIGHT.bodyR(tg.r)
        if FIGHT.special(tg) then hgt, dist = hgt + 10, dist * 1.5 end
        if tg.r.AssemblyLinearVelocity.Magnitude > 40 then dist = dist + 8 end
        if (tg.r.Position - r.Position).Magnitude < FIGHT.bodyR(tg.r) + 5 then A.push = os.clock() + 5 end
        if os.clock() < (A.push or 0) then hgt, dist = hgt + 8, dist + 10 end
        A.ang = A.ang + 0.04
        local back = -tg.r.CFrame.LookVector
        local flat = Vector3.new(back.X, 0, back.Z)
        flat = flat.Magnitude > 0.1 and flat.Unit or Vector3.new(1, 0, 0)
        flat = (CFrame.Angles(0, math.sin(A.ang) * 0.8, 0) * CFrame.new(flat)).Position
        local want = tp + flat * dist + Vector3.new(0, hgt, 0)
        ensureFly()
        local d = want - r.Position
        local stepTo = d.Magnitude > 4 and (r.Position + d.Unit * math.min(d.Magnitude, 8)) or r.Position
        r.CFrame = CFrame.new(stepTo, tp)
        if bv then bv.Velocity = Vector3.zero end
        local hv = FIGHT.heavy(tg, "area")
        if not hv then FIGHT.shoot(tg.r) end
        if not hv and os.clock() - A.skill > 1.2 and (r.Position - want).Magnitude < 12 then
            A.skill = os.clock()
            A.si = A.si % #SKILLS + 1
            key(SKILLS[A.si])
        end
        status(string.format("Auto farm: atacando do alto (%d inimigos perto, %d mortos)", #list, A.kills))
        task.wait(0.08)
    end
    FIGHT.A = {tg = nil, pick = 0, t = 0, hp = 0, kills = 0, ang = 0, skill = 0, si = 1}
    function M.areaBusy() return FIGHT.A.tg ~= nil end   -- com inimigo na mira: o cofre espera
    function M.setArea(v)
        FIGHT.area = v
        FIGHT.A = {tg = nil, pick = 0, t = 0, hp = 0, kills = 0, ang = 0, skill = 0, si = 1}
        running = v
        if v then refreshCfg() status("Auto farm ligado") else FIGHT.healRelease() stopFly() status("parado") end
    end
    task.spawn(function()
        while alive do
            if running and FIGHT.area then
                refreshCfg()
                local ok, err = pcall(FIGHT.areaStep)
                if not ok then status("ERRO: " .. tostring(err):sub(1, 140)) task.wait(1) end
            elseif running then
                refreshCfg()
                local ok, err = pcall(runContract)
                if not ok then
                    warn("[Contrato] erro: " .. tostring(err))
                    status("ERRO: " .. tostring(err):sub(1, 140))
                    stopFly() task.wait(1)
                end
            else
                if bv or bg then stopFly() end   -- voo recriado depois do "parar": nao deixa preso no ar
                task.wait(0.3)
            end
        end
    end)
    return M

end

local function BossModule(API, S)
    local FLY_SPEED, LOW_HP, SAFE_HP, ESCAPE_HEIGHT = 70, 0.35, 0.9, 140
    local HEAL_KEY      = Enum.KeyCode.Six
    local SKILL_KEYS    = {Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four}
    local SKILL_EVERY   = 1.3
    local DOMAIN_KEY    = Enum.KeyCode.Five
    local DOMAIN_EVERY  = 45
    local USE_SKILLS, USE_DOMAIN, USE_HEAL = true, true, true
    local BEHIND_DIST   = 4
    local SEARCH_RANGE  = 3000
    local BOSS_LIST = {
        {id = "mission", label = "Boss de missao", words = {}},
        {id = "yuta",    label = "Yuta Okkotsu",  words = {"yuta", "okkotsu", "rika"}},
        {id = "meimei",  label = "Mei Mei",       words = {"mei mei", "meimei"}},
        {id = "maki",    label = "Maki Zen'in",   words = {"maki"}},
        {id = "hanami",  label = "Hanami",        words = {"hanami"}},
        {id = "jogo",    label = "Jogo",          words = {"jogo"}},
        {id = "toji",    label = "Toji Fushiguro", words = {"toji"}},
        {id = "naoya",   label = "Naoya",         words = {"naoya"}},
        {id = "choso",   label = "Choso",         words = {"choso"}},
        {id = "mammoth", label = "Maldicao Mamute", words = {"mammoth", "giant centipede", "ice serpent", "reaper mantis", "spider mother"}},
    }
    -- MALDICOES MAMUTE (dados do jogo: Titan.SpecialEncounters)
    --  aparecem pra quem esta DENTRO da area: a cada 30s, 18% de chance (Cedar Deep: PlaceRate 0.3)
    --  depois que uma aparece: 10 min sem nascer de novo (Cedar Deep: 30 min); vai embora se ninguem lutar em ~60s
    local MAMMOTH_PLACES = {
        {id = "school",   name = "The Abandoned High School", mob = "Giant Centipede", lvl = 30,
         stand = Vector3.new(1019, 3, -95),       box = {865, 1163, -222, 83},
         fight = Vector3.new(1048.98, 52.99, -12.30)},   -- ponto ideal salvo por voce
        {id = "hospital", name = "The Old Hospital",          mob = "Spider Mother",   lvl = 32,
         stand = Vector3.new(-351, 39, 216.8),    box = {-420, -270, 190, 375}},
        {id = "cedar",    name = "The Cedar Deep",            mob = "Reaper Mantis",   lvl = 36,
         stand = Vector3.new(-1449, 28, -261),    box = {-1860, -1280, -560, 40}},
        {id = "lake",     name = "The Frozen Lake",           mob = "Ice Serpent",     lvl = 40,
         stand = Vector3.new(300, 37, -2860),     box = {95, 525, -3185, -2620},
         fight = Vector3.new(303, 60, -2845)},   -- fixo: ~55 studs do centro da arena, 27 acima do gelo
    }
    -- regras do jogo (SpecialEncounters.K): Cooldown 600 POR AREA (Cedar Deep 1800),
    -- Gap 240 = intervalo minimo entre mamutes no servidor
    local mamPlaceCD, mamGapUntil = {}, 0
    local bossCD = {}
    -- HANAMI: fica dentro da HanamiRoom (The Old Grove). Entra pelo portao de nevoa:
    -- Map.Setup.HanamiRoom.MistGate  prompt "Pass through the mist" (MistGatePrompt)
    local HANAMI_GATE = Vector3.new(-2855, 27.2, 532)
    local HANAMI_OUTSIDE = Vector3.new(-2855, 27, 541)   -- lado de fora, na frente do portao   -- boss de desafio morto/indisponivel: nao volta ate renascer
    -- PORTOES DE NEVOA em geral (Hanami, caverna do Jogo...): prompt "Pass through the mist" (atributo
    -- MistGatePrompt, medido no Hanami; o do Jogo tem o mesmo texto no print). Cada portao visto e gravado em
    -- S.gates (fica salvo), entao depois o farm sabe chegar mesmo com a caverna ainda nao carregada.
    -- force = noclip forcado perto de portao (entrada/saida de caverna nao prende na parede/teto).
    local GATE = {t = 0, force = false}
    local function markMammothSpawn(pos)
        local best, bd
        for _, mp in ipairs(MAMMOTH_PLACES) do
            local d = (mp.stand - pos).Magnitude
            if not bd or d < bd then best, bd = mp, d end
        end
        if best and bd < 500 and not (mamPlaceCD[best.id] and mamPlaceCD[best.id] > os.clock() + 60) then
            mamPlaceCD[best.id] = os.clock() + (best.id == "cedar" and 1800 or 600)
            mamGapUntil = os.clock() + 240
        end
    end
    local START_WORDS   = {"challenge","fight","duel","desafi","lutar","batalha","enfrentar","start","begin","comecar"}
    local ANTI_STUN     = true
    local DEBUG         = true
    local pl = game:GetService("Players").LocalPlayer
    local SUKUNA, SUKUNA_HP, SUKUNA_CD, SKILL_HOLD, CE_LOW = false, 0.15, 900, 0.3, 0.25
    local SUKUNA_KEY = Enum.KeyCode.Seven
    local CHARGE_KEY = Enum.KeyCode.C
    local function refreshCfg()
        local special = tostring(pl:GetAttribute("Special") or "")
        if S.b_sukuna == nil then SUKUNA = special:lower():find("sukuna") ~= nil else SUKUNA = S.b_sukuna end
        SUKUNA_HP = (S.b_suk_hp or 19) / 100
        SUKUNA_CD = S.b_suk_cd or 900
        SKILL_HOLD = S.b_hold or 0.3
        CE_LOW = (S.b_ce_low or 25) / 100
        FLY_SPEED = S.b_speed or 70
        LOW_HP = (S.b_low or 35) / 100
        SAFE_HP = (S.b_safe or 90) / 100
        ESCAPE_HEIGHT = S.b_height or 140
        USE_SKILLS = S.b_skills ~= false
        USE_DOMAIN = S.b_domain ~= false
        USE_HEAL = S.b_heal ~= false
        ANTI_STUN = S.antistun ~= false
    end
    refreshCfg()
    local env     = (getgenv and getgenv()) or _G
    local Players = game:GetService("Players")
    local RunS    = game:GetService("RunService")
    local UIS     = game:GetService("UserInputService")
    local VIM     = game:GetService("VirtualInputManager")

    local alive, running = true, false
    local conns = {}
    local function C(c) conns[#conns+1] = c return c end

    local mode = "boss"   -- "boss" ou "raid" (o hub escolhe qual farm esta ligado)
    local function status(s)
        GATE.lastStatus = s
        API.bossBeat = os.clock()   -- sinal de vida pro vigia do ciclo (qualquer status conta, mesmo repetido)
        API.status(mode == "raid" and "raid" or mode == "mat" and "mat" or "boss", s)
    end
    local collectDrops
    local wordIn
    local fixedPoint
    local nearbyCurse, defendAgainst
    local doorTrail = {}
    local hanamiInside = false   -- passou pelo portao de nevoa pra dentro
    local exitDoors
    local inHanamiRoom, exitHanamiRoom

    ---------------- PERSONAGEM ----------------
    local function char() return pl.Character end
    local function hrp() local c = char() return c and c:FindFirstChild("HumanoidRootPart") end
    local function hum() local c = char() return c and c:FindFirstChildOfClass("Humanoid") end
    local function myPos() local r = hrp() return r and r.Position end
    local function hpFrac()
        local h = hum()
        if not h or h.MaxHealth <= 0 then return 0 end
        return h.Health / h.MaxHealth
    end

    ---------------- VOO ----------------
    local flying = false
    local bv, bg
    local function ensureFly()
        local r = hrp(); if not r then return false end
        if not bv or bv.Parent ~= r then
            if bv then pcall(function() bv:Destroy() end) end
            bv = Instance.new("BodyVelocity"); bv.Name = "KageFlyV"
            bv.MaxForce = Vector3.new(1e9, 1e9, 1e9); bv.Velocity = Vector3.zero; bv.Parent = r
        end
        if not bg or bg.Parent ~= r then
            if bg then pcall(function() bg:Destroy() end) end
            bg = Instance.new("BodyGyro"); bg.Name = "KageFlyG"
            bg.MaxTorque = Vector3.new(1e9, 1e9, 1e9); bg.P = 9e4; bg.CFrame = r.CFrame; bg.Parent = r
        end
        flying = true
        return true
    end
    local function hover() if bv then bv.Velocity = Vector3.zero end end
    local function stopFly()
        flying = false
        if bv then pcall(function() bv:Destroy() end) bv = nil end
        if bg then pcall(function() bg:Destroy() end) bg = nil end
    end
    -- NOCLIP: ativo enquanto voa e durante toda a viagem ate o boss
    local noclipOn = false
    local function noclipStep()
        -- sem colisao da luta so vale com o farm ligado (parou no meio da luta: nao deixa voce atravessando o chao)
        if GATE.fightNoclip and not running then GATE.fightNoclip = false end
        if not (flying or noclipOn or GATE.force) then return end   -- sem colisao da luta: so enquanto voa
        -- na luta de boss SEMPRE sem colisao: seu corpo (voo com forca enorme) encostando no boss arremessava ele
        -- (Toji/Yuta "voando"). Sem colisao nao tem empurrao.
        if S.b_noclip ~= true and not GATE.force and not GATE.fightNoclip then return end
        local c = char(); if not c then return end
        for _, p in ipairs(c:GetDescendants()) do
            if p:IsA("BasePart") and p.CanCollide then p.CanCollide = false end
        end
    end
    C(RunS.Stepped:Connect(noclipStep))
    C(RunS.Heartbeat:Connect(noclipStep))
    local function face(pos)
        local r = hrp(); if not (r and bg) then return end
        local flat = Vector3.new(pos.X - r.Position.X, 0, pos.Z - r.Position.Z)
        if flat.Magnitude > 0.3 then bg.CFrame = CFrame.lookAt(r.Position, r.Position + flat) end
    end
    -- pede pro jogo carregar o mapa em volta de p e espera no maximo sec + 0,5 s. O pedido do Roblox pode nunca voltar
    -- (22/12 14:03 a 16:40, Px_demonvx: 39 reinicios presos nele); se ja tem um sem resposta, segue sem pedir outro
    function GATE.stream(p, sec)
        local old = GATE.streamT
        if old and os.clock() - old < 60 then return false end
        local t0, done = os.clock(), false
        GATE.streamT = t0
        task.spawn(function()
            pcall(function() pl:RequestStreamAroundAsync(p, sec) end)
            done = true
            if GATE.streamT == t0 then GATE.streamT = nil end
        end)
        while not done and os.clock() - t0 < sec + 0.5 do task.wait(0.05) end
        if not done and not GATE.streamSaid then
            GATE.streamSaid = true
            if API.history then API.history("O jogo nao respondeu ao pedido de carregar o mapa - seguindo sem esperar") end
        elseif done then GATE.streamSaid = nil end
        return done
    end
    -- voa ate pos; abort() opcional para parar no meio
    local function flyTo(pos, timeout, arrive, abort, speed)
        arrive = arrive or 3; timeout = timeout or 30
        speed = speed or FLY_SPEED
        local t0 = os.clock()
        -- PRESO no voo (montanha/parede/teto na frente): 2,5 s sem chegar 3 studs mais perto -> passa por cima
        -- (sobe 25 sem colisao) e tenta de novo; 3 vezes sem resolver -> desiste (quem chamou decide o resto)
        local best, bestT, nudges = math.huge, os.clock(), 0
        while alive and running and os.clock() - t0 < timeout do
            if not ensureFly() then return false end
            if abort and abort() then hover() return "abort" end
            local r = hrp()
            local d = pos - r.Position
            local m = d.Magnitude
            if m <= arrive then hover() return true end
            if m < best - 3 then best, bestT = m, os.clock() end
            if os.clock() - bestT > 2.5 and m > 40 and not hanamiInside then   -- so em viagem (nunca dentro de sala/caverna)
                nudges = nudges + 1
                if nudges > 3 then hover() status("Preso no voo - desistindo desse caminho") return false end
                status("Preso no voo - passando por cima (" .. nudges .. "/3)")
                local f0, top = GATE.force, r.Position + Vector3.new(0, 25, 0)
                GATE.force = true
                local tn = os.clock()
                while alive and running and os.clock() - tn < 1.2 and hrp() and (top - hrp().Position).Magnitude > 3 do
                    bv.Velocity = Vector3.new(0, speed, 0) RunS.Heartbeat:Wait()
                end
                GATE.force = f0
                best, bestT = math.huge, os.clock()
            end
            bv.Velocity = d.Unit * math.min(speed, m * 6 + 8)
            face(pos)
            RunS.Heartbeat:Wait()
        end
        hover()
        return false
    end
    -- viagem longa: sobe, atravessa por cima e desce (evita paredes)
    local travelInner
    local pathTo         -- caminho possivel (Pathfinding), definido mais abaixo
    local shrineTravel   -- definido mais abaixo (teleporte pelos santuarios)
    local function travel(pos, abort)
        -- a arena do dominio (X -24000) nao e lugar pra ir voando: so o jogo leva e traz. Vale pros dois sentidos
        local dom = GATE.inDomain(myPos())
        if GATE.inDomain(pos) ~= dom then
            status("Destino do outro lado do dominio - esperando em vez de voar ate la")
            hover()
            task.wait(0.5)
            return false
        end
        local abort0 = abort
        abort = function() return GATE.inDomain(myPos()) ~= dom or (abort0 ~= nil and abort0()) end   -- o dominio te levou no meio
        noclipOn = S.b_noclip == true
        -- indo pra boca de uma caverna (portao gravado perto do destino): atravessa parede/teto no caminho
        local nearGate = false
        for _, id in ipairs({"hanami", "jogo"}) do
            local gp = GATE.fixed(id)
            if gp and (gp - pos).Magnitude < 60 then nearGate = true break end
        end
        if nearGate then GATE.force = true end
        local ok, r = pcall(travelInner, pos, abort)
        if nearGate then GATE.force = false end
        noclipOn = false
        return ok and r or false
    end
    -- descida lisa: reto ate o destino, atravessando montanha e telhado, e termina a pe se sobrou distancia
    function GATE.land(pos, abort, sp)
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {char()}
        local function floor() return workspace:Raycast(Vector3.new(pos.X, pos.Y + 8, pos.Z), Vector3.new(0, -30, 0), rp) end
        local hit = floor()
        if not hit then   -- chao ainda nao carregou: espera la em cima, no maximo 1,5 s
            hover()
            task.spawn(GATE.stream, pos, 1)
            local tw = os.clock()
            while not hit and alive and running and os.clock() - tw < 1.5 do task.wait(0.1) hit = floor() end
        end
        local land = hit and (hit.Position + Vector3.new(0, 4, 0)) or (pos + Vector3.new(0, 4, 0))
        GATE.force = true
        local a = flyTo(land, 15, 5, abort, sp)
        GATE.force = false
        if a == "abort" then return "abort" end
        local m2 = myPos()
        if m2 and (m2 - pos).Magnitude <= 6 then return true end
        if pathTo then return pathTo(pos, 4, abort) end
        return flyTo(pos, 15, 4, abort)
    end
    -- trecho da viagem no alto: parou perto do fim? nao espera o prazo, devolve "perto" e quem chamou segue
    function GATE.hop(goal, timeout, arrive, abort, sp)
        local best, bestT, calls, near = math.huge, os.clock(), 0, false
        local r = flyTo(goal, timeout, arrive, function()
            if abort and abort() then return true end
            local me = myPos()
            local m = me and (goal - me).Magnitude or math.huge
            calls = calls + 1
            if m < best - 2 then best, bestT, calls = m, os.clock(), 0 end
            near = m > arrive and m <= 40 and calls >= 5 and os.clock() - bestT > 0.6
            return near
        end, sp)
        if not near then return r end
        pcall(function()
            local me, solid = myPos(), 0
            for _, p in ipairs(char():GetDescendants()) do if p:IsA("BasePart") and p.CanCollide then solid = solid + 1 end end
            local rp = RaycastParams.new()
            rp.FilterType = Enum.RaycastFilterType.Exclude
            rp.FilterDescendantsInstances = {char()}
            local hit = workspace:Raycast(me, (goal - me).Unit * 12, rp)
            status(string.format("Parou a %d studs do ponto no alto - seguindo sem esperar | na frente: %s | pecas com colisao: %d | vel %d",
                math.floor((goal - me).Magnitude), hit and hit.Instance.Name .. " " .. tostring(hit.Material):match("[^%.]+$") or "nada",
                solid, math.floor(hrp().AssemblyLinearVelocity.Magnitude)))
        end)
        return "perto"
    end
    -- ALTURA DE VIAGEM GRAVADA (Bosses > Desafios > "Gravar altura de viagem"): sobe reto ate ela, atravessa por
    -- cima de tudo nessa altura e desce reto em cima do destino. Subida/descida com noclip (sai de caverna/teto).
    -- nil = sem altura gravada / perto demais (usa o jeito antigo)
    function GATE.cruise(pos, abort)
        local cy, me = tonumber(S.b_cruise_y), myPos()
        if not cy or not me or not running then return nil end
        local flat = Vector3.new(pos.X - me.X, 0, pos.Z - me.Z).Magnitude
        local tsp = S.b_travel or 150
        if flat <= 40 then
            if math.abs(me.Y - pos.Y) > 12 and not hanamiInside then return GATE.land(pos, abort, tsp) end
            return nil
        end
        do
            local hy = math.max(cy, me.Y)
            status(string.format("Subindo pra altura de viagem (Y %d)", math.floor(hy)))
            GATE.force = true
            local a = GATE.hop(Vector3.new(me.X, hy, me.Z), 15, 6, abort, tsp)
            if a ~= "abort" then
                task.spawn(GATE.stream, pos, 1)   -- carrega o destino enquanto atravessa, sem parar no alto
                a = GATE.hop(Vector3.new(pos.X, hy, pos.Z), flat / tsp + 20, 8, abort, tsp)
            end
            GATE.force = false
            if a == "abort" then return "abort" end
            return GATE.land(pos, abort, tsp)
        end
    end
    function travelInner(pos, abort)
        local me = myPos(); if not me then return false end
        -- longe? usa o santuario mais perto do destino (teleporte do proprio jogo)
        if S.b_shrine ~= false and shrineTravel and (pos - me).Magnitude > 450 then
            pcall(shrineTravel, pos)
            me = myPos(); if not me then return false end
        end
        local flat = Vector3.new(pos.X - me.X, 0, pos.Z - me.Z).Magnitude
        local cr = GATE.cruise(pos, abort)
        if cr ~= nil then return cr end
        if flat > 150 then
            -- rota pelo alto: sobe ate o caminho ficar livre (sem noclip, entao checa obstaculos)
            local rp = RaycastParams.new()
            rp.FilterType = Enum.RaycastFilterType.Exclude
            rp.FilterDescendantsInstances = {char()}
            local hy = math.max(me.Y, pos.Y) + 80
            for _ = 1, 6 do
                local a = Vector3.new(me.X, hy, me.Z)
                local b = Vector3.new(pos.X, hy, pos.Z)
                if not workspace:Raycast(a, b - a, rp) and not workspace:Raycast(me + Vector3.new(0, 3, 0), Vector3.new(0, hy - me.Y, 0), rp) then break end
                hy = hy + 60
            end
            local tsp = S.b_travel or 150
            GATE.force = true
            local a = GATE.hop(Vector3.new(me.X, hy, me.Z), 10, 6, abort, tsp)
            if a ~= "abort" then
                task.spawn(GATE.stream, pos, 1)
                a = GATE.hop(Vector3.new(pos.X, hy, pos.Z), flat / tsp + 20, 8, abort, tsp)
            end
            GATE.force = false
            if a == "abort" then return "abort" end
            return GATE.land(pos, abort, tsp)
        end
        if pathTo then return pathTo(pos, 4, abort) end
        return flyTo(pos, 15, 4, abort)
    end

    ---------------- ANTI STUN ----------------
    local lastAS = 0
    C(RunS.Heartbeat:Connect(function()
        if not (ANTI_STUN and running) then return end
        if os.clock() - lastAS < 0.1 then return end
        lastAS = os.clock()
        local h, r, c = hum(), hrp(), char()
        if not (h and r and c) then return end
        pcall(function()
            h:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false)
            h:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false)
            if h.WalkSpeed < 10 then h.WalkSpeed = 16 end
            h.PlatformStand = false
            for _, o in ipairs(r:GetChildren()) do
                if (o:IsA("BodyMover") or o:IsA("LinearVelocity") or o:IsA("AlignPosition") or o:IsA("VectorForce"))
                    and o.Name ~= "KageFlyV" and o.Name ~= "KageFlyG" then o:Destroy() end
            end
            for _, p in ipairs(c:GetChildren()) do
                if p:IsA("BasePart") and p.Anchored then p.Anchored = false end
            end
        end)
    end))

    ---------------- INPUT ----------------
    local function key(k, hold)
        pcall(function()
            VIM:SendKeyEvent(true, k, false, game)
            task.wait(hold or 0.05)
            VIM:SendKeyEvent(false, k, false, game)
        end)
    end

    ---------------- ENERGIA AMALDICOADA ----------------
    local Http2 = game:GetService("HttpService")
    local function attr(n)
        local v = pl:GetAttribute(n)
        if v == nil and char() then v = char():GetAttribute(n) end
        return v
    end
    local function ce() return tonumber(attr("CursedEnergy")) or 0 end
    local function ceMax() return math.max(tonumber(attr("MaxCursedEnergy")) or 100, 1) end
    local function ceFrac() return ce() / ceMax() end
    local COSTS = {}
    pcall(function()
        local cfgMod = game:GetService("ReplicatedStorage").Titan:FindFirstChild("Config")
        local cfgData = require(cfgMod)
        COSTS = cfgData.CursedEnergy.Costs or {}
    end)
    -- custo da skill no slot i (pela hotbar do jogador)
    local function slotCost(i)
        local ok, bar = pcall(function() return Http2:JSONDecode(tostring(attr("Hotbar") or "[]")) end)
        local name = ok and type(bar) == "table" and bar[i]
        local c = name and COSTS[name]
        return (c and c.Cast) or 0, name
    end
    -- carrega energia segurando C (o jogo aceita a tecla simulada)
    local function chargeCE(target, maxT)
        target = target or 0.9
        -- carregar nao funciona nessa conta (log Px 22/12: "Carregando energia: 0%" a noite toda, nunca subiu):
        -- depois de 2 tentativas sem subir nada, para de tentar por 10 min (so perdia tempo no meio da luta)
        if os.clock() < (GATE.noChargeUntil or 0) then return end
        local t0, c0 = os.clock(), ceFrac()
        pcall(function() VIM:SendKeyEvent(true, CHARGE_KEY, false, game) end)
        while alive and running and ceFrac() < target and os.clock() - t0 < (maxT or 8) do
            if hum() and hum().Health <= 0 then break end
            ensureFly(); hover()
            status(string.format("Carregando energia: %d%%", math.floor(ceFrac() * 100)))
            task.wait(0.15)
        end
        pcall(function() VIM:SendKeyEvent(false, CHARGE_KEY, false, game) end)
        if os.clock() - t0 > 3 and ceFrac() <= c0 + 0.005 then
            GATE.noChargeFails = (GATE.noChargeFails or 0) + 1
            if GATE.noChargeFails >= 2 then
                GATE.noChargeFails = 0
                GATE.noChargeUntil = os.clock() + 600
                status("Energia nao sobe segurando C - parei de carregar por 10 min (cura so pela vida que volta sozinha)")
            end
        else
            GATE.noChargeFails = 0
        end
    end

    ---------------- TRANSFORMACAO SUKUNA ----------------
    local lastTransform = -1e9
    -- le o estado real de um slot da hotbar do jogo (TitanHUD.Root.Toolbar.<Skill>.Box)
    --   pronto:   Refill escondido (ImageTransparency 1), DeadTime vazio
    --   recarga:  Refill aparece (ImageTransparency 0) e a barra Fill enche
    --   bloqueado: icone escurecido (sem energia / sem condicao)
    local function slotState(name)
        local pg = pl:FindFirstChild("PlayerGui")
        local hud = pg and pg:FindFirstChild("TitanHUD")
        local root = hud and hud:FindFirstChild("Root")
        local tb = root and root:FindFirstChild("Toolbar")
        local slot = tb and name and tb:FindFirstChild(name)
        local box = slot and slot:FindFirstChild("Box")
        if not box then return nil end
        local dead = box:FindFirstChild("DeadTime")
        local refill = box:FindFirstChild("Refill")
        local icon = box:FindFirstChild("Icon")
        if dead and dead:IsA("TextLabel") and dead.Text ~= "" then return "cooldown" end
        if refill and refill:IsA("ImageLabel") and refill.ImageTransparency < 0.5 then return "cooldown" end
        if icon and icon:IsA("ImageLabel") and icon.ImageColor3.R < 0.5 then return "blocked" end
        return "ready"
    end
    local function canTransform()
        if not SUKUNA then return false end
        local st = slotState("Sukuna")
        if st then return st == "ready" end            -- analisa direto no jogo
        return os.clock() - lastTransform >= SUKUNA_CD  -- reserva se o slot nao existir
    end
    local function transform()
        status("Vida em " .. math.floor(hpFrac() * 100) .. "% - TRANSFORMANDO EM SUKUNA")
        hover()
        key(SUKUNA_KEY, 0.2)
        lastTransform = os.clock()
        task.wait(1.2)
    end
    -- decide se precisa fugir: com a transformacao pronta, deixa a vida cair ate a % dela
    local function needEscape()
        -- sem braco a arma trava: foge pra curar/regenerar (se nao voltar, ignora o braco por 60 s)
        if USE_HEAL and GATE.limb and GATE.limb() and os.clock() > (GATE.limbOff or 0) then return true end
        local f = hpFrac()
        if canTransform() then
            if f <= SUKUNA_HP then transform() end
            return false
        end
        return f < LOW_HP
    end
    local function m1()
        pcall(function()
            local v = workspace.CurrentCamera.ViewportSize
            local x, y = v.X / 2, v.Y / 2
            if API.clickAt then x, y = API.clickAt(x, y, true) if not x then return end end
            VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
            task.wait(0.03)
            VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
        end)
    end
    -- ARMA DE FOGO: a arma mira onde o CURSOR aponta (o jogo manda "Aim" com a posicao do mouse).
    -- Entao: aponta a camera pro boss, poe o cursor em cima dele na tela e clica.
    local function isGun()
        if S.b_ranged ~= nil then return S.b_ranged end
        local w = tostring((char() and char():GetAttribute("Weapon")) or ""):lower()
        return w:find("pistol") or w:find("gun") or w:find("rifle") or w:find("bow") or w:find("revolver") or w:find("shotgun") or w:find("smg")
    end
    local mouseObj = pl:GetMouse()
    -- estado da trava de mira (compartilhado entre recargas do hub)
    env.KAGE_AIM = env.KAGE_AIM or {}
    local AIM = env.KAGE_AIM

    ---------------- TRAVA DE MIRA ----------------
    -- A cada frame, DEPOIS da camera do jogo, a camera e apontada pro boss.
    -- Como roda depois do jogo, nao tem briga (sem tremer) e o boss fica sempre
    -- exatamente no ponto da tela onde o clique acontece -> o tiro sai nele.
    -- Se o hub estiver no meio da tela, o boss e posto num canto livre da tela.
    local function lockCF(cam, part, px, py)
        local me = myPos()
        if not me then return nil end
        local p = part.Position
        local vel = part.AssemblyLinearVelocity
        if vel.Magnitude > 2 then p = p + vel * 0.1 end
        local dir = p - me
        if dir.Magnitude < 1 then return nil end
        local origin = me + dir.Unit * 2.5 + Vector3.new(0, 2, 0) -- na frente do corpo: o tiro nao bate em voce
        local t = (p - origin).Unit
        local vs = cam.ViewportSize
        local tanY = math.tan(math.rad(cam.FieldOfView) / 2)
        local dx = (px - vs.X / 2) / (vs.Y / 2) * tanY
        local dy = (py - vs.Y / 2) / (vs.Y / 2) * tanY
        local dl = Vector3.new(dx, -dy, -1).Unit
        local rot = CFrame.lookAt(Vector3.zero, t) * CFrame.lookAt(Vector3.zero, dl):Inverse()
        return CFrame.new(origin) * rot, p, origin
    end
    pcall(function() RunS:UnbindFromRenderStep("KageAimLock") end)
    pcall(function()
        RunS:BindToRenderStep("KageAimLock", Enum.RenderPriority.Camera.Value + 5, function()
            local L = AIM.lock
            if not (L and L.part and L.part.Parent and os.clock() - L.t < 0.6) then return end
            local cam = workspace.CurrentCamera
            local cf = lockCF(cam, L.part, L.px, L.py)
            if cf then cam.CFrame = cf end
        end)
    end)

    local function shootAt(p, vel, part)
        pcall(function()
            mouseObj.TargetFilter = char()
            local cam = workspace.CurrentCamera
            local vs = cam.ViewportSize
            -- ponto da tela onde o boss vai ficar e onde clica (meio; se o hub cobre, outro canto livre)
            local px, py = vs.X / 2, vs.Y / 2
            if API.clickAt then
                local x, y = API.clickAt(px, py, false)
                if not x then
                    x, y = API.clickAt(px, py, true)
                    if not x then return end -- voce esta mexendo no hub: espera
                end
                px, py = x, y
            end
            if not part then
                -- sem peca (raro): mira no ponto direto
                local fake = Instance.new("Part")
                fake.Anchored = true fake.CanCollide = false fake.Transparency = 1 fake.Size = Vector3.one
                fake.Position = p fake.Parent = nil
                part = fake
            end
            AIM.lock = {part = part, px = px, py = py, t = os.clock()}
            RunS.RenderStepped:Wait() -- deixa a camera travar no boss antes do clique
            local cf = lockCF(cam, part, px, py)
            if not cf then return end
            cam.CFrame = cf
            VIM:SendMouseMoveEvent(px, py, game)
            VIM:SendMouseButtonEvent(px, py, 0, true, game, 0)
            task.wait(0.03)
            AIM.lock.t = os.clock()
            VIM:SendMouseButtonEvent(px, py, 0, false, game, 0)
        end)
    end
    local function aimCam(pos)
        pcall(function()
            local cam = workspace.CurrentCamera
            cam.CFrame = CFrame.new(cam.CFrame.Position, pos)
        end)
    end

    ---------------- ACHAR BOSS ----------------
    local function entities()
        local w = workspace:FindFirstChild("World")
        return w and w:FindFirstChild("Entities")
    end
    local function nameOf(m)
        local h = m:FindFirstChildOfClass("Humanoid")
        local n = (m:GetAttribute("KaisenName") or (h and h.DisplayName) or m.Name)
        return tostring(n)
    end
    -- descobre QUAL boss e: olha nome, DisplayName, nome do modelo e todos os atributos de texto
    local function bossText(m)
        local parts = {nameOf(m), m.Name}
        local h = m:FindFirstChildOfClass("Humanoid")
        if h then parts[#parts+1] = h.DisplayName end
        for _, v in pairs(m:GetAttributes()) do
            if type(v) == "string" and #v < 60 then parts[#parts+1] = v end
        end
        return table.concat(parts, " "):lower()
    end
    -- palavra inteira (evita "ogi" dentro de outra palavra, "maki" dentro de "making" etc.)
    function wordIn(text, w)
        local pat = "%f[%w]" .. w:gsub("([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1") .. "%f[%W]"
        return text:find(pat) ~= nil
    end
    -- devolve o id do boss (yuta, maki, ...), "mission" ou nil
    local function bossId(m)
        if m == char() or Players:GetPlayerFromCharacter(m) then return nil end
        if m:GetAttribute("Faction") == "Civilian" then return nil end
        local n = bossText(m)
        for _, b in ipairs(BOSS_LIST) do
            for _, w in ipairs(b.words) do
                if wordIn(n, w) then return b.id end
            end
        end
        if m:GetAttribute("MissionBoss") then return "mission" end
        if m:GetAttribute("ChallengeBoss") or m:GetAttribute("Boss") or m:GetAttribute("IsBoss") then
            return "unknown"   -- boss de desafio sem nome reconhecido: nao ataca sem saber quem e
        end
        return nil
    end
    local function isBoss(m)
        local id = bossId(m)
        if not id or id == "unknown" then return false end
        local sel = S.bosses or {}
        return sel[id] ~= false
    end
    local skipBoss = setmetatable({}, {__mode = "k"})
    local function findBoss()
        local ents = entities(); if not ents then return nil end
        local me = myPos(); if not me then return nil end
        local best, bd
        local dom = GATE.inDomain(me)
        for _, m in ipairs(ents:GetChildren()) do
            if m:IsA("Model") and not (skipBoss[m] and os.clock() < skipBoss[m]) and isBoss(m) then
                local h = m:FindFirstChildOfClass("Humanoid")
                local r = m:FindFirstChild("HumanoidRootPart")
                if h and r and h.Health > 0 and GATE.inDomain(r.Position) == dom then
                    local d = (r.Position - me).Magnitude
                    if d < SEARCH_RANGE and (not bd or d < bd) then best, bd = m, d end
                end
            end
        end
        return best
    end
    -- quem (fora voce) esta lutando AGORA com o boss bid, e onde ele esta (nil se longe demais pra carregar).
    -- InBossFight e atributo de Player com o nome do boss: chega em todas as contas a qualquer distancia
    function GATE.ally(bid)
        if not bid then return nil end
        for _, op in ipairs(Players:GetPlayers()) do
            local v = op ~= pl and op:GetAttribute("InBossFight")
            if v and v ~= "" and v ~= 0 then
                local r = op.Character and op.Character:FindFirstChild("HumanoidRootPart")
                local p, t, known = r and r.Position, tostring(v):lower(), nil
                for _, b in ipairs(BOSS_LIST) do
                    for _, w in ipairs(b.words) do if wordIn(t, w) then known = b.id break end end
                    if known then break end
                end
                if known == bid then return op, p end
                if not known then   -- valor sem nome de boss reconhecido: so conta se ele estiver na arena deste boss
                    if GATE.allySaid ~= t then
                        GATE.allySaid = t
                        if API.history then API.history("InBossFight de " .. op.Name .. " sem boss conhecido: " .. t) end
                    end
                    local f = (S.fixed or {})[bid]
                    if p and f and f[1] and (p - Vector3.new(f[1], f[2], f[3])).Magnitude < 400 then return op, p end
                end
            end
        end
        return nil
    end
    -- pontos dos desafios (so aparecem quando o mapa perto deles esta carregado)
    local function challengeSpots()
        local out = {}
        local map = workspace:FindFirstChild("Map")
        local setup = map and map:FindFirstChild("Setup")
        local cg = setup and setup:FindFirstChild("ChallengeGrounds")
        if not cg then return out end
        for _, o in ipairs(cg:GetChildren()) do
            local p
            if o:IsA("BasePart") then p = o.Position
            elseif o:IsA("Model") then local ok, cf = pcall(o.GetPivot, o) if ok then p = cf.Position end end
            local sel = S.bosses or {}
            local id = o.Name:lower():gsub("%s", "")
            if p and not id:find("wait") and sel[id] ~= false then out[#out+1] = {name = o.Name, pos = p, obj = o} end
        end
        return out
    end
    -- anda como player normal (o servidor precisa ver voce chegando)
    local function groundAt(pos)
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {char()}
        local hit = workspace:Raycast(pos + Vector3.new(0, 6, 0), Vector3.new(0, -40, 0), rp)
        return hit and hit.Position
    end
    local function walkTo(pos, sec)
        stopFly()
        local h = hum(); if not h then return end
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.LeftShift, false, game) end)
        local t0, jumped = os.clock(), false
        local best, lastProg = math.huge, os.clock()
        while alive and running and os.clock() - t0 < (sec or 3) do
            local me = myPos(); if not me then break end
            local fd = (Vector3.new(me.X, 0, me.Z) - Vector3.new(pos.X, 0, pos.Z)).Magnitude
            if fd < 2.5 then break end
            if fd < best - 0.3 then best = fd; lastProg = os.clock() end
            if os.clock() - lastProg > 0.7 and not jumped then jumped = true; h.Jump = true end
            h:MoveTo(pos)
            task.wait(0.08)
        end
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.LeftShift, false, game) end)
        local me = myPos(); if me then h:MoveTo(me) end
    end
    ---------------- CAMINHO POSSIVEL (igual ao farm de contrato) ----------------
    -- sem noclip: calcula o caminho pelo mapa e anda por ele (pula/desvia se travar)
    local PFS = game:GetService("PathfindingService")
    local function computePath(a, b)
        local path = PFS:CreatePath({AgentRadius = 2.5, AgentHeight = 5.5, AgentCanJump = true, AgentCanClimb = true, WaypointSpacing = 6})
        local ok = pcall(path.ComputeAsync, path, a, b)
        if ok and path.Status == Enum.PathStatus.Success then return path:GetWaypoints() end
    end
    local function stepTo(p, isJump, abort)
        local h = hum(); if not h then return false end
        if isJump then h.Jump = true end
        local t0, best, lastProg = os.clock(), math.huge, os.clock()
        local jumped, side = false, false
        while alive and running and os.clock() - t0 < 4 do
            if abort and abort() then return "abort" end
            local me = myPos(); if not me then return false end
            local fd = (Vector3.new(me.X, 0, me.Z) - Vector3.new(p.X, 0, p.Z)).Magnitude
            if fd < 2.5 and math.abs(me.Y - p.Y) < 8 then return true end
            if fd < best - 0.3 then best = fd; lastProg = os.clock() end
            if os.clock() - lastProg > 0.8 then
                if not jumped then jumped = true; h.Jump = true; lastProg = os.clock()
                elseif not side then
                    side = true
                    local r = hrp()
                    if r then h:MoveTo(r.Position + r.CFrame.RightVector * (math.random() < 0.5 and -4 or 4)) task.wait(0.4) end
                    lastProg = os.clock()
                else return "stuck" end
            end
            h:MoveTo(p)
            task.wait(0.07)
        end
        return "stuck"
    end
    pathTo = function(target, arrive, abort)
        arrive = arrive or 4
        -- andando a pe precisa de colisao (sem ela atravessa o chao): suspende o "sem colisao da luta" aqui
        local fnc = GATE.fightNoclip
        GATE.fightNoclip = false
        -- se esta no ar, desce voando ate o chao antes (evita queda)
        do
            local me = myPos()
            local g = me and groundAt(me)
            if me and g and me.Y - g.Y > 7 then
                ensureFly()
                GATE.force = true
                flyTo(g + Vector3.new(0, 3.5, 0), 5, 2.5, abort)
                GATE.force = false
            end
        end
        stopFly()
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.LeftShift, false, game) end)
        local result = false
        for attempt = 1, 4 do
            local me = myPos(); if not me then break end
            if (me - target).Magnitude <= arrive then result = true break end
            local wps = computePath(me, target)
            if wps then
                status("Indo pelo caminho possivel (" .. #wps .. " pontos)")
                local okAll = true
                for i = 2, #wps do
                    local w = wps[i]
                    local r = stepTo(w.Position, w.Action == Enum.PathWaypointAction.Jump, abort)
                    if r == "abort" then result = "abort" okAll = false break end
                    if r ~= true then okAll = false break end   -- travou: recalcula
                end
                if result == "abort" then break end
                local me2 = myPos()
                if okAll and me2 and (me2 - target).Magnitude <= arrive + 4 then result = true break end
            else
                if not hanamiInside and #doorTrail == 0 then
                    -- sem caminho a pe: passa por cima, sem colisao, e desce em cima do destino
                    status("Sem caminho a pe - indo por cima")
                    local y = math.max(me.Y, target.Y) + ((target - me).Magnitude > 60 and 35 or 14)
                    ensureFly()
                    GATE.force = true
                    local a = flyTo(Vector3.new(me.X, y, me.Z), 4, 3, abort)
                    if a ~= "abort" then a = flyTo(Vector3.new(target.X, y, target.Z), (target - me).Magnitude / FLY_SPEED + 4, 3, abort) end
                    if a ~= "abort" then a = flyTo(target, 4, 2, abort) end
                    GATE.force = false
                    stopFly()
                    if a == "abort" then result = "abort" break end
                    if a == true then result = true break end
                end
                -- dentro de sala de boss: sobe um pouco e tenta de outro ponto
                status("Sem caminho a pe - mudando de posicao")
                local r = hrp()
                if r then
                    ensureFly()
                    local up = r.Position + Vector3.new(math.random(-12, 12), 25, math.random(-12, 12))
                    flyTo(up, 3, 4)
                    local tgt = Vector3.new(target.X, up.Y, target.Z)
                    local dir = (tgt - up)
                    flyTo(up + dir.Unit * math.min(40, dir.Magnitude), 4, 4)
                    stopFly()
                    task.wait(0.4)
                end
            end
        end
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.LeftShift, false, game) end)
        if result ~= true and result ~= "abort" then
            -- ultimo recurso: voa direto (sem noclip, so quando perto)
            local me = myPos()
            if me and (me - target).Magnitude < 25 then ensureFly() flyTo(target, 4, arrive) stopFly() result = true end
        end
        GATE.fightNoclip = fnc
        return result
    end

    ---------------- SANTUARIOS (teleporte) ----------------
    -- descoberto: Remotes.Shrine:FireServer("travel", "<id>")  -> servidor responde "travel" e "arrived"
    local CS = game:GetService("CollectionService")
    local ShrineRemote = game:GetService("ReplicatedStorage").Titan.Remotes:FindFirstChild("Shrine")
    local SHRINE_POS = {
        tokyo = Vector3.new(615, 0.5, 1115), west_road = Vector3.new(-658, 0.2, 207), kuchiba = Vector3.new(-2741, 24, 127),
        north_road = Vector3.new(124, 24, 323), east_road = Vector3.new(1200, 0, 950), west_woods = Vector3.new(-2007, 24.5, 90),
        shimonuma = Vector3.new(850, 23, -1806), south_road = Vector3.new(1060, 12, 1717), jujutsu_high = Vector3.new(-1145, 60, 677),
        north_woods = Vector3.new(-1056, 24, -751), south_hills = Vector3.new(1222, 24, 1562), kagenuma = Vector3.new(62.5, 0.2, 1200),
        fuyumine = Vector3.new(1388, 45, -2311), northtrail = Vector3.new(391, 40, -2179), old_temple = Vector3.new(151, 24, -328),
    }
    local shrineRefused = {}
    local lastReply = {kind = nil, t = 0}
    if ShrineRemote then
        C(ShrineRemote.OnClientEvent:Connect(function(kind, data)
            lastReply = {kind = tostring(kind), t = os.clock(), data = data}
        end))
    end
    local function shrineModels()
        local out = {}
        local okM, SM = pcall(require, game:GetService("ReplicatedStorage").Titan.Shrine)
        for _, m in ipairs(CS:GetTagged("Shrine")) do
            local id
            if okM then pcall(function() id = SM.IdOf(m) end) end
            id = id or m:GetAttribute("ShrineId")
            local p
            pcall(function() p = m:IsA("BasePart") and m.Position or m:GetPivot().Position end)
            if id and p then out[#out+1] = {id = id, pos = p, model = m} SHRINE_POS[id] = p end
        end
        return out
    end
    local function nearestShrineTo(pos, skip)
        local best, bd
        for id, p in pairs(SHRINE_POS) do
            if not (skip and skip[id]) and not shrineRefused[id] then
                local d = (p - pos).Magnitude
                if not bd or d < bd then best, bd = id, d end
            end
        end
        return best, bd
    end
    local function waitArrive(before, t)
        local t0 = os.clock()
        while os.clock() - t0 < (t or 4) do
            if lastReply.t >= t0 - 0.1 and lastReply.kind == "arrived" then return true end
            if lastReply.t >= t0 - 0.1 and (lastReply.kind == "refused" or lastReply.kind == "error") then return false, "refused" end
            local p = myPos()
            if p and before and (p - before).Magnitude > 150 then task.wait(0.5) return true end
            task.wait(0.1)
        end
        return false
    end
    local function sendTravel(id)
        if not ShrineRemote then return false end
        local before = myPos()
        lastReply = {kind = nil, t = 0}
        ShrineRemote:FireServer("travel", id)
        return waitArrive(before, 4)
    end
    -- ajoelha no santuario mais perto de voce (chega andando, igual player)
    local function kneelNearest()
        shrineModels()
        local me = myPos(); if not me then return false end
        local id, d = nearestShrineTo(me)
        if not id then return false end
        local sp = SHRINE_POS[id]
        status("Indo ajoelhar no santuario: " .. id)
        -- com altura de viagem gravada: sobe ate ela, atravessa e desce reto no santuario (antes batia na montanha)
        local cr = d > 40 and GATE.cruise(sp + Vector3.new(0, 3, 0))
        if cr == nil or cr == false then
            if d > 40 and not cr then
                local hy = math.max(me.Y, sp.Y) + 60
                ensureFly()
                GATE.force = true
                flyTo(Vector3.new(me.X, hy, me.Z), 6, 6)
                flyTo(Vector3.new(sp.X, hy, sp.Z), d / (S.b_travel or 150) + 15, 8, nil, S.b_travel or 150)
                GATE.force = false
            end
            pathTo(sp + Vector3.new(0, 3, 0), 5)
        end
        if not running then return false end
        task.wait(0.6)
        -- prompt "Kneel" do santuario
        local prompt
        for _, m in ipairs(CS:GetTagged("Shrine")) do
            local ok, p = pcall(function() return m:GetPivot().Position end)
            if ok and (p - sp).Magnitude < 5 then prompt = m:FindFirstChildWhichIsA("ProximityPrompt", true) break end
        end
        if not prompt then
            for _, o in ipairs(workspace:GetDescendants()) do
                if o:IsA("ProximityPrompt") and (o.ActionText or ""):lower():find("kneel") then
                    local par = o.Parent
                    local p = par and (par:IsA("BasePart") and par.Position or par:IsA("Attachment") and par.WorldPosition)
                    if p and (p - sp).Magnitude < 25 then prompt = o break end
                end
            end
        end
        if not prompt or GATE.fighting() then return false end
        status("Ajoelhando no santuario")
        pcall(function() prompt.RequiresLineOfSight = false end)
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
        pcall(function() prompt:InputHoldBegin() end)
        task.wait((prompt.HoldDuration or 0) + 0.3)
        pcall(function() prompt:InputHoldEnd() end)
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
        if fireproximityprompt then pcall(fireproximityprompt, prompt) end
        task.wait(1.6) -- animacao de ajoelhar
        return true
    end
    -- 1) vai ate o santuario MAIS PERTO DE VOCE e ajoelha
    -- 2) usa o Travel pro santuario mais perto do boss
    shrineTravel = function(target)
        if not ShrineRemote then return false end
        -- o Travel falhou em todos os santuarios da ultima vez (log: 3 recusas em 1 s): nao volta a ir ajoelhar
        -- a cada viagem por 10 min (antes perdia um desvio inteiro ate o santuario toda vez)
        if os.clock() < (GATE.shrineOff or 0) or os.clock() < (GATE.calmOff or 0) then return false end
        shrineModels()
        local me = myPos(); if not me then return false end
        local destId, destD = nearestShrineTo(target)
        local hereId = nearestShrineTo(me)
        if not destId or destId == hereId then return false end
        -- so compensa se o santuario de destino fica bem mais perto do boss
        if (me - target).Magnitude - destD < 300 then return false end
        if not GATE.calm(15) then
            if running and not pl:GetAttribute("InBossFight") then GATE.calmOff = os.clock() + 60 end   -- vai voando
            return false
        end
        if not kneelNearest() then
            if running then status(GATE.fighting() and "Entrou em combate no santuario - indo voando" or "Nao achei o santuario perto de voce") end
            return false
        end
        local skip = {}
        for _ = 1, 3 do
            local id = nearestShrineTo(target, skip)
            if not id then break end
            status("Travel: indo pro santuario " .. id)
            local ok, why = sendTravel(id)
            if ok then
                status("Chegou no santuario " .. id)
                task.wait(1)
                return true
            end
            if GATE.fighting() then   -- recusado pelo combate: o santuario continua valendo
                pcall(function() ShrineRemote:FireServer("leave") end)
                status("Santuario recusado: em modo de combate - indo voando")
                return false
            end
            if why == "refused" then shrineRefused[id] = true end  -- ainda nao descoberto
            skip[id] = true
        end
        pcall(function() ShrineRemote:FireServer("leave") end)
        GATE.shrineOff = os.clock() + 600
        status("Travel pelos santuarios nao funcionou - indo voando direto pelos proximos 10 min")
        return false
    end

    ---------------- MODO DE COMBATE ----------------
    -- Titan.Activity.Sets.Fighting = InBossFight, Sparring, InCombat. Em combate o jogo recusa santuario
    -- InBossFight guarda o NOME do boss (medido em sukuna.txt: InBossFight=Maki Zen'in), nao true
    function GATE.on(k)
        local v = pl:GetAttribute(k)
        return v ~= nil and v ~= false and v ~= "" and v ~= 0
    end
    function GATE.fighting()
        return GATE.on("InBossFight") or GATE.on("InCombat") or GATE.on("Sparring")
    end
    -- espera o combate acabar (sobe pra sair de perto). false = continua em combate depois de sec
    function GATE.calm(sec)
        local t0, said = os.clock(), false
        while alive and running and hpFrac() > 0 do
            if pl:GetAttribute("InBossFight") then return false end
            if not GATE.fighting() then return true end
            if os.clock() - t0 > sec then return false end
            if not said then
                said = true
                status("Em modo de combate - esperando acalmar antes de viajar")
                local me = myPos()
                if me and not inHanamiRoom() then flyTo(me + Vector3.new(0, 60, 0), 3, 6) end
            end
            hover()
            task.wait(0.3)
        end
        return false
    end

    ---------------- PORTAS (entrar/sair de arenas como a do Hanami) ----------------
    local DOOR_WORDS = {"go through", "enter", "exit", "leave", "sair", "entrar", "door", "porta", "passar", "return", "voltar", "out", "mist", "nevoa", "pass"}
    local function isDoorLike(o)
        local t = ((o.ActionText or "") .. " " .. (o.ObjectText or "")):lower()
        for _, w in ipairs(DOOR_WORDS) do if t:find(w, 1, true) then return true end end
        return false
    end
    local function ppos(o)
        local par = o.Parent
        if not par then return nil end
        if par:IsA("BasePart") then return par.Position end
        if par:IsA("Attachment") then return par.WorldPosition end
        if par:IsA("Model") then local ok, cf = pcall(par.GetPivot, par) if ok then return cf.Position end end
        local bp = par:FindFirstAncestorWhichIsA("BasePart")
        return bp and bp.Position
    end
    -- volta pelas portas que usou pra entrar (a porta de volta fica perto de onde chegou)
    function exitDoors()
        local guard = 0
        while alive and running and #doorTrail > 0 and guard < 6 do
            guard = guard + 1
            local step = doorTrail[#doorTrail]
            local best, bp, bd
            for _, o in ipairs(workspace:GetDescendants()) do
                if o:IsA("ProximityPrompt") and o.Enabled then
                    local p = ppos(o)
                    if p then
                        local d = (p - step.arrive).Magnitude
                        local score = d - (isDoorLike(o) and 25 or 0) - (o:GetAttribute("MistGatePrompt") and 100 or 0)
                        if d < 60 and (not bd or score < bd) then best, bp, bd = o, p, score end
                    end
                end
            end
            if not best then table.remove(doorTrail) break end
            status("Saindo pela porta: " .. tostring(best.ActionText) .. " " .. tostring(best.ObjectText))
            pathTo(bp + Vector3.new(0, 3, 0), 5)
            task.wait(0.6)
            local before = myPos()
            pcall(function() best.RequiresLineOfSight = false end)
            pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
            pcall(function() best:InputHoldBegin() end)
            task.wait((best.HoldDuration or 0) + 0.35)
            pcall(function() best:InputHoldEnd() end)
            pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
            if fireproximityprompt then pcall(fireproximityprompt, best) end
            local t0, out = os.clock(), false
            while os.clock() - t0 < 3 do
                local now = myPos()
                if now and before and (now - before).Magnitude > 40 then out = true break end
                task.wait(0.2)
            end
            if out then
                table.remove(doorTrail)
                status("Saiu da arena")
                task.wait(0.6)
                GATE.clear()
            else
                step.fails = (step.fails or 0) + 1
                if step.fails >= 3 then table.remove(doorTrail) end
            end
        end
    end

    ---------------- SALA DO HANAMI ----------------
    -- esta dentro da HanamiRoom? (caixa da sala, um pouco maior)
    local function hanamiRoom()
        local map = workspace:FindFirstChild("Map")
        local setup = map and map:FindFirstChild("Setup")
        return setup and setup:FindFirstChild("HanamiRoom")
    end
    -- ponto do lado de FORA do portao: do portao, na direcao oposta ao centro da sala
    local function hanamiOutside()
        local room = hanamiRoom()
        if room then
            local ok, cf = pcall(function() return (room:GetBoundingBox()) end)
            if ok and cf then
                local d = Vector3.new(HANAMI_GATE.X - cf.Position.X, 0, HANAMI_GATE.Z - cf.Position.Z)
                if d.Magnitude > 1 then return HANAMI_GATE + d.Unit * 10 end
            end
        end
        return HANAMI_OUTSIDE
    end
    -- portoes de nevoa carregados agora: {prompt, pos, room = o modelo da sala (filho de Map.Setup)}
    function GATE.list()
        if GATE.cache and os.clock() - GATE.t < 6 then return GATE.cache end
        local out = {}
        local map = workspace:FindFirstChild("Map")
        local setup = map and map:FindFirstChild("Setup")
        for _, o in ipairs((map or workspace):GetDescendants()) do
            if o:IsA("ProximityPrompt") and (o:GetAttribute("MistGatePrompt") or tostring(o.ActionText):lower():find("through the mist", 1, true)) then
                local p = ppos(o)
                if p then
                    local cur = o
                    while cur.Parent and cur.Parent ~= setup and cur.Parent ~= map and cur.Parent ~= workspace do cur = cur.Parent end
                    out[#out+1] = {prompt = o, pos = p, room = cur}
                end
            end
        end
        GATE.cache, GATE.t = out, os.clock()
        return out
    end
    function GATE.learn(p)
        S.gates = S.gates or {}
        for _, g in ipairs(S.gates) do
            if (Vector3.new(g[1], g[2], g[3]) - p).Magnitude < 30 then return end
        end
        table.insert(S.gates, {math.floor(p.X * 10) / 10, math.floor(p.Y * 10) / 10, math.floor(p.Z * 10) / 10})
        if API.save then pcall(API.save) end
    end
    -- portao gravado mais perto de pos (ate rad studs)
    function GATE.savedNear(pos, rad)
        local best, bd
        for _, g in ipairs(S.gates or {}) do
            local v = Vector3.new(g[1], g[2], g[3])
            local d = (v - pos).Magnitude
            if d < (rad or 200) and (not bd or d < bd) then best, bd = v, d end
        end
        return best
    end
    -- portao gravado por voce pra um boss (Bosses > Desafios > Gravar portao do Hanami/Jogo):
    -- S.fixed["gate_<id>"] = {x,y,z do prompt, x,y,z de onde voce estava (lado de fora)}
    function GATE.fixed(id)
        local f = id and S.fixed and S.fixed["gate_" .. tostring(id)]
        if type(f) ~= "table" or not tonumber(f[3]) then return nil end
        local gp = Vector3.new(f[1], f[2], f[3])
        local st = tonumber(f[6]) and Vector3.new(f[4], f[5], f[6]) or nil
        return gp, st
    end
    -- depois de atravessar: o desafio do boss (prompt Challenge) fica la dentro - procura num raio maior
    function GATE.challengeInside(bossName)
        local me = myPos(); if not me then return false end
        local best, bp, bd
        for _, o in ipairs(workspace:GetDescendants()) do
            if o:IsA("ProximityPrompt") and o.Enabled and not (o:GetAttribute("MistGatePrompt") or tostring(o.ActionText):lower():find("through the mist", 1, true)) then
                local t = ((o.ActionText or "") .. " " .. (o.ObjectText or "")):lower()
                local good = false
                for _, w in ipairs(START_WORDS) do if t:find(w, 1, true) then good = true break end end
                local p = good and ppos(o)
                if p and (p - me).Magnitude < 180 and (not bd or (p - me).Magnitude < bd) then best, bp, bd = o, p, (p - me).Magnitude end
            end
        end
        if not best then return false end
        status("Dentro da sala de " .. tostring(bossName) .. ": indo no desafio (" .. tostring(best.ActionText) .. ")")
        pathTo(bp + Vector3.new(0, 3, 0), 5)
        task.wait(0.6)
        pcall(function() best.RequiresLineOfSight = false end)
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
        pcall(function() best:InputHoldBegin() end)
        task.wait((best.HoldDuration or 0) + 0.35)
        pcall(function() best:InputHoldEnd() end)
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
        if fireproximityprompt then pcall(fireproximityprompt, best) end
        return true
    end
    -- DESAFIO DO BOSS (print: "Um desafio - FROM JOGO", "Y Aceitar" / "U Recusar"): aceita sempre (voce pediu).
    -- O pacto do Jogo: ninguem cura com CT invertido ate a luta acabar -> GATE.pactUntil desliga a cura com
    -- CT Invertido enquanto voce estiver em luta de boss (atributo InBossFight).
    local function shownGui(o)
        while o and o:IsA("GuiObject") do
            if not o.Visible then return false end
            o = o.Parent
        end
        return o and o:IsA("LayerCollector") and o.Enabled or false
    end
    function GATE.acceptDare()
        local pg = pl:FindFirstChild("PlayerGui"); if not pg then return false end
        for _, t in ipairs(pg:GetDescendants()) do
            if (t:IsA("TextLabel") or t:IsA("TextButton")) and shownGui(t) then
                local s = t.Text:lower():gsub("^%s+", ""):gsub("%s+$", "")
                if s == "aceitar" or s == "accept" then
                    -- confirma que e o painel de desafio (tem o Recusar/Decline na mesma tela)
                    local sg = t:FindFirstAncestorWhichIsA("LayerCollector")
                    local ok = false
                    for _, x in ipairs(sg and sg:GetDescendants() or {}) do
                        if (x:IsA("TextLabel") or x:IsA("TextButton")) and shownGui(x) then
                            local s2 = x.Text:lower()
                            if s2:find("recusar", 1, true) or s2:find("decline", 1, true) or s2:find("refuse", 1, true) then ok = true break end
                        end
                    end
                    if ok then
                        status("Desafio do boss aparecendo - aceitando (Y)")
                        key(Enum.KeyCode.Y, 0.1)
                        local b = t:IsA("GuiButton") and t or t:FindFirstAncestorWhichIsA("GuiButton")
                        if b and getconnections then
                            for _, sig in ipairs({"Activated", "MouseButton1Click"}) do
                                pcall(function() for _, c in ipairs(getconnections(b[sig])) do pcall(function() c:Fire() end) end end)
                            end
                        end
                        GATE.pactUntil = os.clock() + 600
                        task.wait(0.8)
                        return true
                    end
                end
            end
        end
        return false
    end
    -- pacto ativo = aceitou ha pouco e ainda esta em luta de boss
    function GATE.pact()
        if not (GATE.pactUntil and os.clock() < GATE.pactUntil) then return false end
        if not pl:GetAttribute("InBossFight") and os.clock() > GATE.pactUntil - 590 then GATE.pactUntil = nil return false end
        return true
    end
    task.spawn(function()
        while alive do
            if running and mode ~= "raid" then pcall(GATE.acceptDare) end
            task.wait(0.5)
        end
    end)
    -- POCO DISCIPLINAR: seletor de grau (print: "Q [4][3][2][S1][1][SG] E", embaixo "DIFFICULTY Grau Especial").
    -- Le o texto logo abaixo do titulo DIFFICULTY (posicao na tela; a linha do PARTY tambem mostra o grau do
    -- jogador, por isso nao basta achar "Grau Especial" em qualquer lugar). Se nao for SG: clica no quadrado
    -- "SG" e/ou aperta E (proximo), conferindo a cada vez. Retorna true quando o painel mostra SG.
    function GATE.pitSG(sg)
        if not sg then return false end
        local function diffText()
            local head
            for _, t in ipairs(sg:GetDescendants()) do
                if (t:IsA("TextLabel") or t:IsA("TextButton")) and shownGui(t) then
                    local s = t.Text:lower():gsub("^%s+", ""):gsub("%s+$", "")
                    if s == "difficulty" or s == "dificuldade" then head = t break end
                end
            end
            if not head then return nil end
            local hp = head.AbsolutePosition
            local best, bd
            for _, t in ipairs(sg:GetDescendants()) do
                if t ~= head and (t:IsA("TextLabel") or t:IsA("TextButton")) and shownGui(t) and #t.Text > 1 then
                    local p = t.AbsolutePosition
                    local dy = p.Y - hp.Y
                    if dy > 4 and dy < 60 and math.abs(p.X - hp.X) < 40 and (not bd or dy < bd) then best, bd = t, dy end
                end
            end
            return best and best.Text:lower() or nil
        end
        local function isSG(s) return s and (s:find("special", 1, true) or s:find("especial", 1, true)) ~= nil end
        if isSG(diffText()) then return true end
        -- 1) clica no quadrado SG
        for _, t in ipairs(sg:GetDescendants()) do
            if (t:IsA("TextLabel") or t:IsA("TextButton")) and shownGui(t) and t.Text:gsub("%s", ""):upper() == "SG" then
                local b = t:IsA("GuiButton") and t or t:FindFirstAncestorWhichIsA("GuiButton")
                if b and getconnections then
                    for _, sig in ipairs({"Activated", "MouseButton1Click", "MouseButton1Down"}) do
                        pcall(function() for _, c in ipairs(getconnections(b[sig])) do pcall(function() c:Fire() end) end end)
                    end
                end
                break
            end
        end
        task.wait(0.4)
        if isSG(diffText()) then status("Poco: grau SG selecionado") return true end
        -- 2) aperta E (proximo grau) ate aparecer SG, no maximo 6 vezes
        for i = 1, 6 do
            key(Enum.KeyCode.E, 0.08)
            task.wait(0.35)
            if isSG(diffText()) then status("Poco: grau SG selecionado (E x" .. i .. ")") return true end
        end
        return false
    end
    -- morreu/renasceu: nao esta mais dentro de sala nenhuma
    C(pl.CharacterAdded:Connect(function() hanamiInside = false doorTrail = {} end))
    -- ponto de FORA do portao: do centro da sala (ou do boss) pro portao, mais 10 studs
    function GATE.outside(gpos, inner)
        local d = inner and Vector3.new(gpos.X - inner.X, 0, gpos.Z - inner.Z)
        if d and d.Magnitude > 1 then return gpos + d.Unit * 10 end
        return gpos
    end
    -- dentro de uma sala de portao (caixa da sala + cercado de paredes)
    function GATE.inRoom(room, me, useFlag)
        local ok, cf, size = pcall(function() local c, z = room:GetBoundingBox() return c, z end)
        if not ok or not cf then return false end
        local lp = cf:PointToObjectSpace(me)
        local half = size / 2
        if not (math.abs(lp.X) <= half.X + 5 and math.abs(lp.Y) <= half.Y + 15 and math.abs(lp.Z) <= half.Z + 5) then return false end
        if useFlag and hanamiInside then return true end
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Include
        rp.FilterDescendantsInstances = {room, workspace.Terrain}
        local hits = 0
        for i = 0, 7 do
            local a = i * math.pi / 4
            if workspace:Raycast(me + Vector3.new(0, 3, 0), Vector3.new(math.cos(a), 0, math.sin(a)) * 150, rp) then hits = hits + 1 end
        end
        return hits >= 6
    end
    -- portao (carregado) cuja sala contem pos
    function GATE.roomAt(pos)
        for _, g in ipairs(GATE.list()) do
            if g.room ~= workspace and GATE.inRoom(g.room, pos, false) then return g end
        end
    end
    -- depois de sair por um portao: se afasta da boca da caverna antes de subir (nao prende na parede/teto)
    function GATE.clear()
        local me = myPos(); if not me then return end
        local gp
        for _, id in ipairs({"hanami", "jogo"}) do
            local g = GATE.fixed(id)
            if g and (g - me).Magnitude < 45 then gp = g end
        end
        gp = gp or ((HANAMI_GATE - me).Magnitude < 45 and HANAMI_GATE)
        if not gp then return end
        local dir = Vector3.new(me.X - gp.X, 0, me.Z - gp.Z)
        dir = dir.Magnitude > 0.5 and dir.Unit or Vector3.new(0, 0, 1)
        status("Saindo da boca da caverna antes de voar")
        GATE.force = true
        pcall(function()
            flyTo(me + dir * 30 + Vector3.new(0, 4, 0), 6, 4)
            local m2 = myPos()
            if m2 then flyTo(m2 + Vector3.new(0, 70, 0), 6, 5) end
        end)
        GATE.force = false
    end
    function inHanamiRoom(pos)
        local me = pos or myPos()
        if not me then return false end
        -- passou por um portao de nevoa (Hanami/Jogo) e ainda nao saiu: esta dentro. (A caverna do Jogo nao tem
        -- sala conhecida; checar por paredes dava falso "dentro" na boca da caverna - log 15:42:30.)
        if not pos and hanamiInside then return true end
        local room = hanamiRoom()
        if not room then return false end
        local ok, cf, size = pcall(function() local c, z = room:GetBoundingBox() return c, z end)
        if not ok then return false end
        local lp = cf:PointToObjectSpace(me)
        local half = size / 2
        if not (math.abs(lp.X) <= half.X + 5 and math.abs(lp.Y) <= half.Y + 15 and math.abs(lp.Z) <= half.Z + 5) then
            return false
        end
        -- passou pelo portao de nevoa (ou ja foi visto la dentro) e ainda nao saiu: esta dentro
        if not pos and hanamiInside then return true end
        -- cercado pelas paredes da sala? (raios pra 8 direcoes batem na sala)
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Include
        rp.FilterDescendantsInstances = {room}
        local hits = 0
        for i = 0, 7 do
            local a = i * math.pi / 4
            local dir = Vector3.new(math.cos(a), 0, math.sin(a)) * 150
            if workspace:Raycast(me + Vector3.new(0, 3, 0), dir, rp) then hits = hits + 1 end
        end
        return hits >= 6
    end
    -- sai pelo portao de nevoa mais perto de voce
    function exitHanamiRoom()
        for attempt = 1, 4 do
            if not (alive and running) or not inHanamiRoom() then return true end
            local best, bp, bd
            local me = myPos()
            GATE.cache = nil
            for _, g in ipairs(GATE.list()) do
                if g.prompt.Enabled and me then
                    local d = (g.pos - me).Magnitude
                    if not bd or d < bd then best, bp, bd = g.prompt, g.pos, d end
                end
            end
            if not best then status("Nao achei o portao de nevoa pra sair") return false end
            status("Saindo da sala pelo portao de nevoa (" .. attempt .. "/4)")
            pathTo(bp + Vector3.new(0, 3, 0), 5)
            task.wait(0.6)
            local before = myPos()
            pcall(function() best.RequiresLineOfSight = false end)
            pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
            pcall(function() best:InputHoldBegin() end)
            task.wait((best.HoldDuration or 0) + 0.35)
            pcall(function() best:InputHoldEnd() end)
            pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
            if fireproximityprompt then pcall(fireproximityprompt, best) end
            local t0 = os.clock()
            while os.clock() - t0 < 3 do
                local now = myPos()
                if now and before and (now - before).Magnitude > 20 then break end
                task.wait(0.2)
            end
            task.wait(0.5)
        end
        doorTrail = {}
        hanamiInside = false
        local out = not inHanamiRoom()
        if out then GATE.clear() end
        return out
    end

    -- desafio SEM prompt de "Challenge" perto do ponto gravado (ex.: Naoya - a missao do jogo diz "He's in front of
    -- the main hall... Challenge him [E]" e voce disse que comeca so de chegar perto): acha o NPC do boss pelo nome,
    -- chega a 5 studs dele e aperta qualquer prompt que estiver nele. Nome/posicao do NPC NAO medidos: procura por
    -- nome do Model, Humanoid.DisplayName e atributos de texto com as palavras do boss (BOSS_LIST.words).
    -- posicao do marcador de boss do jogo cujo texto/nome bate com hit(); o mais perto de voce
    -- ponto de INICIO gravado por voce (Bosses > Desafios > "Gravar inicio do Naoya"): vai sempre nele, sem procurar
    function GATE.startPos(spot)
        local f = (S.fixed or {})["start_" .. tostring(spot.boss or spot.name)]
        return f and Vector3.new(f[1], f[2], f[3]) or nil
    end
    function GATE.marker(hit)
        local me = myPos(); if not me then return nil end
        local cands = {}
        local function posOf(o)
            if not o then return nil end
            if o:IsA("BasePart") then return o.Position end
            if o:IsA("Attachment") then return o.WorldPosition end
            if o:IsA("Model") then
                local p = o.PrimaryPart or o:FindFirstChildWhichIsA("BasePart", true)
                if p then return p.Position end
                local a = o:FindFirstChildWhichIsA("Attachment", true)
                return a and a.WorldPosition
            end
            return nil
        end
        local pg = pl:FindFirstChild("PlayerGui")
        for _, root in ipairs({workspace, pg}) do
            for _, o in ipairs(root and root:GetDescendants() or {}) do
                if o:IsA("TextLabel") and hit(o.Text) then
                    local bb = o:FindFirstAncestorWhichIsA("BillboardGui")
                    local p = bb and (posOf(bb.Adornee) or posOf(bb.Parent))
                    if p then cands[#cands+1] = p end
                elseif root == workspace and not o:IsA("GuiBase") and hit(o.Name) and not (o:IsA("Model") and o:FindFirstChildOfClass("Humanoid")) then
                    local p = posOf(o)
                    if p and p.Magnitude > 1 then cands[#cands+1] = p end
                end
            end
        end
        local best, bd
        for _, p in ipairs(cands) do
            local d = (p - me).Magnitude
            if d < 3000 and (not bd or d < bd) then best, bd = p, d end
        end
        return best
    end
    function GATE.approach(spot)
        local words
        for _, b in ipairs(BOSS_LIST) do if b.id == (spot.boss or spot.name) then words = b.words end end
        if not words or #words == 0 then return false end
        local function hit(s)
            s = tostring(s or ""):lower()
            for _, w in ipairs(words) do if s:find(w, 1, true) then return true end end
            return false
        end
        -- 1) MARCADOR do jogo na tela ("Naoya Zenin  BOSS" + circulo azul no chao): pisar nele abre a cutscene e leva
        --    pra arena. Acha pelo texto do marcador (BillboardGui) ou por uma peca/modelo do mapa com o nome do boss
        --    (no dump: Workspace.Map.Places.Estate.Wing.Interior1211.Naoya, sem posicao medida).
        local mk = GATE.startPos(spot) or GATE.marker(hit)
        if mk then
            local me0 = myPos()
            status(string.format("Indo ao marcador do boss %s (%d studs) - pisar nele abre a cutscene", tostring(spot.name), me0 and math.floor((mk - me0).Magnitude) or -1))
            if me0 and (mk - me0).Magnitude > 40 then travel(mk + Vector3.new(0, 3, 0)) end
            stopFly()
            local h0 = hum()
            local before = myPos()
            local t1 = os.clock()
            while alive and running and os.clock() - t1 < 15 do
                if findBoss() or pl:GetAttribute("InBossFight") then return true end
                if GATE.ally(spot.ally or spot.boss) then return false end   -- outra conta comecou: quem chamou vai pra arena
                local now = myPos()
                if now and before and (now - before).Magnitude > 60 then          -- cutscene levou pra arena
                    status("Cutscene - indo pra arena com o boss")
                    local t2 = os.clock()
                    while alive and running and os.clock() - t2 < 20 and not (findBoss() or pl:GetAttribute("InBossFight")) do task.wait(0.3) end
                    return true
                end
                if h0 and h0.Health > 0 then h0:MoveTo(mk) end
                if now and (now - mk).Magnitude < 6 then
                    for _, o in ipairs(workspace:GetDescendants()) do
                        if o:IsA("ProximityPrompt") and o.Enabled then
                            local pp = o.Parent and (o.Parent:IsA("BasePart") and o.Parent.Position or o.Parent:IsA("Attachment") and o.Parent.WorldPosition)
                            if pp and (pp - mk).Magnitude < 15 then
                                pcall(function() o.RequiresLineOfSight = false end)
                                if fireproximityprompt then pcall(fireproximityprompt, o) end
                            end
                        end
                    end
                end
                task.wait(0.3)
            end
            status("Pisei no marcador de " .. tostring(spot.name) .. " e nada aconteceu")
        end
        -- 2) NPC do boss pelo nome
        local best, bd
        for _, m in ipairs(workspace:GetDescendants()) do
            if m:IsA("Model") and m ~= char() then
                local h = m:FindFirstChildOfClass("Humanoid")
                local r = m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart
                if h and r and r:IsA("BasePart") then
                    local ok = hit(m.Name) or hit(h.DisplayName)
                    if not ok then
                        for _, v in pairs(m:GetAttributes()) do if type(v) == "string" and hit(v) then ok = true break end end
                    end
                    local d = ok and (r.Position - spot.pos).Magnitude
                    if d and d < 400 and (not bd or d < bd) then best, bd = r, d end
                end
            end
        end
        if not best then
            status("Desafio: " .. tostring(spot.name) .. " sem prompt e sem NPC carregado perto do ponto gravado")
            return false
        end
        status("Desafio por aproximacao: chegando perto de " .. tostring(spot.name))
        local tp = best.Position
        local me = myPos()
        local dir = me and Vector3.new(me.X - tp.X, 0, me.Z - tp.Z) or Vector3.new(0, 0, 1)
        dir = dir.Magnitude > 0.1 and dir.Unit or Vector3.new(0, 0, 1)
        local g = groundAt(tp + dir * 5)
        local stand = g and (g + Vector3.new(0, 3, 0)) or (tp + dir * 5)
        if pathTo then pathTo(stand, 3) else flyTo(stand, 12, 3) end
        stopFly()
        local hum2 = hum()
        if hum2 then hum2:MoveTo(tp) end
        -- prompt no proprio NPC (Challenge him [E])
        for _, o in ipairs(best.Parent:GetDescendants()) do
            if o:IsA("ProximityPrompt") and o.Enabled then
                pcall(function() o.RequiresLineOfSight = false end)
                if fireproximityprompt then pcall(fireproximityprompt, o) end
                pcall(function() o:InputHoldBegin() end) task.wait((o.HoldDuration or 0) + 0.3) pcall(function() o:InputHoldEnd() end)
            end
        end
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
        task.wait(0.2)
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
        local t0 = os.clock()
        while alive and running and os.clock() - t0 < 5 do
            if findBoss() or pl:GetAttribute("InBossFight") then return true end
            task.wait(0.3)
        end
        return false
    end
    local function tryStartChallenge(spot)
        if GATE.startPos(spot) then return GATE.approach(spot) end
        -- acha o prompt do desafio perto do ponto
        local best, bp
        if spot.gate then
            for _, o in ipairs(workspace:GetDescendants()) do
                if o:IsA("ProximityPrompt") and o.Enabled and (o:GetAttribute("MistGatePrompt") or tostring(o.ActionText):lower():find("through the mist", 1, true)) then
                    local p = ppos(o)
                    if p and (p - spot.gate).Magnitude < 30 then best, bp = o, p break end
                end
            end
        end
        for _, o in ipairs(best and {} or workspace:GetDescendants()) do
            if o:IsA("ProximityPrompt") and o.Enabled then
                local par = o.Parent
                local p = par and (par:IsA("BasePart") and par.Position or par:IsA("Attachment") and par.WorldPosition
                    or (par:IsA("Model") and par:GetPivot().Position))
                if p and (p - spot.pos).Magnitude < 25 then
                    local t = ((o.ActionText or "") .. " " .. (o.ObjectText or "")):lower()
                    local good = false
                    for _, w in ipairs(START_WORDS) do if t:find(w, 1, true) then good = true break end end
                    if good or not best then best, bp = o, p end
                    if good then break end
                end
            end
        end
        if not best then return GATE.approach(spot) end
        status("Desafio: chegando andando - " .. tostring(best.ActionText) .. " " .. tostring(best.ObjectText))
        for attempt = 1, 3 do
            if not (alive and running) then return false end
            local me = myPos(); if not me then return false end
            local flat = Vector3.new(me.X - bp.X, 0, me.Z - bp.Z)
            local dir = flat.Magnitude > 0.1 and flat.Unit or Vector3.new(0, 0, 1)
            -- 1) desce no chao uns 12 studs antes
            local far = bp + dir * 12
            local g1 = groundAt(far)
            local landing = g1 and (g1 + Vector3.new(0, 3, 0)) or (far + Vector3.new(0, 3, 0))
            -- longe/acima do prompt (ex.: Toji: o log mostrou descendo de Y 196 ate 102 preso no terreno):
            -- voa direto pro chao ao lado do prompt com noclip, em vez de tentar o caminho a pe pela parede
            if (me - landing).Magnitude > 20 then
                GATE.force = true
                ensureFly(); flyTo(landing, 12, 4)
                GATE.force = false
            end
            -- 2) vai pelo caminho possivel ate o prompt (sem atravessar parede)
            local spot2 = bp + dir * 3
            local g2 = groundAt(spot2)
            pathTo(g2 and (g2 + Vector3.new(0, 3, 0)) or spot2, 4)
            -- 3) para um instante (sincronizar) e segura o prompt
            task.wait(attempt == 1 and 0.8 or 1.5)
            local r = hrp()
            if r then r.CFrame = CFrame.new(r.Position, Vector3.new(bp.X, r.Position.Y, bp.Z)) end
            status("Desafio: apertando " .. tostring(best.ActionText) .. " (" .. attempt .. "/3)")
            pcall(function() best.RequiresLineOfSight = false end)
            pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
            pcall(function() best:InputHoldBegin() end)
            task.wait((best.HoldDuration or 0) + 0.35)
            pcall(function() best:InputHoldEnd() end)
            pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
            if fireproximityprompt then pcall(fireproximityprompt, best) end
            -- 4) comecou? (boss apareceu ou prompt sumiu) / foi uma PORTA (teleportou)?
            local t0 = os.clock()
            local before = bp
            while os.clock() - t0 < 3 do
                local now = myPos()
                if now and (now - before).Magnitude > 40 then
                    if best:GetAttribute("MistGatePrompt") or tostring(best.ActionText):lower():find("through the mist", 1, true) then hanamiInside = true end
                    doorTrail[#doorTrail+1] = {arrive = now, text = (best.ActionText or "") .. " " .. (best.ObjectText or ""), from = before}
                    status("Entrou por uma porta - lembrando o caminho de volta")
                    task.wait(0.8)
                    return true
                end
                if findBoss() or not best.Parent or not best.Enabled then return true end
                task.wait(0.2)
            end
            -- da uma andadinha e tenta de novo
            local m2 = myPos()
            if m2 then walkTo(m2 + dir * 3, 0.8) end
        end
        return false
    end

    ---------------- CURAR ----------------
    -- CT Invertido e de SEGURAR (Config: Cast 10 + 10/s, membro perdido +40, RegrowTime 3,5 s). Antes era um
    -- toque de 0,3 s (curava quase nada). Tecla: slot da hotbar onde esta "Reversed Cursed Technique" (senao 6).
    function GATE.limb()
        local c = char(); if not c then return nil end
        for _, n in ipairs({"Left Arm", "Right Arm"}) do
            local p = c:FindFirstChild(n)
            if not p or (p:IsA("BasePart") and p.Transparency >= 1) then return n end
        end
    end
    function GATE.rctKey()
        local ok, bar = pcall(function() return Http2:JSONDecode(tostring(attr("Hotbar") or "[]")) end)
        local K = {Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four, Enum.KeyCode.Five,
            Enum.KeyCode.Six, Enum.KeyCode.Seven, Enum.KeyCode.Eight, Enum.KeyCode.Nine, Enum.KeyCode.Zero}
        if ok and type(bar) == "table" then
            for i, nm in pairs(bar) do if nm == "Reversed Cursed Technique" and K[tonumber(i)] then return K[tonumber(i)] end end
        end
        return HEAL_KEY
    end
    local function escapeAndHeal()
        local me = myPos(); if not me then return end
        status(string.format("Vida baixa (%d%%) - subindo pra curar", math.floor(hpFrac() * 100)))
        local up = me + Vector3.new(math.random(-40, 40), ESCAPE_HEIGHT, math.random(-40, 40))
        -- luta do Jogo (arena de teto baixo): vai pro ponto de regenerar que voce gravou, nao pra cima
        local healAt = GATE.fightId == "jogo" and fixedPoint("jogo_heal")
        local spot, healHp, moved, shotT, t0 = healAt or up, USE_HEAL and not GATE.pact() and 0 or 1, false, 0, os.clock()
        -- MALDICAO acertando de longe: atira nela ate sec segundos (intercala com a cura). Abaixo de 20% so atira se a
        -- cura nao esta vencendo o dano. Devolve a maldicao se ela continua viva
        local function burst(sec)
            local mob = isGun() and shotT < 90 and GATE.curse() or nil
            if not mob or (hpFrac() < 0.2 and hpFrac() > healHp) then return mob end
            local tb, b = os.clock(), GATE.liveBoss("toji", 600)
            local br = b and b:FindFirstChild("HumanoidRootPart")
            GATE.hitCurse(mob, br, sec, function() return hpFrac() <= 0 end, " (curando)")
            shotT, t0 = shotT + os.clock() - tb, t0 + os.clock() - tb   -- o tempo atirando nao conta no limite da cura
            -- cura dali mesmo enquanto ela vive (a altura nao protegia); perto do Toji volta pro alto
            mob = GATE.curse()
            local p = myPos()
            moved = true
            spot = p and mob and not (br and (br.Position - p).Magnitude < 60) and p or healAt or up
            return mob
        end
        if healAt and (healAt - me).Magnitude < 300 then
            status(string.format("Vida baixa (%d%%) - indo pro ponto de regenerar do Jogo", math.floor(hpFrac() * 100)))
            GATE.force = true
            flyTo(healAt, 6, 3)
            GATE.force = false
        else
            if not burst(8) or spot == up then flyTo(up, 4, 5, function() return GATE.inDomain(myPos()) ~= GATE.inDomain(up) end) end   -- maldicao por perto: ja sai atirando nela, longe do Toji
        end
        hover()
        -- log JosseirGAG2 22/12 09:11: subiu pra Y 54, segurou a cura e CAIU ate o chao (Y 4) durante a habilidade;
        -- la embaixo ficou travada curando e o Toji matou (vida 69% -> 0). Agora: segura a cura SEM travar o loop,
        -- reaplicando o voo a cada frame pra ficar no ponto; e se cair mesmo assim, solta e sobe de novo antes de curar.
        local function holdHeal(k, dur)
            local tEnd = os.clock() + dur
            pcall(function() VIM:SendKeyEvent(true, k, false, game) end)
            while alive and running and os.clock() < tEnd do
                local h = hum(); if not h or h.Health <= 0 then break end
                ensureFly()
                local r = hrp()
                if r and bv then
                    local d = spot - r.Position
                    if d.Magnitude > 12 then break end   -- caiu/foi empurrado: solta e reposiciona
                    bv.Velocity = d.Magnitude > 0.5 and d.Unit * math.min(40, d.Magnitude * 6) or Vector3.zero
                end
                RunS.Heartbeat:Wait()
            end
            pcall(function() VIM:SendKeyEvent(false, k, false, game) end)
        end
        local lastHeal, hpLow = 0, hpFrac()
        t0 = os.clock()
        while alive and running and (hpFrac() < SAFE_HP or (USE_HEAL and GATE.limb())) and os.clock() - t0 < 45 do
            local h = hum(); if not h or h.Health <= 0 then return end
            ensureFly()
            local r0 = hrp()
            if r0 and GATE.inDomain(r0.Position) ~= GATE.inDomain(spot) then   -- entrou/saiu do dominio curando
                healAt, up = nil, r0.Position + Vector3.new(0, GATE.inDomain(r0.Position) and 10 or ESCAPE_HEIGHT, 0)
                spot, moved = up, false
            end
            if r0 and (r0.Position - spot).Magnitude > 8 then
                status(moved and "Maldicoes mortas - voltando pro ponto de cura" or "Caiu do ponto de cura - subindo de novo")
                moved = false
                GATE.force = true
                flyTo(spot, 4, 4)
                GATE.force = false
            end
            hover()
            local limb = GATE.limb()
            local cost = 25 + (limb and 40 or 0)
            if USE_HEAL and not GATE.pact() and ce() < cost then
                status(string.format("Energia baixa pra cura (%d, precisa %d) - carregando", math.floor(ce()), cost))
                chargeCE(math.min((cost + 25) / ceMax(), 0.95), 6)
            elseif not USE_HEAL and ceFrac() < 0.15 then
                chargeCE(0.6, 4)
            elseif USE_HEAL and not GATE.pact() and os.clock() - lastHeal > 0.5 then
                healHp = hpFrac()
                holdHeal(GATE.rctKey(), limb and 4.5 or 2.5)   -- segura a cura (membro: tempo de crescer + folga)
                lastHeal = os.clock()
            end
            status(string.format(GATE.pact() and "Esperando a vida voltar no alto (pacto: sem CT invertido): %d%%" or "Curando no alto: %d%%", math.floor(hpFrac() * 100)))
            -- Sem maldicao no raio e a vida caindo: registra quem esta por perto (pra saber quem bate)
            local mob = burst(4)
            if not mob and moved then
                spot = healAt or up
            elseif not mob and GATE.fightId == "toji" and hpFrac() < hpLow - 0.08 and os.clock() - (GATE.hurtSaid or -60) > 30 then
                GATE.hurtSaid = os.clock()
                if API.history then API.history(string.format("Vida caindo na cura (%d%%) sem maldicao alcancavel. Num raio de 600: %s", math.floor(hpFrac() * 100), GATE.curseList(600))) end
            end
            task.wait(0.25)
        end
        if GATE.limb() then GATE.limbOff = os.clock() + 60 end
        if ceFrac() < 0.6 then chargeCE(0.9, 6) end
        status("Vida ok - voltando pro boss")
    end

    ---------------- COLETAR DROP DO BOSS ----------------
    -- ex: prompt "Quebrar o selo" / "Maki Zen'in's Remnant"
    local DROP_WORDS = {"remnant", "seal", "selo", "quebrar", "break", "loot", "collect", "coletar", "pegar", "pick", "take", "relic", "charm", "drop", "reward", "chest", "bau"}
    local function isDropPrompt(o)
        if o:GetAttribute("LootPrompt") then return true end
        local t = ((o.ActionText or "") .. " " .. (o.ObjectText or "")):lower()
        for _, w in ipairs(DROP_WORDS) do if t:find(w, 1, true) then return true end end
        return false
    end
    local function promptWorldPos(o)
        local par = o.Parent
        if not par then return nil end
        if par:IsA("BasePart") then return par.Position end
        if par:IsA("Attachment") then return par.WorldPosition end
        if par:IsA("Model") then local ok, cf = pcall(par.GetPivot, par) if ok then return cf.Position end end
        local bp = par:FindFirstAncestorWhichIsA("BasePart")
        return bp and bp.Position
    end
    -- prompts que ja existiam antes do boss morrer (itens do chao etc.) -> nao coleta esses
    -- ponto fixo salvo por voce no hub (aba Pontos): S.fixed[id] = {x, y, z}
    function fixedPoint(id)
        local f = S.fixed and id and S.fixed[id]
        if type(f) == "table" and f[1] then return Vector3.new(f[1], f[2], f[3]) end
    end
    local function promptSnapshot(center, rad)
        local set = {}
        for _, o in ipairs(workspace:GetDescendants()) do
            if o:IsA("ProximityPrompt") then
                local p = promptWorldPos(o)
                if p and (p - center).Magnitude < (rad or 150) then set[o] = true end
            end
        end
        return set
    end
    local REWARD_WORDS = {"remnant", "seal", "selo", "quebrar", "break", "relic", "reward", "recompensa"}
    local function isRewardPrompt(o)
        local t = ((o.ActionText or "") .. " " .. (o.ObjectText or "")):lower()
        for _, w in ipairs(REWARD_WORDS) do if t:find(w, 1, true) then return true end end
        return false
    end
    function collectDrops(center, before, wide)
        if S.b_loot == false then return 0 end
        if GATE.bank then GATE.bank.flush(4) end   -- libera a mochila antes de pegar (so com o cofre remoto)
        before = before or {}
        local t0 = os.clock()
        local done, tries = {}, {}
        local collected = 0
        GATE.lootSeen = false
        while alive and running and os.clock() - t0 < 25 do
            -- acha o drop mais perto do lugar onde o boss morreu
            local best, bp, bd
            for _, o in ipairs(workspace:GetDescendants()) do
                -- so o que APARECEU depois da morte do boss, e com cara de recompensa do boss
                -- mamute: qualquer prompt NOVO perto conta (o drop dele pode ter outro texto)
                local ok = o:IsA("ProximityPrompt") and (isRewardPrompt(o) or (o:GetAttribute("LootPrompt") and collected == 0))
                if wide and not ok and o:IsA("ProximityPrompt") and o.Enabled and not before[o] then
                    local a = (o.ActionText or ""):lower()
                    ok = not a:find("go through") and not a:find("talk") and not a:find("kneel") and not a:find("challenge")
                        and not (o:FindFirstAncestorWhichIsA("Model") and o:FindFirstAncestorWhichIsA("Model"):FindFirstChildOfClass("Humanoid"))
                end
                if o:IsA("ProximityPrompt") and o.Enabled and not done[o] and not before[o] and ok then
                    local p = promptWorldPos(o)
                    if p and (p - center).Magnitude < ((wide or GATE.dropWide) and 130 or 60) then
                        local d = (p - center).Magnitude
                        if not bd or d < bd then best, bp, bd = o, p, d end
                    end
                end
            end
            if not best then
                if collected > 0 then break end          -- ja pegou a recompensa: para de coletar
                if os.clock() - t0 > 6 then break end   -- espera um pouco o drop aparecer
                task.wait(0.4)
            else
                GATE.lootSeen = true
                status("Coletando: " .. tostring(best.ActionText) .. " - " .. tostring(best.ObjectText))
                -- VAI VOANDO ate colado no prompt (log 22/12 02:14: o caminho a pe deixou voce no ar longe do
                -- "Break the seal" e depois embaixo do chao, Y -3). Para a 2 studs dele, parado, sem colisao da luta.
                GATE.fightNoclip = false
                local reach = math.max(math.min((best.MaxActivationDistance or 10) - 3, 6), 2)
                ensureFly()
                -- longe: atravessa teto/parede (Px_demonvx 18:30:58: em cima da arena do Jogo, travou no teto 90 studs acima)
                local me1 = myPos()
                local far = me1 and (me1 - bp).Magnitude or 0
                GATE.force = far > 12
                flyTo(bp + Vector3.new(0, 2, 0), 6 + far / FLY_SPEED, reach)
                GATE.force = false
                hover()
                local r = hrp()
                if r then r.CFrame = CFrame.new(r.Position, Vector3.new(bp.X, r.Position.Y, bp.Z)) end
                local dNow = r and (r.Position - bp).Magnitude or 99
                pcall(function() best.RequiresLineOfSight = false end)
                -- 3 jeitos, um de cada vez, parando assim que o prompt sumir
                if fireproximityprompt then pcall(fireproximityprompt, best) task.wait(0.6) end
                if best.Parent and best.Enabled then
                    pcall(function() best:InputHoldBegin() end)
                    task.wait((best.HoldDuration or 0) + 0.35)
                    pcall(function() best:InputHoldEnd() end)
                    task.wait(0.4)
                end
                if best.Parent and best.Enabled then
                    pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
                    task.wait((best.HoldDuration or 0) + 0.35)
                    pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
                    task.wait(0.8)
                end
                if best.Parent and best.Enabled then
                    status(string.format("Drop nao pegou (dist %.0f, segurar %.1fs, alcance %.0f) - tentando de novo",
                        dNow, best.HoldDuration or 0, best.MaxActivationDistance or 0))
                end
                -- se o prompt continua ali, tenta mais uma vez depois; senao foi coletado
                if not (best.Parent and best.Enabled) then status("Drop coletado!") collected = collected + 1 end
                tries[best] = (tries[best] or 0) + 1
                if tries[best] >= 5 or not (best.Parent and best.Enabled) then done[best] = true end
                t0 = math.max(t0, os.clock() - 20)   -- enquanto ainda tem drop pra tentar, nao estoura os 25 s
            end
        end
        return collected
    end

    ---------------- LINHA DE TIRO ----------------
    -- raio do ponto ate o boss ignorando voce, o boss e pecas que nao bloqueiam
    local function clearShot(from, br, boss)
        local ignore = {char(), boss}
        local target = br.Position
        for _ = 1, 6 do
            local rp = RaycastParams.new()
            rp.FilterType = Enum.RaycastFilterType.Exclude
            rp.FilterDescendantsInstances = ignore
            local hit = workspace:Raycast(from, target - from, rp)
            if not hit then return true end
            local inst = hit.Instance
            if inst:IsDescendantOf(boss) then return true end
            if (not inst.CanCollide and inst.Transparency > 0.5) or inst.Transparency >= 0.95 then
                ignore[#ignore+1] = inst          -- folha/efeito que nao segura tiro
            else
                local ents = entities()
                if ents and inst:IsDescendantOf(ents) then return true end   -- invocacao do boss conta
                return false
            end
        end
        return true
    end
    -- pesado (R) com a mesma mira do tiro. slack = metade do corpo do alvo (o alcance conta da borda)
    function GATE.heavy(farm, mob, h, r, slack)
        local gun, nm = isGun(), nameOf(mob)
        if not nm:find("%S") then nm = tostring(mob:GetAttribute("CurseName") or "inimigo") end   -- na raid o nome vem vazio
        return API.heavy({farm = farm, h = h, nm = nm,
            ready = function()
                if os.clock() < (GATE.blockUntil or 0) then return false end   -- bloqueando (F)
                if not gun then return true end
                local me, range = myPos(), API.gunRange()
                return me and (not range or (r.Position - me).Magnitude <= range + (slack or 3)) and clearShot(me + Vector3.new(0, 1.5, 0), r, mob)
            end,
            aim = function(press)
                if not gun then aimCam(r.Position) return end
                local v = workspace.CurrentCamera.ViewportSize
                local x, y = API.clickAt(v.X / 2, v.Y / 2, true)
                if not x then return false end
                AIM.lock = {part = r, px = x, py = y, t = os.clock()}
                VIM:SendMouseMoveEvent(x, y, game)
                if press then RunS.RenderStepped:Wait() end   -- a camera trava no alvo antes do R
            end})
    end
    -- procura em volta do boss um ponto com tiro livre (outros angulos, alturas e distancias)
    local function findClearSpot(br, boss, curAng, baseR, baseH)
        local angs = {0, 0.5, -0.5, 1, -1, 1.6, -1.6, 2.3, -2.3, math.pi}
        local hs = {0, 10, 20, -5, 30}
        local rs = {0, -8, 10}
        local op = OverlapParams.new()
        op.FilterType = Enum.RaycastFilterType.Exclude
        op.FilterDescendantsInstances = {char(), boss}
        for _, dh in ipairs(hs) do
            for _, da in ipairs(angs) do
                for _, dr in ipairs(rs) do
                    local a = curAng + da
                    local r = math.max(baseR + dr, 8)
                    local p = br.Position + Vector3.new(math.cos(a) * r, baseH + dh, math.sin(a) * r)
                    local solid = false
                    for _, part in ipairs(workspace:GetPartBoundsInRadius(p, 2.5, op)) do
                        if part.CanCollide then solid = true break end
                    end
                    if not solid and clearShot(p, br, boss) then return a, dh, (r - baseR) end
                end
            end
        end
        return nil
    end

    ---------------- LUTA ----------------
    local lastBossPos, lastBossName, lastBossId
    ---------------- MALDICOES NA LUTA DO TOJI: morrem antes dele, inclusive durante a cura ----------------
    -- 22/12 17:06 e 17:10 (JosseirGAG2): a vida caiu de 46% a 3% curando 140 studs acima do chao. Fugir pra longe nao
    -- resolve: quem acerta de longe tem que morrer. S.b_curse_r = raio no chao em volta de voce e do Toji.
    GATE.curseRec, GATE.curseSkip = setmetatable({}, {__mode = "k"}), setmetatable({}, {__mode = "k"})
    -- maldicao viva mais perto (mantem a atual ate morrer). Vale na luta do Toji e na fuga dela
    function GATE.curse()
        local ents, me = entities(), myPos()
        if S.b_curse_first == false or GATE.fightId ~= "toji" or not (ents and me) or GATE.inDomain(me) then return nil end
        if not (lastBossPos and (lastBossPos - me).Magnitude < 500) then return nil end
        local best, bd
        for _, m in ipairs(ents:GetChildren()) do
            if m:IsA("Model") and m:GetAttribute("Faction") == "Curse" and os.clock() >= (GATE.curseSkip[m] or 0) and not bossId(m) then
                local h, r = m:FindFirstChildOfClass("Humanoid"), m:FindFirstChild("HumanoidRootPart")
                if h and r and h.Health > 0 then
                    local o, q = r.Position - me, r.Position - lastBossPos
                    local flat = math.min(math.sqrt(o.X * o.X + o.Z * o.Z), math.sqrt(q.X * q.X + q.Z * q.Z))
                    if flat < (S.b_curse_r or 150) and math.abs(o.Y) < 300 then
                        if m == GATE.curseNow then return m end
                        if not bd or o.Magnitude < bd then best, bd = m, o.Magnitude end
                    end
                end
            end
        end
        GATE.curseNow = best
        return best
    end
    -- quem esta por perto, pro log: nome, grau, tecnica e distancia
    function GATE.curseList(rad)
        local ents, me, out = entities(), myPos(), {}
        for _, m in ipairs(ents and me and ents:GetChildren() or {}) do
            if m:IsA("Model") and m:GetAttribute("Faction") == "Curse" then
                local h, r = m:FindFirstChildOfClass("Humanoid"), m:FindFirstChild("HumanoidRootPart")
                local d = r and (r.Position - me).Magnitude
                if h and d and h.Health > 0 and d < rad then
                    out[#out+1] = string.format("%s[%s, %s] a %d", tostring(m:GetAttribute("CurseName") or nameOf(m)),
                        tostring(m:GetAttribute("CurseGrade") or "?"), tostring(m:GetAttribute("CurseTechnique") or m:GetAttribute("Technique") or "?"), math.floor(d))
                end
            end
        end
        return #out > 0 and table.concat(out, "; ") or "nenhuma"
    end
    -- atira nela ate morrer, passar maxT ou stop(). Fica a 85% do alcance da arma, no lado oposto ao boss, balancando
    function GATE.hitCurse(mob, bossRoot, maxT, stop, tag)
        local h, r = mob:FindFirstChildOfClass("Humanoid"), mob:FindFirstChild("HumanoidRootPart")
        if not (h and r) then return end
        local nm, gun = nameOf(mob), isGun()
        local rec = GATE.curseRec[mob]
        if not rec then
            rec = {hp = h.Health, idle = 0, spent = 0}
            GATE.curseRec[mob] = rec
            if API.history then API.history(string.format("Maldicao na luta do Toji (sua vida %d%%): %s", math.floor(hpFrac() * 100), GATE.curseList(400))) end
        end
        local range = gun and (GATE.wRange() or 70) or 8
        local D = gun and math.clamp(range * 0.85, 40, 110) or 4
        local function at(a, el)
            return r.Position + Vector3.new(math.cos(a) * math.cos(el) * D, math.sin(el) * D + (gun and 0 or 1), math.sin(a) * math.cos(el) * D)
        end
        local op = OverlapParams.new()
        op.FilterType = Enum.RaycastFilterType.Exclude
        op.FilterDescendantsInstances = {char(), mob}
        local function pick()
            local from = bossRoot and bossRoot.Parent and bossRoot.Position or myPos() or r.Position
            local s = bossRoot and bossRoot.Parent and 1 or -1   -- sem boss: fica do lado em que voce ja esta
            local base = math.atan2((r.Position.Z - from.Z) * s, (r.Position.X - from.X) * s)
            for _, gap in ipairs(gun and s == 1 and {60, 0} or {0}) do   -- 60: fora dos golpes medidos do Toji (ate 51 studs)
                for _, el in ipairs(gun and {0.7, 1, 0.4, 1.4} or {0}) do
                    for _, da in ipairs({0, 0.5, -0.5, 1, -1, 1.6, -1.6, 2.4, -2.4, math.pi}) do
                        local p = at(base + da, el)
                        if gap == 0 or (p - from).Magnitude >= gap then
                            local solid = false
                            for _, part in ipairs(workspace:GetPartBoundsInRadius(p, 2.5, op)) do
                                if part.CanCollide then solid = true break end
                            end
                            if not solid and clearShot(p + Vector3.new(0, 1.5, 0), r, mob) then return base + da, el end
                        end
                    end
                end
            end
            return base, 1.4
        end
        local ang, el = pick()
        local t0, last, bad, chk = os.clock(), os.clock(), 0, 0
        while alive and running and mob.Parent and h.Health > 0 and os.clock() - t0 < maxT do
            if stop() then break end
            local now, me = os.clock(), myPos()
            if not me then break end
            local dt = now - last
            last = now
            if now - chk > 0.4 then
                chk = now
                local near = gun and bossRoot and bossRoot.Parent and (bossRoot.Position - me).Magnitude < 52
                bad = (near or not clearShot(me + Vector3.new(0, 1.5, 0), r, mob)) and bad + 1 or 0
                if bad >= 3 then bad = 0 ang, el = pick() end
            end
            local spot = at(ang + (gun and 0.3 * math.sin(now * 1.3) or 0), el)
            local d = spot - me
            ensureFly()
            bv.Velocity = d.Magnitude > 1 and d.Unit * math.min(FLY_SPEED, d.Magnitude * 4) or Vector3.zero
            face(r.Position)
            local inRange = (r.Position - me).Magnitude <= range
            if h.Health < rec.hp - 0.5 then rec.idle, rec.spent = 0, 0
            elseif inRange then rec.idle = rec.idle + dt else rec.spent = rec.spent + dt end
            rec.hp = h.Health
            if rec.idle > 12 or rec.spent > 20 then
                GATE.curseSkip[mob], GATE.curseRec[mob] = now + 60, nil
                status(nm .. ": nao da pra acertar essa maldicao agora - deixando por 60 s")
                if API.history then API.history("Maldicao " .. nm .. (rec.idle > 12 and ": 12 s atirando sem tirar vida" or ": 20 s sem conseguir chegar") .. " - pulada por 60 s") end
                break
            end
            if inRange and not GATE.heavy("maldicao", mob, h, r) then if gun then shootAt(r.Position, r.AssemblyLinearVelocity, r) else aimCam(r.Position) m1() end end
            status(string.format("Maldicao primeiro%s: %s %d%% | vida %d%% | dist %d", tag or "", nm,
                math.floor(h.Health / math.max(h.MaxHealth, 1) * 100), math.floor(hpFrac() * 100), math.floor((r.Position - me).Magnitude)))
            task.wait(0.1)
        end
        hover()
        if h.Health <= 0 then
            GATE.curseRec[mob] = nil
            status(nm .. " eliminada")
            if API.history then API.history("Maldicao morta: " .. nm) end
        end
    end
    local function fight(boss)
        local h = boss:FindFirstChildOfClass("Humanoid")
        local br = boss:FindFirstChild("HumanoidRootPart")
        if not (h and br) then return end
        local nm = nameOf(boss)
        lastBossName = nm
        lastBossId = bossId(boss)
        GATE.fightId = lastBossId
        GATE.fightEnd = nil
        status("Alvo: " .. nm)
        local lastSkill, si, lastDomain = 0, 1, 0
        local t0 = os.clock()
        -- BOSS DENTRO DA SALA DO HANAMI (pelo NOME ou pela POSICAO): se voce esta fora,
        -- entra pelo portao de nevoa primeiro em vez de voar contra a parede
        -- ja esta no MESMO lugar que ele? (ve ele sem parede no meio e esta perto) -> nao precisa de porta
        local function sameSpace()
            local me = myPos()
            return me and (me - br.Position).Magnitude < 160 and clearShot(me + Vector3.new(0, 1.5, 0), br, boss)
        end
        if (lastBossId == "hanami" or inHanamiRoom(br.Position)) and sameSpace() then
            hanamiInside = true   -- voce esta dentro da sala com ele
        end
        -- portao da sala do boss: a sala carregada que contem o boss, ou um portao gravado perto dele (caverna)
        local gPos, gStand = GATE.fixed(lastBossId)
        if (lastBossId == "hanami" or gPos or inHanamiRoom(br.Position)) and not inHanamiRoom() and not sameSpace() then
            local outP = gStand or (gPos and GATE.outside(gPos, br.Position)) or hanamiOutside()
            local gateP = gPos or HANAMI_GATE
            status(nm .. " esta dentro de uma sala/caverna - indo pelo portao de nevoa")
            stopFly()
            local me = myPos()
            if me and (me - outP).Magnitude > 8 then travel(outP) end
            GATE.force = true
            pcall(tryStartChallenge, {name = lastBossId, pos = outP, gate = gateP, boss = lastBossId})
            GATE.force = false
            task.wait(0.8)
            if not inHanamiRoom() and not hanamiInside then
                status("Nao consegui entrar na sala de " .. nm .. " - tentando depois")
                bossCD[lastBossId] = os.clock() + 60
                skipBoss[boss] = os.clock() + 60
                return
            end
        end
        -- BOSS DE DESAFIO: so luta depois de iniciar o desafio
        -- (o jogo marca o jogador com InBossFight quando a luta de boss comeca)
        local lname = (nm .. " " .. boss.Name):lower()
        local isChallenge = false
        for _, w in ipairs({"yuta", "okkotsu", "mei mei", "meimei", "maki", "hanami", "jogo", "toji"}) do
            if lname:find(w, 1, true) then isChallenge = true break end
        end
        -- qualquer boss com um prompt "Challenge" perto tambem e desafio
        if not isChallenge then
            for _, o in ipairs(boss:GetDescendants()) do
                if o:IsA("ProximityPrompt") and ((o.ActionText or ""):lower():find("challenge") or (o.ActionText or ""):lower():find("desafi")) then
                    isChallenge = true break
                end
            end
        end
        if not isChallenge then
            for _, o in ipairs(workspace:GetDescendants()) do
                if o:IsA("ProximityPrompt") and o.Enabled and (o.ActionText or ""):lower():find("challenge") then
                    local par = o.Parent
                    local p = par and (par:IsA("BasePart") and par.Position or par:IsA("Attachment") and par.WorldPosition)
                    if p and (p - br.Position).Magnitude < 20 then isChallenge = true break end
                end
            end
        end
        -- outra conta / outro jogador ja desafiou esse boss: o jogo marca o PLAYER dele com InBossFight
        -- (atributo de Player replica pra todos). Se ele esta perto do boss, entra na luta junto em vez de
        -- tentar desafiar de novo (o prompt some/trava durante a luta e o farm ficava so olhando).
        local joinedWith
        GATE.joined = nil
        if not pl:GetAttribute("InBossFight") then
            local op = GATE.ally(lastBossId)   -- pelo nome do boss: vale mesmo com ele no dominio, longe do boss
            joinedWith = op and op.Name
        end
        if not joinedWith and isChallenge and not pl:GetAttribute("InBossFight") then
            for _, op in ipairs(Players:GetPlayers()) do
                if op ~= pl and op:GetAttribute("InBossFight") then
                    local oc = op.Character
                    local orr = oc and oc:FindFirstChild("HumanoidRootPart")
                    if orr and (orr.Position - br.Position).Magnitude < 300 then joinedWith = op.Name break end
                end
            end
        end
        if joinedWith then
            status(nm .. " ja foi desafiado por " .. joinedWith .. " - entrando na luta junto")
        elseif isChallenge and not pl:GetAttribute("InBossFight") then
            for tries = 1, 3 do
                if not (alive and running and boss.Parent) then return end
                if pl:GetAttribute("InBossFight") then break end
                status("Iniciando o desafio de " .. nm .. " (" .. tries .. "/3)")
                tryStartChallenge({name = nm, pos = br.Position, ally = lastBossId})
                local tw, op = os.clock(), nil
                while alive and running and not pl:GetAttribute("InBossFight") and os.clock() - tw < 5 do
                    op = GATE.ally(lastBossId)
                    if op then break end
                    task.wait(0.2)
                end
                if op and not pl:GetAttribute("InBossFight") then joinedWith = op.Name break end
            end
            if joinedWith then
                status(nm .. " ja foi desafiado por " .. joinedWith .. " - entrando na luta junto")
            elseif not pl:GetAttribute("InBossFight") then
                -- sem a luta iniciada, atirar no modelo nao adianta: pula esse boss por um tempo
                status("Nao consegui iniciar o desafio de " .. nm .. " - tentando de novo em 20s")
                skipBoss[boss] = os.clock() + 20
                if lastBossId then bossCD[lastBossId] = os.clock() + 120 end
                return
            end
            if not joinedWith then status("Desafio de " .. nm .. " iniciado!") end
        end
        -- ponto FIXO no ar: direcao do mundo (nao gira junto com o boss)
        local orbitAng = math.random() * math.pi * 2
        do
            local me = myPos()
            if me then
                local f = Vector3.new(me.X - br.Position.X, 0, me.Z - br.Position.Z)
                if f.Magnitude > 1 then orbitAng = math.atan2(f.Z, f.X) end
            end
        end
        local lastTick = os.clock()
        local losH, losR, lastLos, blockedSince = 0, 0, 0, nil
        local mamAnchor, mamFixed, mamBaseY = nil, false, nil
        if lastBossId == "mammoth" then markMammothSpawn(br.Position) end
        local promptsBefore = promptSnapshot(br.Position, 250)
        GATE.fightNoclip = S.b_fight_noclip ~= false
        -- tamanho do boss (metade da largura) -> distancia minima dinamica pra nao ficar dentro/colado nele
        local bossR = 3
        pcall(function() local e = boss:GetExtentsSize() bossR = math.clamp(math.max(e.X, e.Z) / 2, 2, 25) end)
        GATE.pend = nil
        local W = {hp = h.Health, hpT = os.clock(), tries = 0, oddT = 0, oddN = 0}
        -- luta retomada no meio: o lugar da arena e o que ja estava valendo (retomar DENTRO do dominio trocava os dois)
        if GATE.homeAt and GATE.homeAt.id == lastBossId and os.clock() - GATE.homeAt.t < 60 then W.home = GATE.homeAt.p end
        if API.history then API.history(string.format("Luta: %s com %d%% de vida", nm, math.floor(h.Health / math.max(h.MaxHealth, 1) * 100))) end
        local wasInFight = false
        local joinSeenAt = os.clock()
        local function bossDead()
            local flag = GATE.on("InBossFight")
            if flag then wasInFight = true end
            if h.Health <= 0.5 or (boss.Parent and h:GetState() == Enum.HumanoidStateType.Dead) then W.sure = true return true end
            local frac = h.Health / math.max(h.MaxHealth, 1)
            for _, k in ipairs({"Dead", "Down", "Downed", "Defeated", "Exorcised", "Dying"}) do
                local v = boss:GetAttribute(k)
                if v == true or (type(v) == "number" and v > 0) then
                    -- com a luta ainda marcada e vida sobrando pode ser so uma queda: tem que durar 3 s
                    W.downT = W.downT or os.clock()
                    if not flag or frac <= 0.05 or os.clock() - W.downT > 3 then W.sure = true return true end
                    return false
                end
            end
            W.downT = nil
            -- modelo sumiu: fora de luta marcada pelo jogo (mamute etc.) e morte; com a luta viva e so streaming/dominio
            if GATE.inDomain(myPos()) or W.domIn then GATE.graceUntil = os.clock() + 6 end
            if not boss.Parent and not wasInFight and os.clock() >= (GATE.graceUntil or 0) and not (joinedWith and GATE.ally(lastBossId)) then W.sure = frac <= 0.15 or lastBossId == "mammoth" return true end
            -- corpo sumiu com ate 5% de vida, fora do dominio: morreu (a marca da luta ainda fica ligada uns segundos)
            if boss.Parent or frac > 0.05 or W.domIn or GATE.inDomain(myPos()) then W.goneT = nil
            else
                W.goneT = W.goneT or os.clock()
                if os.clock() - W.goneT > 1.5 then W.sure = true return true end
            end
            -- o jogo tira a marca InBossFight quando a luta acaba. Ela tem que ficar fora por 3 s, longe do dominio
            if flag or not wasInFight or os.clock() < (GATE.graceUntil or 0) then W.outT = nil
            else
                W.outT = W.outT or os.clock()
                if os.clock() - W.outT > 3 then W.sure = frac <= 0.05 return true end
            end
            -- entrou na luta de outra conta: acabou quando ninguem perto do boss tem mais InBossFight
            if joinedWith and not wasInFight then
                local any = GATE.ally(lastBossId) ~= nil
                for _, op in ipairs(any and {} or Players:GetPlayers()) do
                    if op ~= pl and op:GetAttribute("InBossFight") then
                        local orr = op.Character and op.Character:FindFirstChild("HumanoidRootPart")
                        if orr and (orr.Position - br.Position).Magnitude < 300 then any = true break end
                    end
                end
                if any then joinSeenAt = os.clock() elseif os.clock() - joinSeenAt > 4 then W.sure = frac <= 0.15 return true end
            end
            return false
        end
        while alive and running and not bossDead() and os.clock() - t0 < 600 do
            if not isBoss(boss) then
                GATE.graceUntil = 0
                status(nm .. " foi desmarcado - saindo da luta")
                lastBossPos = nil
                hover()
                return
            end
            local myH = hum()
            if not myH or myH.Health <= 0 then
                if API.history then API.history("Voce morreu na luta: " .. nm .. " ficou com " .. math.floor(h.Health / math.max(h.MaxHealth, 1) * 100) .. "%") end
                GATE.graceUntil = 0
                return
            end
            if not boss.Parent then
                -- o modelo dele saiu da memoria (dominio/longe). Luta viva: quem espera ele voltar e o GATE.holdFight
                hover()
                local join = joinedWith and GATE.ally(lastBossId) ~= nil
                if not W.goneT and (join or pl:GetAttribute("InBossFight") or os.clock() < (GATE.graceUntil or 0)) then
                    if join then GATE.joined = lastBossId end   -- GATE.holdFight espera aqui enquanto a outra conta lutar
                    -- se a luta acabar sem ele voltar, procura o drop antes de sair (GATE.lootPending)
                    GATE.pend = {id = lastBossId, nm = nm, pos = lastBossPos or W.home, before = promptsBefore, t = os.clock(), n = 0}
                    status(nm .. " sumiu da tela com a luta viva - esperando ele voltar")
                    return
                end
                task.wait(0.2)
                continue
            end
            local mobC = GATE.curse()
            if needEscape() then
                escapeAndHeal()
                W.hpT = os.clock()
            elseif mobC then
                GATE.hitCurse(mobC, br, 45, function() return needEscape() or bossDead() end)
                W.hpT, W.kT = os.clock(), 0
            elseif USE_SKILLS and ceFrac() < CE_LOW then
                -- energia baixa: sai um pouco, carrega e volta
                local me = myPos()
                if me then flyTo(me + Vector3.new(0, 40, 0), 3, 4) end
                chargeCE(0.9, 7)
            else
                if not GATE.inDomain(br.Position) then lastBossPos = br.Position end   -- nunca guarda a arena do dominio
                local gun = isGun()
                local behind
                local isMam = (lastBossId == "mammoth")
                local mamVisible = true
                -- EXPANSAO DE DOMINIO do boss: o jogo leva voce pra arena do dominio, longe do mapa
                -- (log JosseirGAG2 22/12 10:03:34: Naoya, de 1605,126,-610 pra -23974,3006,-23977; Config.Domains:
                -- TimeCellMoonPalace Duration 12, Radius 65, SureHit "Frame"). La o ponto gravado/caminho do mapa nao
                -- valem: fica dentro da arena, longe do boss, rodeando e atirando ate o dominio acabar.
                local meD = myPos()
                if meD then
                    if GATE.inDomain(meD) or (W.home and (meD - W.home).Magnitude > 1500) then
                        if not W.domIn then
                            W.domIn = os.clock()
                            if API.history then API.history(nm .. " abriu dominio (levado pra arena do dominio)") end
                        end
                    else
                        if W.domIn then
                            status(nm .. ": dominio acabou - voltando ao normal")
                            -- 22/12 13:09:35: depois do dominio o boss ficou preso num ponto velho e 41 s sem perder vida
                            GATE.pinOff = os.clock() + 4
                            W.hpT, W.kT, W.anchor = os.clock(), 0, nil
                        end
                        W.domIn, W.home = nil, meD
                        GATE.homeAt = {id = lastBossId, p = meD, t = os.clock()}
                    end
                end
                -- um dos dois ja voltou do dominio e o outro nao: espera parado, nunca vai atras
                if meD and GATE.inDomain(meD) ~= GATE.inDomain(br.Position) then
                    if not W.apartT and API.history then API.history(nm .. (GATE.inDomain(meD) and ": voce esta no dominio e ele nao" or ": voce voltou do dominio e ele ainda nao") .. " - esperando") end
                    W.apartT = W.apartT or os.clock()
                    W.hpT = os.clock()
                    GATE.pinOff, GATE.graceUntil = os.clock() + 2, os.clock() + 6
                    ensureFly() hover()
                    status(string.format("%s: esperando o dominio acabar pros dois (%d s)", nm, math.floor(os.clock() - W.apartT)))
                    if os.clock() - W.apartT > 30 and not GATE.inDomain(meD) then
                        skipBoss[boss] = os.clock() + 60
                        if API.history then API.history(nm .. ": nao voltou do dominio em 30 s - seguindo o ciclo") end
                        return
                    end
                    task.wait(0.1)
                    continue
                end
                W.apartT = nil
                W.domUse = W.domIn and meD and (br.Position - meD).Magnitude < 150
                if W.domUse then
                    local away = Vector3.new(meD.X - br.Position.X, 0, meD.Z - br.Position.Z)
                    away = away.Magnitude > 0.5 and away.Unit or Vector3.new(1, 0, 0)
                    local ang = os.clock() * 0.8
                    local dir = (away + Vector3.new(math.cos(ang), 0, math.sin(ang)) * 0.6).Unit
                    if gun then
                        behind = br.Position + dir * math.clamp(S.b_gun_dist or 22, 25, 40) + Vector3.new(0, 12, 0)
                    else
                        behind = br.Position + dir * 4 + Vector3.new(0, 1, 0)
                    end
                    status(string.format("%s abriu DOMINIO - lutando dentro da arena (%d s) | vida %d%%",
                        nm, math.floor(os.clock() - W.domIn), math.floor(hpFrac() * 100)))
                elseif isMam then
                    -- MAMUTE: entra no chao/paredes. Fica PARADO num ponto fixo no ar (lugar aberto)
                    -- e so ataca quando ele aparece a vista. Nunca desce atras dele.
                    local now = os.clock()
                    if not mamAnchor then
                        local base, bd, place = nil, nil, nil
                        for _, mp in ipairs(MAMMOTH_PLACES) do
                            local d = (mp.stand - br.Position).Magnitude
                            if not bd or d < bd then base, bd, place = mp.stand, d, mp end
                        end
                        local saved = place and bd <= 400 and fixedPoint("mam_" .. place.id)
                        if saved then
                            mamAnchor = saved             -- ponto salvo por voce no hub
                            mamFixed = true
                        elseif place and bd <= 400 and place.fight then
                            mamAnchor = place.fight       -- ponto fixo salvo: fica SEMPRE nele
                            mamFixed = true
                        else
                            if not base or bd > 400 then base = br.Position end
                            local g = groundAt(base) or base
                            mamAnchor = Vector3.new(base.X, g.Y + (S.b_mam_h or 45), base.Z)
                            mamBaseY = mamAnchor.Y
                        end
                    end
                    -- o boss esta debaixo da terra? (tem chao em cima dele)
                    local under = false
                    do
                        local rp = RaycastParams.new()
                        rp.FilterType = Enum.RaycastFilterType.Exclude
                        rp.FilterDescendantsInstances = {char(), boss}
                        local top = br.Position + Vector3.new(0, 250, 0)
                        local hit = workspace:Raycast(top, Vector3.new(0, -250, 0), rp)
                        if hit and hit.Position.Y > br.Position.Y + 3 then under = true end
                    end
                    local me = myPos()
                    mamVisible = (not under) and me ~= nil and clearShot(me + Vector3.new(0, 1.5, 0), br, boss)
                    -- se ele esta a vista mas longe demais pro tiro (alcance 78), chega mais perto PELO AR
                    if not mamFixed and not under and now - lastLos > 1 then
                        lastLos = now
                        local flat = Vector3.new(br.Position.X - mamAnchor.X, 0, br.Position.Z - mamAnchor.Z)
                        if flat.Magnitude > 65 then
                            local np = mamAnchor + flat.Unit * (flat.Magnitude - 50)
                            local g = groundAt(np)
                            local ny = (g and g.Y or (mamBaseY or np.Y)) + (S.b_mam_h or 45)
                            ny = math.min(ny, (mamBaseY or ny) + 24)
                            mamAnchor = Vector3.new(np.X, ny, np.Z)
                        elseif not mamVisible and me and mamAnchor.Y < (mamBaseY or mamAnchor.Y) + 24 then
                            -- tem algo na frente: sobe um pouco (no maximo +24 da altura inicial)
                            mamAnchor = mamAnchor + Vector3.new(0, 8, 0)
                        end
                    end
                    behind = mamAnchor
                    if not mamVisible then
                        status(under and (nm .. " entrou no chao - esperando parado no ar") or (nm .. " fora de vista - esperando"))
                    end
                elseif gun and lastBossId == "jogo" and fixedPoint("jogo") then
                    -- JOGO COM PONTO GRAVADO: o ponto e o centro. Fica rodeando ele o tempo todo (desvia dos ataques),
                    -- na altura do ponto, sem passar de S.b_jogo_pr studs (max 15). O raio varia pra nao ser previsivel.
                    local now = os.clock()
                    local dt = math.min(now - lastTick, 0.3)
                    lastTick = now
                    local cen = fixedPoint("jogo")
                    local rmax = math.clamp(S.b_jogo_pr or 15, 4, 15)
                    local rr = rmax * (0.65 + 0.35 * math.sin(now * 0.9))
                    orbitAng = orbitAng + ((S.b_jogo_spd or 45) / math.max(rr, 4)) * dt * (S.b_jogo_dir == -1 and -1 or 1)
                    behind = cen + Vector3.new(math.cos(orbitAng) * rr, 0, math.sin(orbitAng) * rr)
                    if now - lastLos > 0.4 then
                        lastLos = now
                        local me = myPos()
                        if me and not clearShot(me + Vector3.new(0, 1.5, 0), br, boss) then
                            blockedSince = blockedSince or now
                            if now - blockedSince > 0.6 then orbitAng = orbitAng + math.pi / 3 blockedSince = nil end
                        else
                            blockedSince = nil
                        end
                    end
                elseif gun and lastBossId == "jogo" then
                    -- JOGO: arena de teto baixo e ele ataca de longe -> altura gravada por voce (S.b_jogo_h, altura
                    -- acima do chao; boss tem a raiz ~3 acima do chao) e SEMPRE circulando enquanto atira
                    local now = os.clock()
                    local dt = math.min(now - lastTick, 0.3)
                    lastTick = now
                    local radius = math.max(S.b_jogo_r or 18, 8)
                    orbitAng = orbitAng + ((S.b_jogo_spd or 45) / radius) * dt * (S.b_jogo_dir == -1 and -1 or 1)
                    local hgt = math.max((S.b_jogo_h or 6) - 3, 0) + math.min(losH, 2)
                    behind = br.Position + Vector3.new(math.cos(orbitAng) * (radius + losR), hgt, math.sin(orbitAng) * (radius + losR))
                    if now - lastLos > 0.4 then
                        lastLos = now
                        local me = myPos()
                        if me and not clearShot(me + Vector3.new(0, 1.5, 0), br, boss) then
                            blockedSince = blockedSince or now
                            if now - blockedSince > 0.6 then
                                orbitAng = orbitAng + math.pi / 3   -- pula pra outro ponto do circulo
                                blockedSince = nil
                            end
                        else
                            blockedSince = nil
                        end
                    end
                elseif gun and fixedPoint(lastBossId) and (lastBossId == "hanami" or isMam or (function()
                    -- ponto fixo so vale se o boss esta perto dele (55) e o tiro dali e livre (log: Maki a 86 studs atras
                    -- das arvores, 75 s sem tirar vida parado no ponto). Senao usa o ponto inteligente abaixo.
                    local fp = fixedPoint(lastBossId)
                    if os.clock() - (W.fpT or 0) > 1 then
                        W.fpT = os.clock()
                        W.fpOk = (fp - br.Position).Magnitude < 55 and clearShot(fp + Vector3.new(0, 1.5, 0), br, boss)
                    end
                    return W.fpOk
                end)()) then
                    -- PONTO FIXO salvo pra esse boss: fica sempre nele atirando
                    behind = fixedPoint(lastBossId)
                elseif gun then
                    -- fica no alto CIRCULANDO o boss, so atirando
                    local now = os.clock()
                    local dt = math.min(now - lastTick, 0.3)
                    lastTick = now
                    local radius = math.max(S.b_gun_dist or 22, 8)
                    if lastBossId == "mammoth" then radius = math.max(radius, 40) end   -- mamute e gigante
                    local spd = (S.b_orbit or 30) / radius      -- velocidade em studs/s -> rad/s
                    if S.b_orbit_on == true then orbitAng = orbitAng + spd * dt end
                    radius = radius + losR
                    local hgt = (S.b_gun_h or 12) + losH
                    if lastBossId == "hanami" or hanamiInside then
                        -- sala fechada: fica baixo e perto (sem bater no teto/paredes)
                        hgt = math.min(hgt, 6 + losH)
                        radius = math.min(radius, 16)
                    end
                    if lastBossId == "mammoth" then hgt = math.max(hgt, 25 + losH) end
                    -- TOJI NO CHAO (kite): ele e corpo a corpo e rapido. No alto ele subia atras de voce e o hub ficava
                    -- subindo/descendo sem atirar. Agora fica BAIXO (quase na altura dele) e LONGE, sempre na direcao
                    -- oposta a ele: quando ele avanca, voce recua atirando. Sem giro em volta dele.
                    -- tiro livre acima do terreno: Toji (toggle proprio) e os outros bosses de area aberta
                    local tm = lastBossId == "toji" and GATE.tojiM
                    W.kite = (lastBossId == "toji" and S.b_toji_ground ~= false and tm ~= "alto")
                        or (tm == "bloqueio")
                        or (lastBossId ~= "toji" and S.b_smart_spot ~= false and lastBossId ~= "mammoth"
                            and lastBossId ~= "hanami" and not hanamiInside)
                    behind = br.Position + Vector3.new(math.cos(orbitAng) * radius, hgt, math.sin(orbitAng) * radius)
                    if W.kite then
                        -- Ponto = (angulo, distancia, altura extra) RELATIVO ao Toji, flutuando S.b_kite_h acima do
                        -- TERRENO daquele lugar (morro/relevo) e nunca abaixo dele. So escolhe ponto com TIRO LIVRE
                        -- (raio ate o corpo dele sem tronco/chao/pedra no meio). Reavalia a cada 2 s ou quando o tiro
                        -- de onde voce esta fica bloqueado 2 vezes seguidas (0,3 s cada).
                        local kd = math.max(S.b_kite_dist or 30, 15)
                        if tm == "longe" then
                            -- bem longe: 85% do alcance da sua arma (WeaponStats), entre 40 e 75 studs; sem dado, 60
                            kd = math.clamp((GATE.wRange() or 70) * 0.85, 40, 75)
                        end
                        local kh = S.b_kite_h or 8
                        local rpk = RaycastParams.new()
                        rpk.FilterType = Enum.RaycastFilterType.Exclude
                        local ign = {char(), boss}
                        rpk.FilterDescendantsInstances = ign
                        local function groundY(p)
                            -- ignora copa de arvore/folha sem colisao: quer o chao de verdade
                            for _ = 1, 4 do
                                local g = workspace:Raycast(p + Vector3.new(0, 80, 0), Vector3.new(0, -220, 0), rpk)
                                if not g then return nil end
                                if g.Instance.CanCollide then return g.Position.Y end
                                ign[#ign+1] = g.Instance
                                rpk.FilterDescendantsInstances = ign
                            end
                        end
                        local function spotAt(a, r, dh)
                            local p = br.Position + Vector3.new(math.cos(a) * r, 0, math.sin(a) * r)
                            local gy = groundY(p) or br.Position.Y
                            return Vector3.new(p.X, math.max(gy + kh, br.Position.Y + 2) + dh, p.Z)
                        end
                        local me0 = myPos()
                        local need = W.kA == nil or now - (W.kT or 0) > 2
                        if not need and me0 and now - (W.kC or 0) > 0.3 then
                            W.kC = now
                            if clearShot(me0 + Vector3.new(0, 1.5, 0), br, boss) then W.kBad = 0 else W.kBad = (W.kBad or 0) + 1 end
                            if W.kBad >= 2 then need = true end
                        end
                        if need then
                            W.kT, W.kBad = now, 0
                            local base = W.kA or orbitAng
                            if me0 then
                                local fl = Vector3.new(me0.X - br.Position.X, 0, me0.Z - br.Position.Z)
                                if fl.Magnitude > 1 then base = math.atan2(fl.Z, fl.X) end   -- lado oposto ao dele
                            end
                            local opk = OverlapParams.new()
                            opk.FilterType = Enum.RaycastFilterType.Exclude
                            opk.FilterDescendantsInstances = {char(), boss}
                            local found
                            for _, dh in ipairs({0, 6, 14, 24}) do
                                for _, da in ipairs({0, 0.4, -0.4, 0.8, -0.8, 1.3, -1.3, 1.9, -1.9}) do
                                    for _, dr in ipairs({0, -10, 10}) do
                                        local a, r = base + da, math.max(kd + dr, 15)
                                        local p = spotAt(a, r, dh)
                                        local solid = false
                                        for _, part in ipairs(workspace:GetPartBoundsInRadius(p, 2.5, opk)) do
                                            if part.CanCollide then solid = true break end
                                        end
                                        if not solid and clearShot(p + Vector3.new(0, 1.5, 0), br, boss) then found = {a, r, dh} break end
                                    end
                                    if found then break end
                                end
                                if found then break end
                            end
                            if found then
                                W.kA, W.kR, W.kH = found[1], found[2], found[3]
                            else
                                W.kA, W.kR, W.kH = base, kd, 30
                                status(nm .. ": sem tiro livre por perto - subindo acima das arvores")
                            end
                        end
                        if tm == "lateral" then
                            -- andando de lado sem parar (25 studs/s), troca de sentido a cada 4 s: ataque mirado em voce erra
                            W.lDir = W.lDir or 1
                            if now - (W.lFlip or 0) > 4 then W.lFlip, W.lDir = now, -(W.lDir) end
                            W.kA = W.kA + W.lDir * (25 / math.max(W.kR, 10)) * dt
                            W.kT = now   -- o giro continuo substitui a reavaliacao de 2 s (o tiro bloqueado ainda reavalia)
                        end
                        behind = spotAt(W.kA, W.kR, W.kH)
                        orbitAng = W.kA
                    end
                    -- LINHA DE TIRO: se tem pedra/arvore/parede entre voce e o boss, muda de lugar
                    if now - lastLos > 0.4 and not W.kite then
                        lastLos = now
                        local me = myPos()
                        if me and (me - behind).Magnitude < 12 then
                            if clearShot(me + Vector3.new(0, 1.5, 0), br, boss) then
                                blockedSince = nil
                            else
                                blockedSince = blockedSince or now
                                if now - blockedSince > 0.5 then
                                    local ang, dh, dr = findClearSpot(br, boss, orbitAng, radius - losR, S.b_gun_h or 12)
                                    if ang then
                                        orbitAng, losH, losR = ang, dh, dr
                                        W.losAt = now
                                        status("Algo na frente do tiro - mudando de posicao")
                                    end
                                    blockedSince = nil
                                end
                            end
                        end
                    end
                else
                    behind = br.Position - br.CFrame.LookVector * BEHIND_DIST + Vector3.new(0, 1, 0)
                end
                -- DISTANCIA MINIMA dinamica (tamanho do boss + folga): nunca dentro/colado nele, nem no ponto fixo
                -- boss que da DASH (Toji/Maki/Yuta): seguir a posicao crua dele fazia voce pular 20-30 studs por segundo
                -- (log do Px_demonvx). Segue uma posicao SUAVIZADA do boss; o tiro continua mirando nele de verdade.
                if behind and gun and not isMam and not fixedPoint(lastBossId) and not W.kite and not W.domUse then
                    W.anchor = W.anchor and W.anchor:Lerp(br.Position, 0.2) or br.Position
                    if (W.anchor - br.Position).Magnitude > 60 then W.anchor = br.Position end
                    behind = behind + (W.anchor - br.Position)
                end
                if behind and not isMam and not (lastBossId == "jogo" and fixedPoint("jogo")) then
                    -- com arma a distancia minima e a de tiro (S.b_gun_dist): a suavizacao atrasava voce e o clamp so
                    -- garantia corpo+10 (~13 studs), perto o bastante pro Toji te alcancar e subir atras de voce
                    local minD = bossR + (gun and (S.b_min_gap or 10) or 2)
                    if gun then minD = math.max(minD, (S.b_gun_dist or 22) * 0.85) end
                    local off = behind - br.Position
                    local flatOff = Vector3.new(off.X, 0, off.Z)
                    if gun and off.Magnitude < minD then
                        local dir = flatOff.Magnitude > 0.5 and flatOff.Unit or Vector3.new(math.cos(orbitAng), 0, math.sin(orbitAng))
                        behind = br.Position + dir * minD + Vector3.new(0, math.max(off.Y, 4), 0)
                    end
                end
                -- BOSS ANORMAL (arremessado/voando/fisica doida): velocidade absurda ou muito acima do chao.
                -- Para de encostar: sobe e se afasta um pouco, espera ele assentar e volta (no max 3 vezes seguidas).
                if not isMam and lastBossId ~= "jogo" and os.clock() - W.oddT > 0.5 then
                    W.oddT = os.clock()
                    local v = br.AssemblyLinearVelocity.Magnitude
                    local rpo = RaycastParams.new()
                    rpo.FilterType = Enum.RaycastFilterType.Exclude
                    rpo.FilterDescendantsInstances = {char(), boss}
                    local gh = workspace:Raycast(br.Position, Vector3.new(0, -200, 0), rpo)
                    local airY = gh and (br.Position.Y - gh.Position.Y) or 0
                    if (v > 140 or airY > 30) and W.oddN < 3 then
                        W.oddN = W.oddN + 1
                        status(string.format("%s com fisica estranha (vel %d, %d no ar) - afastando e esperando assentar", nm, math.floor(v), math.floor(airY)))
                        local r0 = hrp()
                        if r0 then
                            local away = Vector3.new(r0.Position.X - br.Position.X, 0, r0.Position.Z - br.Position.Z)
                            away = away.Magnitude > 0.5 and away.Unit or Vector3.new(1, 0, 0)
                            ensureFly(); flyTo(r0.Position + away * 15 + Vector3.new(0, 10, 0), 2, 3)
                        end
                        -- boss PARADO no ar na sua altura (vel ~0) = ele subiu atras de voce (nao e arremesso).
                        -- Ficar parado esperando deixava ele chegar e bater (log: vida 100 -> 62%). Agora recua
                        -- atirando ate ficar a distancia de tiro + 15, e so volta ao normal quando ele assentar.
                        local tq = os.clock()
                        local keep = (S.b_gun_dist or 22) + 15
                        while alive and running and boss.Parent and h.Health > 0 and os.clock() - tq < 6 do
                            local vb = br.AssemblyLinearVelocity.Magnitude
                            local r1 = hrp()
                            local gd = workspace:Raycast(br.Position, Vector3.new(0, -200, 0), rpo)
                            local air1 = gd and (br.Position.Y - gd.Position.Y) or 0
                            if vb < 25 and air1 < 15 then break end
                            if r1 and bv then
                                local aw = Vector3.new(r1.Position.X - br.Position.X, 0, r1.Position.Z - br.Position.Z)
                                local dist = aw.Magnitude
                                aw = dist > 0.5 and aw.Unit or Vector3.new(1, 0, 0)
                                bv.Velocity = dist < keep and (aw * math.min(FLY_SPEED, 60) + Vector3.new(0, 6, 0)) or Vector3.zero
                            end
                            if gun and not GATE.heavy("boss", boss, h, br, bossR) then shootAt(br.Position, br.AssemblyLinearVelocity, br) end
                            task.wait(0.15)
                        end
                        hover()
                    elseif v < 60 and airY < 15 then
                        W.oddN = 0
                    end
                end
                -- SEM PROGRESSO. Luta viva (InBossFight): 12 s -> solta o boss e troca de lugar; 24 s -> recomeca a luta do
                -- zero (foi o que resolveu em 22/12 13:10:21). Nunca abandona. Fora disso: 25 s troca, 100 s desiste por 60 s
                if h.Health < W.hp - 0.5 then W.hp, W.hpT, W.tries = h.Health, os.clock(), 0
                GATE.stalls[lastBossId] = nil
                elseif h.Health > W.hp then W.hp = h.Health end   -- boss regenerou: compara com o valor novo
                if W.domIn then W.hpT = os.clock() end
                local live = GATE.on("InBossFight")
                if os.clock() - W.hpT > (live and 12 or 25) * (W.tries + 1) and not isMam then
                    W.tries = W.tries + 1
                    GATE.pinOff = os.clock() + 8
                    if live and W.tries >= 2 then
                        local n = (GATE.stalls[lastBossId] or 0) + 1
                        GATE.stalls[lastBossId] = n
                        status(nm .. ": sem tirar vida ha " .. math.floor(os.clock() - W.hpT) .. " s - recomecando a luta (" .. n .. ")")
                        if API.history then API.history(nm .. ": sem tirar vida, recomecando a luta (" .. n .. ")") end
                        local me2 = myPos()
                        if me2 and n % 2 == 0 then   -- na segunda vez, tenta do outro lado dele
                            local o = Vector3.new(br.Position.X - me2.X, 0, br.Position.Z - me2.Z)
                            if o.Magnitude > 1 and o.Magnitude < 120 then ensureFly() flyTo(br.Position + o.Unit * 25 + Vector3.new(0, 15, 0), 3, 5) end
                        end
                        hover()
                        return
                    end
                    orbitAng = orbitAng + math.pi * 0.6
                    losH = (W.tries % 2 == 1) and 6 or 0
                    W.kT = 0   -- Toji no chao: escolhe outro ponto com tiro livre agora
                    status(nm .. ": sem tirar vida ha " .. math.floor(os.clock() - W.hpT) .. " s - trocando de posicao (" .. W.tries .. ")")
                    if W.tries >= 4 then
                        status(nm .. ": nada funciona - deixando pra depois")
                        skipBoss[boss] = os.clock() + 60
                        if lastBossId then bossCD[lastBossId] = os.clock() + 60 end
                        hover()
                        return
                    end
                end
                -- VARIAS CONTAS: todas usam o mesmo ponto (config compartilhada) e os corpos bloqueiam o tiro.
                -- Cada conta perto do ponto ganha um lugar proprio num circulo em volta dele, pela ordem do
                -- UserId (todas calculam a mesma ordem, entao ninguem fica pulando de lugar).
                if behind then
                    local ids = {pl.UserId}
                    for _, op in ipairs(Players:GetPlayers()) do
                        if op ~= pl then
                            local orr = op.Character and op.Character:FindFirstChild("HumanoidRootPart")
                            if orr and (orr.Position - behind).Magnitude < 18 then ids[#ids+1] = op.UserId end
                        end
                    end
                    if #ids > 1 then
                        table.sort(ids)
                        local idx = table.find(ids, pl.UserId) or 1
                        local a = (idx - 1) * 2 * math.pi / #ids
                        local sep = math.max(S.b_sep or 8, 4)
                        behind = behind + Vector3.new(math.cos(a) * sep, 0, math.sin(a) * sep)
                    end
                    -- Jogo com ponto gravado: nunca passa do raio maximo (15), nem com a separacao entre contas
                    local cj = lastBossId == "jogo" and fixedPoint("jogo")
                    if cj then
                        local o = Vector3.new(behind.X - cj.X, 0, behind.Z - cj.Z)
                        local rmax = math.clamp(S.b_jogo_pr or 15, 4, 15)
                        if o.Magnitude > rmax then o = o.Unit * rmax end
                        behind = Vector3.new(cj.X + o.X, cj.Y, cj.Z + o.Z)
                    end
                end
                local me = myPos()
                if isMam and me and (me - behind).Magnitude > 6 then
                    -- vai pro ponto fixo sempre pelo ar (nunca segue o mamute pelo chao)
                    if (me - behind).Magnitude > 400 then
                        travel(behind, function() return not boss.Parent end)
                    else
                        ensureFly(); flyTo(behind, 6, 4, function() return not boss.Parent end)
                    end
                elseif isMam and not mamVisible then
                    ensureFly(); hover()
                elseif gun and me and (me - behind).Magnitude > 80 and (me - br.Position).Magnitude < 250 then
                    -- (ate 80 studs do ponto ele vai voando E atirando no ramo de baixo; antes parava de atirar a cada
                    -- dash do boss pra "subir pro ponto de tiro", o sobe-e-desce que gastava tempo)
                    -- perto: sobe direto pro ponto de tiro (no ar nao precisa de caminho a pe)
                    status("Subindo pro ponto de tiro (" .. nm .. ")")
                    ensureFly(); flyTo(behind, 6, 4, function() return not boss.Parent end)
                elseif me and (me - behind).Magnitude > (gun and 80 or 30) then
                    status("Indo ate " .. nm)
                    travel(gun and br.Position or behind, function() return (not canTransform() and hpFrac() < LOW_HP) or not boss.Parent end)
                else
                    ensureFly()
                    local r = hrp()
                    local d = behind - r.Position
                    -- suave: anda devagar perto do ponto (sem tranco), e se o boss chegou colado, sai na hora
                    local dB = (r.Position - br.Position).Magnitude
                    if gun and dB < bossR + 4 then
                        local aw = r.Position - br.Position
                        aw = aw.Magnitude > 0.5 and aw.Unit or Vector3.new(0, 1, 0)
                        bv.Velocity = (aw + Vector3.new(0, 0.6, 0)).Unit * FLY_SPEED
                    else
                        bv.Velocity = d.Magnitude > 1 and d.Unit * math.min(FLY_SPEED, d.Magnitude * 4) or Vector3.zero
                    end
                    face(br.Position)
                    local hv = GATE.heavy("boss", boss, h, br, bossR)
                    if hv then
                    elseif gun then
                        -- bloqueando (F) o ataque do Toji: nao atira nesse meio segundo
                        if os.clock() >= (GATE.blockUntil or 0) then shootAt(br.Position, br.AssemblyLinearVelocity, br) end
                    else
                        aimCam(br.Position)
                        m1()
                    end
                    if not hv and USE_SKILLS and os.clock() - lastSkill > SKILL_EVERY then
                        -- pula skills sem energia suficiente
                        local function usable(i)
                            local cost, nm2 = slotCost(i)
                            local st = slotState(nm2)
                            return ce() >= cost and (st == nil or st == "ready")
                        end
                        for _ = 1, #SKILL_KEYS do
                            if usable(si) then break end
                            si = si % #SKILL_KEYS + 1
                        end
                        if usable(si) then
                            lastSkill = os.clock()
                            if si == 2 then status("Segurando skill 2 (" .. tostring(S.b_hold2 or 1.5) .. "s)") end
                            key(SKILL_KEYS[si], (si == 2) and (S.b_hold2 or 1.5) or SKILL_HOLD)
                        end
                        si = si % #SKILL_KEYS + 1
                    end
                    local dCost, dName = slotCost(5)
                    local dSt = slotState(dName)
                    if not hv and USE_DOMAIN and os.clock() - lastDomain > DOMAIN_EVERY and ce() >= dCost and (dSt == nil or dSt == "ready") then
                        lastDomain = os.clock()
                        key(DOMAIN_KEY, SKILL_HOLD)
                    end
                    local r2 = hrp()
                    local rel = r2 and string.format(" | dist %d, boss %+d em Y", math.floor((r2.Position - br.Position).Magnitude), math.floor(br.Position.Y - r2.Position.Y)) or ""
                    if GATE.tojiM then rel = rel .. " | metodo " .. GATE.tojiM end
                    status(string.format("%s: %d%% | vida %d%% | energia %d%%%s%s", nm, math.floor(h.Health / math.max(h.MaxHealth, 1) * 100),
                        math.floor(hpFrac() * 100), math.floor(ceFrac() * 100), canTransform() and " | Sukuna pronto" or "", rel))
                end
            end
            task.wait(0.1)
        end
        GATE.fightNoclip = false
        hover()
        if not running then return end
        if bossDead() then
            GATE.lootUntil = os.clock() + 60
            local left = math.floor(h.Health / math.max(h.MaxHealth, 1) * 100)
            local bag0 = GATE.bank and GATE.bank.bag() or {}
            if W.sure then
                GATE.fightEnd = "kill"
                skipBoss[boss] = os.clock() + 120   -- nao volta a atirar no corpo
                -- boss de desafio morto: so volta quando renascer (vai pro proximo / mamute)
                if lastBossId and lastBossId ~= "mammoth" and lastBossId ~= "mission" then
                    bossCD[lastBossId] = os.clock() + (S.b_respawn or 5) * 60
                end
                status(nm .. " derrotado! Procurando o drop...")
            else
                status(nm .. ": a luta acabou sem confirmar a morte (" .. left .. "%) - procurando o drop")
            end
            local deathPos = lastBossPos or br.Position
            lastBossPos = nil
            task.wait(1.5)
            -- morreu dentro do dominio: o drop fica na arena de fora
            if GATE.inDomain(myPos()) or GATE.inDomain(deathPos) then
                local tw = os.clock()
                while alive and running and GATE.inDomain(myPos()) and os.clock() - tw < 15 do hover() task.wait(0.3) end
                if GATE.inDomain(deathPos) then deathPos = W.home or myPos() or deathPos end
            end
            local isMamDeath = (lastBossId == "mammoth")
            if isMamDeath then
                -- o mamute pode morrer debaixo da terra: usa o centro da area pra procurar o drop
                local best, bd
                for _, mp in ipairs(MAMMOTH_PLACES) do
                    local d = (mp.stand - deathPos).Magnitude
                    if not bd or d < bd then best, bd = mp, d end
                end
                local g = groundAt(deathPos)
                if g and g.Y > deathPos.Y + 3 and best then deathPos = best.stand end
                status("Mamute exorcizado! Procurando o drop...")
            end
            local got = collectDrops(deathPos, promptsBefore, isMamDeath) or 0
            if got == 0 and running and S.b_loot ~= false and wasInFight then
                status(nm .. ": drop ainda nao apareceu - procurando mais longe")
                GATE.dropWide = true
                local okD, g2 = pcall(collectDrops, deathPos, promptsBefore, isMamDeath)
                GATE.dropWide = false
                got = okD and g2 or 0
            end
            -- o drop esta ali e nao deu pra pegar: tenta de novo antes de ir embora
            if got == 0 and GATE.lootSeen then GATE.pend = {id = lastBossId, nm = nm, pos = deathPos, before = promptsBefore, t = os.clock(), n = 1} end
            if not W.sure then
                if got > 0 then
                    GATE.fightEnd = "kill"
                    skipBoss[boss] = os.clock() + 120
                    if lastBossId and lastBossId ~= "mission" then bossCD[lastBossId] = os.clock() + (S.b_respawn or 5) * 60 end
                else
                    skipBoss[boss] = nil   -- continua valendo: se ele estiver vivo, luta de novo
                    if lastBossId then bossCD[lastBossId] = os.clock() + 20 end
                end
            end
            if got > 0 then task.wait(1) end   -- a mochila atualiza
            if API.history then
                API.history(string.format("%s: %s em %d s, drops coletados: %d%s", nm, GATE.fightEnd == "kill" and "derrotado" or "luta acabou com ele em " .. left .. "%",
                    math.floor(os.clock() - t0), got, GATE.bank and GATE.bank.gain(bag0) or ""))
            end
            GATE.lootUntil = 0
            if inHanamiRoom() then exitHanamiRoom() elseif #doorTrail > 0 then exitDoors() end
        end
    end

    ---------------- TOJI: VARIOS METODOS + TESTE AUTOMATICO ----------------
    -- O ataque do Toji roda no SERVIDOR (nao esta nos arquivos do cliente: ele nem esta em Titan.ChallengeBosses).
    -- Entao: (1) cada dano que voce toma na luta dele e gravado em toji_ataques_<conta>.txt com distancia, altura,
    -- velocidade dele e as animacoes que ele estava tocando -> mostra QUAL ataque bate de longe e a que distancia;
    -- (2) 4 metodos de luta; no modo Auto ele testa cada um e passa a usar o que matou mais rapido tomando menos dano.
    GATE.TOJI_METHODS = {"chao", "longe", "lateral", "alto", "bloqueio"}
    GATE.TOJI_NAMES = {chao = "No chao com tiro livre", longe = "Bem longe (alcance da arma)", lateral = "Andando de lado sem parar",
        alto = "Circulando no alto (antigo)", bloqueio = "No chao + bloqueio (F) no ataque dele"}
    -- ATAQUE DO TOJI (medido em toji_ataques_Px_demonvx.txt, 22/12 01:53-01:55): ele acerta 33-52 de dano por golpe a
    -- 37-51 studs, ~1 golpe/s, em rajadas. Animacoes que so aparecem nos golpes grandes (nunca nos de 1 de dano, que sao
    -- da fome): 99091954901506 (esta em WeaponStats.HitAt = golpe sai 0,32 s depois), 109926577898680, 107478671298702,
    -- 105672449793024. O hub continua aprendendo: id que aparece em 2+ golpes grandes e nunca nos pequenos vira ataque.
    GATE.TOJI_ATK_SEED = {["99091954901506"] = true, ["109926577898680"] = true, ["107478671298702"] = true, ["105672449793024"] = true}
    function GATE.isTojiAtk(id)
        if not id then return false end
        local k = (S.toji_atk or {})[id]
        if k and (k.i or 0) > 0 then return false end
        return GATE.TOJI_ATK_SEED[id] or (k and (k.a or 0) >= 2) or false
    end
    function GATE.hitAt(id)
        local ok, v = pcall(function() return require(game:GetService("ReplicatedStorage").Titan.WeaponStats).K.HitAt[id] end)
        return (ok and type(v) == "number") and v or 0.33
    end
    -- segura F (Keybinds.Block = KeyCode.F) ate o golpe passar. Nao se sabe se o bloqueio segura o tiro dele: o metodo
    -- "bloqueio" entra no teste automatico e a nota mostra se compensa.
    function GATE.blockFor(sec)
        local untilT = os.clock() + sec
        if (GATE.blockUntil or 0) > os.clock() then GATE.blockUntil = math.max(GATE.blockUntil, untilT) return end
        GATE.blockUntil = untilT
        task.spawn(function()
            pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.F, false, game) end)
            while os.clock() < (GATE.blockUntil or 0) do task.wait(0.05) end
            pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.F, false, game) end)
        end)
    end
    function GATE.wRange() return API.gunRange() end
    function GATE.tojiScore(st)
        -- % de vida do Toji tirada por minuto, menos metade da % da SUA vida perdida por minuto, menos 40 por morte/luta
        if not st or (st.t or 0) < 20 then return nil end
        local mins = st.t / 60
        return (st.done or 0) / mins - 0.5 * (st.lost or 0) / mins - 40 * (st.deaths or 0) / math.max(st.n or 1, 1)
    end
    function GATE.tojiPick()
        local fixed = S.b_toji_method
        if fixed and fixed ~= "auto" and GATE.TOJI_NAMES[fixed] then return fixed end
        S.toji_stats = S.toji_stats or {}
        -- testa cada metodo ate ter 2 lutas (ou 3 min) de dado; depois usa o de melhor nota
        for _, m in ipairs(GATE.TOJI_METHODS) do
            local st = S.toji_stats[m]
            if not st or ((st.n or 0) < 2 and (st.t or 0) < 180) then return m end
        end
        local best, bs
        for _, m in ipairs(GATE.TOJI_METHODS) do
            local sc = GATE.tojiScore(S.toji_stats[m])
            if sc and (not bs or sc > bs) then best, bs = m, sc end
        end
        return best or "chao"
    end
    function GATE.tojiReport()
        local out = {}
        for _, m in ipairs(GATE.TOJI_METHODS) do
            local st = (S.toji_stats or {})[m]
            local sc = GATE.tojiScore(st)
            out[#out+1] = string.format("%s: %d lutas, %d mortes, %d%% do Toji em %ds, perdeu %d%% de vida%s", GATE.TOJI_NAMES[m],
                st and st.n or 0, st and st.deaths or 0, math.floor(st and st.done or 0), math.floor(st and st.t or 0),
                math.floor(st and st.lost or 0), sc and string.format(" | nota %.1f", sc) or " | sem dado")
        end
        return out
    end
    GATE.fightInner = fight
    -- POSSE DE REDE (todos os bosses): a IA roda no servidor, mas a FISICA do boss pode ficar com o cliente do
    -- jogador mais perto. Medido 22/12 10:27 no Toji: isnetworkowner alterna true/false entre JosseirGAG2 e
    -- Px_demonvx na mesma luta. Quando e sua, prende o boss parado. Pulo grande (>300, dominio/teleporte do
    -- servidor) e aceito: so prende de novo no lugar novo.
    function GATE.pinBoss(boss, nm)
        if S.b_pin == false or S.b_toji_freeze == false then return nil end
        if type(isnetworkowner) ~= "function" then
            status(nm .. ": executor sem isnetworkowner - nao da pra prender o boss")
            return nil
        end
        local frzPos, lastOwn, logged = nil, nil, false
        if GATE.pinC then GATE.pinC:Disconnect() end   -- sobrou de uma etapa cancelada
        GATE.pinC = RunS.Heartbeat:Connect(function()
            local br = boss.Parent and boss:FindFirstChild("HumanoidRootPart")
            if not br then return end
            if not running or os.clock() < (GATE.pinOff or 0) then frzPos = nil return end
            local okO, own = pcall(isnetworkowner, br)
            own = okO and own == true
            if own ~= lastOwn then
                lastOwn = own
                if own and not logged then
                    logged = true
                    status(nm .. ": posse de rede = SUA - prendendo ele parado")
                    if API.history then API.history(nm .. ": posse de rede = SUA (boss preso)") end
                end
            end
            if own then
                if frzPos and (br.Position - frzPos).Magnitude > 300 then frzPos = nil end
                frzPos = frzPos or br.Position
                br.AssemblyLinearVelocity = Vector3.zero
                br.AssemblyAngularVelocity = Vector3.zero
                br.CFrame = CFrame.new(frzPos) * (br.CFrame - br.CFrame.Position)
            elseif frzPos and (br.Position - frzPos).Magnitude > 300 then
                frzPos = nil
            end
        end)
        return GATE.pinC
    end
    fight = function(boss)
        if bossId(boss) ~= "toji" or not isGun() then
            local pin = GATE.pinBoss(boss, tostring(boss.Name))
            local okP, errP = pcall(GATE.fightInner, boss)
            if pin then pin:Disconnect() end
            if not okP then error(errP, 0) end
            return errP
        end
        local bh = boss:FindFirstChildOfClass("Humanoid")
        local myH = hum()
        if not (bh and myH) then return GATE.fightInner(boss) end
        local run = GATE.tojiRun
        if not run or run.boss ~= boss then
            run = {boss = boss, m = GATE.tojiPick(), t = 0, done = 0, lost = 0, bossHp0 = bh.Health / math.max(bh.MaxHealth, 1)}
            GATE.tojiRun = run
        end
        GATE.tojiM = run.m
        local auto = (S.b_toji_method or "auto") == "auto"
        status("Toji: metodo " .. GATE.TOJI_NAMES[run.m] .. (auto and " (teste automatico)" or ""))
        local t0, last = os.clock(), myH.Health
        local logF = "GameDump_" .. game.PlaceId .. "/toji_ataques_" .. pl.Name .. ".txt"
        GATE.tojiLog = GATE.tojiLog or {}
        local an0 = bh:FindFirstChildOfClass("Animator")
        local conA = (run.m == "bloqueio" and an0) and an0.AnimationPlayed:Connect(function(tr)
            local aid = tostring(tr.Animation and tr.Animation.AnimationId or ""):match("%d+$")
            if GATE.isTojiAtk(aid) then GATE.blockFor(GATE.hitAt(aid) + 0.45) end
        end) or nil
        local con = myH.HealthChanged:Connect(function(v)
            local drop = last - v
            last = v
            if drop <= 0.5 then return end
            run.lost = run.lost + drop / math.max(myH.MaxHealth, 1) * 100
            pcall(function()
                local br, me = boss:FindFirstChild("HumanoidRootPart"), myPos()
                local anims = {}
                local an = bh:FindFirstChildOfClass("Animator")
                S.toji_atk = S.toji_atk or {}
                for _, tr in ipairs(an and an:GetPlayingAnimationTracks() or {}) do
                    local aid = tostring(tr.Animation and tr.Animation.AnimationId or "?"):match("%d+$") or "?"
                    anims[#anims+1] = tr.Name .. "(" .. aid .. ")"
                    -- aprende: golpe grande (>5) conta como ataque; dano pequeno (fome, 1) marca como "nao e ataque"
                    if aid ~= "?" and tr.Name ~= "Idle" then
                        local k = S.toji_atk[aid] or {a = 0, i = 0}
                        if drop > 5 then k.a = k.a + 1 elseif drop <= 1.5 then k.i = k.i + 1 end
                        S.toji_atk[aid] = k
                    end
                end
                local held = {}
                for _, c in ipairs(boss:GetChildren()) do
                    if c:IsA("Tool") or c:IsA("Model") then held[#held+1] = c.Name end
                end
                GATE.tojiLog[#GATE.tojiLog+1] = string.format("%s metodo=%s dano=%.1f dist=%s dY=%s velToji=%s anim=%s segurando=%s maldicoes=%s",
                    os.date("%H:%M:%S"), run.m, drop,
                    (br and me) and string.format("%.0f", (br.Position - me).Magnitude) or "?",
                    (br and me) and string.format("%+.0f", br.Position.Y - me.Y) or "?",
                    br and string.format("%.0f", br.AssemblyLinearVelocity.Magnitude) or "?",
                    table.concat(anims, ","), table.concat(held, ","), GATE.curseList(400))
                if #GATE.tojiLog > 400 then table.remove(GATE.tojiLog, 1) end
                if writefile then writefile(logF, table.concat(GATE.tojiLog, "\n")) end
            end)
        end)
        -- POSSE DE REDE: a IA do Toji roda no servidor, mas a FISICA dele pode ficar com o cliente do jogador perto
        -- (padrao do Roblox pra NPC solto). Se isnetworkowner(raiz do Toji) der true, este cliente manda na posicao
        -- dele: prende parado onde estava. Se der false (servidor), nao tem efeito nenhum - so registra no historico.
        local frz = GATE.pinBoss(boss, "Toji")
        local okF, err = pcall(GATE.fightInner, boss)
        if frz then frz:Disconnect() end
        con:Disconnect()
        if conA then conA:Disconnect() end
        GATE.blockUntil = 0
        GATE.tojiM = nil
        run.t = run.t + (os.clock() - t0)
        local nowHp = (bh.Parent and bh.Health or 0) / math.max(bh.MaxHealth, 1)
        local killed = GATE.fightEnd == "kill" or bh.Health <= 0
        local h2 = hum()
        local died = not h2 or h2.Health <= 0
        if killed or died then
            run.done = math.max(0, (run.bossHp0 - (killed and 0 or nowHp)) * 100)
            S.toji_stats = S.toji_stats or {}
            local st = S.toji_stats[run.m] or {n = 0, t = 0, done = 0, lost = 0, deaths = 0}
            st.n, st.t, st.done, st.lost = st.n + 1, st.t + run.t, st.done + run.done, st.lost + run.lost
            if died then st.deaths = st.deaths + 1 end
            S.toji_stats[run.m] = st
            GATE.tojiRun = nil
            if API.save then pcall(API.save) end
            local sc = GATE.tojiScore(st)
            status(string.format("Toji (%s): %s em %ds, perdeu %d%% de vida%s", GATE.TOJI_NAMES[run.m], killed and "morto" or "voce morreu",
                math.floor(run.t), math.floor(run.lost), sc and string.format(" | nota do metodo %.1f", sc) or ""))
        end
        if not okF then error(err, 0) end
    end

    ---------------- CICLO ----------------
    ---------------- MAPA DE BOSSES (funciona de qualquer lugar) ----------------
    local Http = game:GetService("HttpService")
    local SPOT_FILE = "KageHub_bosses.json"
    local KNOWN = {   -- pontos de desafio achados no mapa em 22/12/2026; o arquivo e o que o hub vir no jogo vencem
        hanami = Vector3.new(-2856, 27, 516),
        jogo = Vector3.new(904, 63.5, -2976),
        maki = Vector3.new(-1560, 26.7, -206),
        meimei = Vector3.new(1236, 40.4, -2886),
        naoya = Vector3.new(1582, 87.1, -622),
        toji = Vector3.new(-585.5, 4.2, -119.3),
        yuta = Vector3.new(152, 4.8, 2342),
        yutastone = Vector3.new(164.3, 0.8, 2343.1),
    }
    pcall(function()
        if isfile and isfile(SPOT_FILE) then
            for k, v in pairs(Http:JSONDecode(readfile(SPOT_FILE))) do KNOWN[k] = Vector3.new(v[1], v[2], v[3]) end
        end
    end)
    -- traz o que a outra conta gravou; o que esta conta acabou de achar vence
    local knownNew = {}
    local function pullKnown()
        pcall(function()
            if not (isfile and isfile(SPOT_FILE)) then return end
            for k, v in pairs(Http:JSONDecode(readfile(SPOT_FILE))) do
                if not knownNew[k] then KNOWN[k] = Vector3.new(v[1], v[2], v[3]) end
            end
        end)
    end
    task.spawn(function() while alive do task.wait(20) pullKnown() end end)
    local function saveKnown()
        pullKnown()
        knownNew = {}
        pcall(function()
            local t = {}
            for k, v in pairs(KNOWN) do t[k] = {v.X, v.Y, v.Z} end
            if writefile then writefile(SPOT_FILE, Http:JSONEncode(t)) end
        end)
    end
    -- aprende pontos pelos prompts "Challenge / <Nome do boss>" (ex: Challenge / Toji Fushiguro)
    local lastPromptScan = 0
    local function learnFromPrompts(force)
        if not force and os.clock() - lastPromptScan < 5 then return false end
        lastPromptScan = os.clock()
        local new, found = false, {}
        for _, o in ipairs(workspace:GetDescendants()) do
            if o:IsA("ProximityPrompt") then
                local act = (o.ActionText or ""):lower()
                if act:find("challenge", 1, true) or act:find("desafi", 1, true) or act:find("enfrentar", 1, true) then
                    local who = (o.ObjectText or ""):lower()
                    local par = o.Parent
                    local p = par and (par:IsA("BasePart") and par.Position or par:IsA("Attachment") and par.WorldPosition)
                    if not p and par then
                        local bp = par:FindFirstAncestorWhichIsA("BasePart") or (par:IsA("Model") and par.PrimaryPart)
                        if bp then p = bp.Position end
                        if not p and par:IsA("Model") then pcall(function() p = par:GetPivot().Position end) end
                    end
                    if p then
                        for _, b in ipairs(BOSS_LIST) do
                            for _, w in ipairs(b.words) do
                                if who:find(w, 1, true) then
                                    found[#found+1] = b.label
                                    if not KNOWN[b.id] or (KNOWN[b.id] - p).Magnitude > 5 then KNOWN[b.id] = p; knownNew[b.id] = true new = true end
                                    break
                                end
                            end
                        end
                    end
                end
            end
        end
        if new then saveKnown() end
        return new, found
    end
    local function learnSpots()
        local new = false
        for _, sp in ipairs(challengeSpots()) do
            local id = sp.name:lower():gsub("%s", "")
            if not KNOWN[id] or (KNOWN[id] - sp.pos).Magnitude > 5 then KNOWN[id] = sp.pos; knownNew[id] = true new = true end
        end
        if new then saveKnown() end
        learnFromPrompts(false)
    end
    local function regionCenters()
        local out = {}
        local Titan = game:GetService("ReplicatedStorage"):FindFirstChild("Titan")
        local mod = Titan and Titan:FindFirstChild("Regions", true)
        local ok, data = pcall(require, mod)
        if not (ok and type(data) == "table" and type(data.byName) == "table") then return out end
        for _, R in pairs(data.byName) do
            local x, z
            if type(R.Box) == "table" and #R.Box >= 4 then
                x, z = (R.Box[1] + R.Box[2]) / 2, (R.Box[3] + R.Box[4]) / 2
            elseif type(R.Poly) == "table" and #R.Poly > 0 then
                local sx, sz, n = 0, 0, 0
                for _, p in ipairs(R.Poly) do
                    local px = typeof(p) == "Vector2" and p.X or p[1]
                    local pz = typeof(p) == "Vector2" and p.Y or p[2]
                    if px and pz then sx, sz, n = sx + px, sz + pz, n + 1 end
                end
                if n > 0 then x, z = sx / n, sz / n end
            end
            local y = 50
            if type(R.Y) == "table" and R.Y[1] and R.Y[2] then y = (R.Y[1] + R.Y[2]) / 2 end
            if x and z then out[#out+1] = Vector3.new(x, y, z) end
        end
        return out
    end
    local scanned = false
    local function scanMap(force)
        if scanned and not force then return end
        scanned = true
        learnSpots()
        local centers = regionCenters()
        if #centers == 0 then status("Nao consegui ler o mapa de regioes") return end
        for i, c in ipairs(centers) do
            if not alive then return end
            status(string.format("Procurando bosses no mapa... %d/%d (achados: %d)", i, #centers, (function() local n = 0 for _ in pairs(KNOWN) do n = n + 1 end return n end)()))
            GATE.stream(c, 2)
            learnSpots()
            task.wait(0.05)
        end
        local n = 0
        for _ in pairs(KNOWN) do n = n + 1 end
        status("Busca no mapa terminou: " .. n .. " ponto(s) de boss")
    end
    -- desafios que o proprio jogo marca como desligados (Titan.ChallengeBosses.List[i].On == false).
    -- Lido do jogo a cada consulta, entao se o dev ligar de novo o script volta a ir.
    -- Hanami fica de fora do filtro: ele e alcancado pela sala com portao de nevoa, nao pelo ChallengeGrounds.
    local function challengeOff(bid)
        -- Hanami e Jogo tem On = false no Titan.ChallengeBosses (medido no dump) porque nao sao desafio de
        -- prompt: ficam atras do portao de nevoa. Nao contam como "desligados".
        if bid == "hanami" or bid == "jogo" then return false end
        local okM, CB = pcall(function() return require(game:GetService("ReplicatedStorage").Titan.ChallengeBosses) end)
        if not (okM and type(CB) == "table" and type(CB.List) == "table") then return false end
        for _, e in ipairs(CB.List) do
            if type(e) == "table" and e.Id == bid then return e.On == false end
        end
        return false
    end
    -- espera de um boss (bossCD) cai quando outra conta comeca uma luta NOVA com ele: a marca dela tem que ter
    -- ficado desligada durante a espera (depois da morte ela ainda fica ligada uns segundos)
    GATE.cdFree = {}
    function GATE.allyCD()
        for bid, t in pairs(bossCD) do
            if t > os.clock() then
                if not GATE.ally(bid) then GATE.cdFree[bid] = t
                elseif GATE.cdFree[bid] == t then bossCD[bid] = nil end
            end
        end
    end
    -- BOSS JA EM LUTA COM OUTRA CONTA: vai direto pra arena, porque no ponto de desafio ele nem carrega
    -- (22/12 21:32 a 21:36: Naoya na arena, 475 studs do ponto de inicio). false = ninguem lutando, segue pro desafio
    function GATE.joinAlly(s)
        local bid = s.boss
        if s.gate or not bid then return false end   -- sala com portao (Jogo/Hanami): o caminho e o portao mesmo
        local op, opos = GATE.ally(bid)
        if not op then return false end
        local f = (S.fixed or {})[bid]
        local base = f and f[1] and Vector3.new(f[1], f[2], f[3]) or s.pos
        local function arena()
            local _, p = GATE.ally(bid)
            return p and not GATE.inDomain(p) and p or base
        end
        local function stop() return findBoss() ~= nil or GATE.ally(bid) == nil end
        for m in pairs(skipBoss) do if bossId(m) == bid then skipBoss[m] = nil end end
        status(s.name .. " ja esta em luta com " .. op.Name .. " - indo pra arena entrar junto")
        local t0, asked = nil, 0
        while alive and running and hpFrac() > 0 and not needEscape() do
            if findBoss() then return true end
            if not GATE.ally(bid) then
                status("A outra conta terminou a luta com " .. s.name .. " - indo pro ponto de desafio")
                return false
            end
            local me, a = myPos(), arena()
            if not me or GATE.inDomain(me) then return true end   -- o dominio te levou: a luta assume
            if (me - a).Magnitude > 120 then
                travel(a + Vector3.new(0, 3, 0), stop)
            end
            t0 = t0 or os.clock()
            if stop() then continue end
            if os.clock() - t0 > 45 then
                bossCD[bid] = os.clock() + 30
                status(s.name .. " nao apareceu na arena em 45 s - tentando de novo depois")
                return true
            end
            status(string.format("Na arena de %s - esperando ele aparecer (%d s)", s.name, math.floor((os.clock() - t0) / 5) * 5))
            if os.clock() - asked > 6 then asked = os.clock() task.spawn(GATE.stream, a, 1) end
            ensureFly() hover()
            task.wait(0.3)
        end
        return true
    end
    -- lista de destinos: bosses escolhidos com posicao conhecida
    local function targets()
        local out = {}
        local sel = S.bosses or {}
        GATE.allyCD()
        for id, p in pairs(KNOWN) do
            if not id:find("wait") then
                -- descobre de qual boss e esse ponto (precisa bater com um boss MARCADO)
                local bid
                for _, b in ipairs(BOSS_LIST) do
                    if id == b.id then bid = b.id break end
                    for _, w in ipairs(b.words) do
                        if id:find((w:gsub("%s", "")), 1, true) then bid = b.id break end
                    end
                    if bid then break end
                end
                if bid and sel[bid] ~= false and not (bossCD[bid] and bossCD[bid] > os.clock()) and not challengeOff(bid) then
                    if bid == "hanami" then
                        -- nao tenta andar ate o Hanami por fora (parede): vai pro portao de nevoa
                        local gp, gs = GATE.fixed("hanami")
                        out[#out+1] = {name = id, pos = gs or hanamiOutside(), boss = bid, gate = gp or HANAMI_GATE}
                    else
                        -- boss dentro de caverna/sala com portao de nevoa (ex.: Jogo): vai pra frente do portao,
                        -- nunca reto pro boss (parede). Portao vem da sala carregada ou dos gravados (S.gates).
                        local gp, gs = GATE.fixed(bid)
                        if gp then
                            out[#out+1] = {name = id, pos = gs or GATE.outside(gp, p), boss = bid, gate = gp}
                        else
                            out[#out+1] = {name = id, pos = p, boss = bid}
                        end
                    end
                end
            end
        end
        -- Hanami mesmo sem ponto salvo: o portao de nevoa e conhecido
        local hasH = false
        for _, t in ipairs(out) do if t.boss == "hanami" then hasH = true end end
        if not hasH and sel.hanami ~= false and not (bossCD.hanami and bossCD.hanami > os.clock()) then
            local gp, gs = GATE.fixed("hanami")
            out[#out+1] = {name = "hanami", pos = gs or hanamiOutside(), boss = "hanami", gate = gp or HANAMI_GATE}
        end
        -- bosses que so nascem DEPOIS do portao (Jogo): o portao gravado por voce e o destino
        local hasJ = false
        for _, t in ipairs(out) do if t.boss == "jogo" then hasJ = true end end
        local jg, js = GATE.fixed("jogo")
        if jg and not hasJ and sel.jogo ~= false and not (bossCD.jogo and bossCD.jogo > os.clock()) and not challengeOff("jogo") then
            out[#out+1] = {name = "jogo", pos = js or jg, boss = "jogo", gate = jg}
        end
        table.sort(out, function(a, b) return a.name < b.name end)
        return out
    end
    -- ordem de ataque: PRIORIDADE que voce escolheu (Bosses > Prioridade, 1 = primeiro) e, empatou, o mais perto
    function GATE.order(list)
        local me = myPos()
        local pr = S.b_prio or {}
        table.sort(list, function(a, b)
            local pa, pb = pr[a.boss or a.name] or 5, pr[b.boss or b.name] or 5
            if pa ~= pb then return pa < pb end
            if me then return (a.pos - me).Magnitude < (b.pos - me).Magnitude end
            return a.name < b.name
        end)
        return list
    end

    ---------------- DEFESA ENQUANTO ESPERA ----------------
    -- maldicoes comuns (Faction = "Curse") que chegam perto: nao sao boss nem mamute
    function nearbyCurse(rad)
        local ents = entities(); local me = myPos()
        if not (ents and me) then return nil end
        local best, bd
        for _, m in ipairs(ents:GetChildren()) do
            if m:IsA("Model") and m:GetAttribute("Faction") == "Curse" and not bossId(m) then
                local h = m:FindFirstChildOfClass("Humanoid")
                local r = m:FindFirstChild("HumanoidRootPart")
                if h and r and h.Health > 0 then
                    local d = (r.Position - me).Magnitude
                    if d < rad and (not bd or d < bd) then best, bd = m, d end
                end
            end
        end
        return best
    end
    function defendAgainst(mob)
        local h = mob:FindFirstChildOfClass("Humanoid")
        local r = mob:FindFirstChild("HumanoidRootPart")
        if not (h and r) then return end
        local nm = nameOf(mob)
        local t0 = os.clock()
        local me0 = myPos()
        local side = me0 and Vector3.new(me0.X - r.Position.X, 0, me0.Z - r.Position.Z) or Vector3.new(1, 0, 0)
        side = side.Magnitude > 0.5 and side.Unit or Vector3.new(1, 0, 0)
        while alive and running and mob.Parent and h.Health > 0 and os.clock() - t0 < 45 do
            if findBoss() then return end            -- o mamute nasceu: prioridade dele
            if needEscape() then escapeAndHeal() end
            -- sobe acima e um pouco ao lado dela e atira
            local spot = r.Position + side * 14 + Vector3.new(0, 14, 0)
            ensureFly()
            local me = myPos()
            if me and (me - spot).Magnitude > 4 then
                local d = spot - me
                bv.Velocity = d.Unit * math.min(FLY_SPEED, d.Magnitude * 8)
            else
                hover()
            end
            face(r.Position)
            if GATE.heavy("defesa", mob, h, r) then
            elseif isGun() then shootAt(r.Position, r.AssemblyLinearVelocity, r) else aimCam(r.Position) m1() end
            status(string.format("Defendendo: %s %d%% (depois volta pro que estava fazendo)", nm, math.floor(h.Health / math.max(h.MaxHealth, 1) * 100)))
            task.wait(0.1)
        end
        hover()
        status(nm .. " eliminada - voltando")
        task.wait(0.5)
    end

    ---------------- RAID: SALA DE TONS (Ton Room) ----------------
    -- Dados do jogo (Titan.Raids.List.ton, dump de 2026-12-19): story, 15 ondas, boss Ogi Zen'in, nivel 40.
    -- Fluxo (descrito por voce + print): entra no circulo vermelho na propriedade Zen'in -> abre o painel
    -- "Sala de toneladas" com o botao ENTRAR -> clica -> mata as maldicoes de cada onda.
    -- NAO MEDIDO AINDA: posicao do circulo, nome/caminho do painel e do botao, como a raid termina.
    -- Por isso o circulo e procurado pelo letreiro (BillboardGui) ou pelo ponto que voce grava no hub,
    -- e o botao e procurado pelo texto ENTRAR/ENTER num painel que fale da Ton Room / Ogi.
    -- Raids suportadas (Titan.Raids.List + Titan.Regions do dump). S.r_which escolhe qual (UI > Raid).
    --   ton: Sala de Tons, story 15 ondas + boss Ogi. Regions[105] Box -12150..-11850 / 11800..12200, Y 2550..2680
    --   pit: Poco Disciplinar, open/endless (a cada 5 ondas uma mais forte). Regions[106] Box -12240..-11760 /
    --        13760..14240, Y 2550..2750. Circulo azul na propriedade Zen'in (print). Painel tem seletor de grau (Q/E).
    -- box = reserva caso o modulo Regions nao carregue. ring/air = chaves dos pontos gravados (um par por raid).
    local RAID_DEFS = {
        ton = {name = "Sala de Tons", region = "The Ton Room", box = {x1 = -12150, x2 = -11850, z1 = 11800, z2 = 12200, y1 = 2550, y2 = 2680},
            sign = {"ton room", "sala de tons", "sala de toneladas"}, panel = {"ton room", "sala de tons", "sala de toneladas", "ogi"},
            ring = "raid_ton", air = "raid_air"},
        pit = {name = "Poco Disciplinar", region = "The Disciplinary Pit", box = {x1 = -12240, x2 = -11760, z1 = 13760, z2 = 14240, y1 = 2520, y2 = 2780},
            sign = {"disciplinary pit", "poço disciplinar", "poco disciplinar"}, panel = {"disciplinary pit", "poço disciplinar", "poco disciplinar"},
            ring = "raid_pit", air = "raid_air_pit"},
    }
    local function RD() return RAID_DEFS[S.r_which] or RAID_DEFS.ton end
    local raidBoxCache = {}
    local function raidBox()
        local D = RD()
        if raidBoxCache[D.region] then return raidBoxCache[D.region] end
        local okR, data = pcall(function() return require(game:GetService("ReplicatedStorage").Titan.Regions) end)
        if okR and type(data) == "table" then
            for _, list in ipairs({data.byName or {}, data}) do
                for k, R in pairs(list) do
                    if type(R) == "table" and (R.Name == D.region or k == D.region) and type(R.Box) == "table" and #R.Box >= 4 then
                        local b = R.Box
                        local y = type(R.Y) == "table" and R.Y or {-math.huge, math.huge}
                        raidBoxCache[D.region] = {x1 = math.min(b[1], b[2]), x2 = math.max(b[1], b[2]), z1 = math.min(b[3], b[4]), z2 = math.max(b[3], b[4]),
                            y1 = math.min(y[1], y[2]) - 30, y2 = math.max(y[1], y[2]) + 30}
                        return raidBoxCache[D.region]
                    end
                end
            end
        end
        raidBoxCache[D.region] = D.box
        return D.box
    end
    ---------------- RAID EM OUTRO SERVIDOR ----------------
    -- ENTRAR leva pra outro servidor (voce confirmou). Nao medido: PlaceId desse servidor e se e reservado.
    -- Regra: servidor da raid = PlaceId diferente do principal (gravado quando o farm vai ao circulo),
    -- ou servidor reservado (PrivateServerId sem dono) logo depois de um teleporte do farm.
    local function isReserved()
        local ok, v = pcall(function() return game.PrivateServerId ~= "" and game.PrivateServerOwnerId == 0 end)
        return ok and v == true
    end
    local rsCache, rsT
    local function raidServer()
        if rsT and os.clock() - rsT < 2 then return rsCache end
        local home = S.r_home_place
        local v
        if home and tostring(game.PlaceId) ~= tostring(home) then
            v = true
        else
            v = isReserved() and S.r_home_reserved ~= true and os.time() - (tonumber(S.r_tp_t) or 0) < 3600
        end
        rsCache, rsT = v, os.clock()
        return v
    end
    -- recarrega o hub no proximo servidor (o farm religa sozinho porque S.raid_on fica salvo)
    local RELOAD_SRC = [[
local env = (getgenv and getgenv()) or _G
if env.KHUB_BOOTING then return end
env.KHUB_BOOTING = true
pcall(function()
    if not game:IsLoaded() then game.Loaded:Wait() end
    local P = game:GetService("Players")
    while not P.LocalPlayer do task.wait(0.1) end
    local on = false
    pcall(function()
        local c = game:GetService("HttpService"):JSONDecode(readfile("KageHub_config.json"))
        local r = type(c.run) == "table" and c.run[P.LocalPlayer.Name]
        if type(r) ~= "table" then r = c end
        on = r.raid_on == true
    end)
    if on and isfile("KageHub.lua") then
        task.wait(3)
        loadstring(readfile("KageHub.lua"))()
    end
end)
env.KHUB_BOOTING = nil
]]
    local function queueReload()
        if env.KHUB_QUEUED == game.JobId then return true end
        local q = queue_on_teleport or (syn and syn.queue_on_teleport) or (fluxus and fluxus.queue_on_teleport)
        if not q then return false end
        local ok = pcall(q, RELOAD_SRC)
        if ok then env.KHUB_QUEUED = game.JobId end
        return ok
    end
    local tpAt
    local function tpRecent() return tpAt ~= nil and os.clock() - tpAt < 60 end
    C(pl.OnTeleport:Connect(function(st)
        if st == Enum.TeleportState.Failed then tpAt = nil return end
        if running and mode == "raid" then
            tpAt = os.clock()
            queueReload()
            S.r_tp_t = os.time()
            if API.save then pcall(API.save) end
        end
    end))
    local function inRaid(p)
        if raidServer() then return true end
        p = p or myPos()
        if not p then return false end
        local b = raidBox()
        -- so X/Z: a sala fica longe de todo o resto do mapa, e a fuga pra cima nao pode contar como "saiu"
        -- Folga de 300: a cura sobe ate 40 studs pro lado e passava da parede (22/12 19:26, X -12249, caixa ate -12240);
        -- o farm achava que tinha saido e largava a onda. A outra arena mais perto fica a mais de 1500 studs.
        local M = 300
        return p.X >= b.x1 - M and p.X <= b.x2 + M and p.Z >= b.z1 - M and p.Z <= b.z2 + M
    end
    -- inimigos da onda: modelos vivos dentro da sala que nao sao jogadores nem civis.
    -- No servidor da raid a pasta World.Entities pode nao existir (nao medido): ai procura humanoides no workspace todo.
    local foeCache, foeT = {}, 0
    local function raidFoes()
        if os.clock() - foeT < 0.3 then
            local out = {}
            for _, m in ipairs(foeCache) do
                local h = m.Parent and m:FindFirstChildOfClass("Humanoid")
                if h and h.Health > 0 then out[#out+1] = m end
            end
            return out
        end
        local out, seen, me = {}, {}, char()
        local function consider(m)
            if seen[m] then return end
            seen[m] = true
            if m:IsA("Model") and m ~= me and not Players:GetPlayerFromCharacter(m) and m:GetAttribute("Faction") ~= "Civilian" then
                local h = m:FindFirstChildOfClass("Humanoid")
                local r = m:FindFirstChild("HumanoidRootPart")
                if h and r and h.Health > 0 and inRaid(r.Position) then out[#out+1] = m end
            end
        end
        local ents = entities()
        if ents then for _, m in ipairs(ents:GetChildren()) do consider(m) end end
        if #out == 0 and raidServer() then
            for _, d in ipairs(workspace:GetDescendants()) do
                if d:IsA("Humanoid") and d.Parent then consider(d.Parent) end
            end
        end
        foeCache, foeT = out, os.clock()
        return out
    end
    local function nearestFoe()
        local me = myPos(); if not me then return nil end
        local best, bd
        GATE.raidSkip = GATE.raidSkip or setmetatable({}, {__mode = "k"})
        for _, m in ipairs(raidFoes()) do
            local d = (m.HumanoidRootPart.Position - me).Magnitude
            if (GATE.raidSkip[m] or 0) < os.clock() and (not bd or d < bd) then best, bd = m, d end
        end
        return best
    end
    -- circulo de entrada: 1) ponto gravado por voce  2) letreiro "Ton Room" no mapa / PlayerGui
    local function textHas(t, words)
        t = tostring(t or ""):lower()
        for _, w in ipairs(words) do if t:find(w, 1, true) then return true end end
        return false
    end
    local function raidRingPos()
        local f = fixedPoint(RD().ring)
        if f then return f, "gravado" end
        local roots = {workspace}
        local pg = pl:FindFirstChild("PlayerGui")
        if pg then roots[#roots+1] = pg end
        for _, root in ipairs(roots) do
            for _, b in ipairs(root:GetDescendants()) do
                if b:IsA("BillboardGui") then
                    local hit = false
                    for _, d in ipairs(b:GetDescendants()) do
                        if (d:IsA("TextLabel") or d:IsA("TextButton")) and textHas(d.Text, RD().sign) then hit = true break end
                    end
                    if hit then
                        local a = b.Adornee or b.Parent
                        local p
                        if a and a:IsA("BasePart") then p = a.Position
                        elseif a and a:IsA("Attachment") then p = a.WorldPosition
                        elseif a and a:IsA("Model") then local okP, cf = pcall(a.GetPivot, a) if okP then p = cf.Position end end
                        if typeof(p) == "Vector3" and not inRaid(p) then
                            local g = groundAt(p) or p
                            return Vector3.new(p.X, g.Y + 3, p.Z), "letreiro"
                        end
                    end
                end
            end
        end
        return nil
    end
    -- botao ENTRAR do painel da raid (so aceita se o mesmo painel falar da Ton Room / Ogi)
    local function guiShown(o)
        while o and o:IsA("GuiObject") do
            if not o.Visible then return false end
            o = o.Parent
        end
        if o and o:IsA("LayerCollector") then return o.Enabled end
        return false
    end
    local function raidEnterButton()
        local pg = pl:FindFirstChild("PlayerGui"); if not pg then return nil end
        for _, b in ipairs(pg:GetDescendants()) do
            if b:IsA("GuiButton") and b.AbsoluteSize.X > 20 and guiShown(b) then
                local txt = b:IsA("TextButton") and b.Text or ""
                for _, d in ipairs(b:GetDescendants()) do
                    if d:IsA("TextLabel") or d:IsA("TextButton") then txt = txt .. " " .. d.Text end
                end
                txt = txt:lower()
                if (wordIn(txt, "entrar") or wordIn(txt, "enter")) and not txt:find("fechar", 1, true) and not txt:find("close", 1, true) then
                    local sg = b:FindFirstAncestorWhichIsA("LayerCollector")
                    if sg then
                        for _, d in ipairs(sg:GetDescendants()) do
                            if (d:IsA("TextLabel") or d:IsA("TextButton")) and guiShown(d) and textHas(d.Text, RD().panel) then
                                return b, sg
                            end
                        end
                    end
                end
            end
        end
        return nil
    end
    -- Aperta um botao de GUI. 1) POR DENTRO: chama as conexoes do proprio botao (getconnections), como um
    -- toque real: Down/InputBegan -> segura `hold` s -> Up/InputEnded/Click/Activated. Nao usa o mouse e nao
    -- importa se o hub esta na frente. 2) Sem getconnections (ou nenhuma conexao achada): mouse virtual
    -- segurando o mesmo tempo. Retorna "interno", "mouse" ou false.
    local function clickGuiButton(b, sg, hold, onlySelf, byMouse)
        hold = hold or 0.05
        local c = b.AbsolutePosition + b.AbsoluteSize / 2
        if getconnections and not byMouse then
            local targets = {b}
            for _, d in ipairs(b:GetDescendants()) do if d:IsA("GuiObject") then targets[#targets+1] = d end end
            local a = b.Parent
            for _ = 1, (onlySelf and 0 or 2) do
                if a and a:IsA("GuiObject") then targets[#targets+1] = a; a = a.Parent else break end
            end
            -- InputObject falso: o jogo compara UserInputType/State e as vezes escuta input.Changed pra soltar
            local changed = {}
            local fake = {UserInputType = Enum.UserInputType.MouseButton1, UserInputState = Enum.UserInputState.Begin,
                KeyCode = Enum.KeyCode.Unknown, Position = Vector3.new(c.X, c.Y, 0), Delta = Vector3.zero}
            fake.Changed = {Connect = function(_, f) changed[#changed+1] = f return {Disconnect = function() end} end}
            local function fire(sig, ...)
                local n, args = 0, table.pack(...)
                for _, o in ipairs(targets) do
                    local okS, s = pcall(function() return o[sig] end)
                    if okS and typeof(s) == "RBXScriptSignal" then
                        local okL, list = pcall(getconnections, s)
                        if okL and type(list) == "table" then
                            for _, cn in ipairs(list) do
                                local okF = pcall(function() cn:Fire(table.unpack(args, 1, args.n)) end)
                                if not okF and cn.Function then
                                    okF = pcall(cn.Function, table.unpack(args, 1, args.n))
                                end
                                if okF then n = n + 1 end
                            end
                        end
                    end
                end
                return n
            end
            local n = fire("MouseButton1Down", c.X, c.Y) + fire("InputBegan", fake)
            task.wait(hold)
            fake.UserInputState = Enum.UserInputState.End
            for _, f in ipairs(changed) do task.spawn(pcall, f, "UserInputState") end
            n = n + fire("MouseButton1Up", c.X, c.Y) + fire("InputEnded", fake)
                + fire("MouseButton1Click") + fire("Activated", fake, 1)
            if n > 0 then return "interno" end
        end
        local GuiSvc = game:GetService("GuiService")
        local yOff = (sg:IsA("ScreenGui") and sg.IgnoreGuiInset) and 0 or GuiSvc:GetGuiInset().Y
        local x, y = c.X, c.Y + yOff
        if API.clickAt then x, y = API.clickAt(x, y, false) end
        if x then
            pcall(function()
                VIM:SendMouseMoveEvent(x, y, game)
                VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
                task.wait(hold)
                VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
            end)
            return "mouse"
        end
        return false
    end
    ---------------- COFRE (AUTO STORE EQUIPMENT) ----------------
    -- Medido em 22/12/2026 (PlaceVersion 1328), no codigo do cliente (PlayerScripts.Bank/Inventory, Titan.Bank) e num deposito real:
    --   Mochila = atributos de LocalPlayer.Inventory: {id = quantidade}. Roupa vestida sai dela; a arma na mao continua contando 1.
    --   Remotes.Bank:InvokeServer("open") | ("put", id, n) | ("take", id, n) -> {Ok, Why, Moved, Bank = {id = quantidade}}
    --   Why = chave de Titan.Bank.Words (far, full, busy, worn, hand...). Cofre: K.Spaces 40, 1 espaco por unidade nas pecas de Stack 1.
    --   Bau: ProximityPrompt "BankPrompt" (Open / Storage), em Map.Setup.Banks.* e Underground.MarketRooms.*
    -- O servidor confere a distancia: "take" e "open" longe do bau voltaram Why = "far" (22/12 11:37). O hub ainda testa o "put"
    -- de longe uma vez por versao do jogo e guarda a resposta em S.bankRemote.
    -- Uma peca so conta como guardada com Ok do servidor E a quantidade dela caindo na mochila.
    local BANK = {
        KIND = {Shirt = true, Pants = true, Accessory = true, Weapon = true},
        wait = {}, fails = {}, ban = {}, taken = {}, raw = {}, loaded = setmetatable({}, {__mode = "k"}),
        lockT = 0, fullUntil = 0, tripUntil = 0, tripFails = 0, unclear = 0, stored = 0, state = "",
    }
    GATE.bank = BANK
    local Titan2 = game:GetService("ReplicatedStorage"):FindFirstChild("Titan")
    local function titanMod(n)
        local m = Titan2 and Titan2:FindFirstChild(n)
        local ok, d = pcall(require, m)
        return ok and type(d) == "table" and d or {}
    end
    BANK.Items, BANK.Game = titanMod("Items"), titanMod("Bank")
    BANK.ById = type(BANK.Items.ById) == "table" and BANK.Items.ById or {}
    BANK.Words = type(BANK.Game.Words) == "table" and BANK.Game.Words or {}
    BANK.REACH = type(BANK.Game.K) == "table" and tonumber(BANK.Game.K.Reach) or 8

    env.KAGE_BANK_SEEN = nil   -- gravador das versoes de teste: desligado

    ---- pecas
    -- peca que so cabe uma: Stack 1, de vestir ou arma, nao presa a voce (Bound) e que o cofre aceita (Bank.Never)
    function BANK.single(id, d)
        local never = type(BANK.Game.Never) == "table" and BANK.Game.Never or {}
        return type(d) == "table" and d.Stack == 1 and BANK.KIND[d.Kind] == true and not d.Bound and not never[id]
    end
    function BANK.list()
        if BANK._list then return BANK._list end
        local out = {}
        for id, d in pairs(BANK.ById) do
            if BANK.single(id, d) then out[#out+1] = {id = id, name = tostring(d.Name or id), kind = d.Kind, boss = d.Rarity == "Boss"} end
        end
        table.sort(out, function(a, b) if a.boss ~= b.boss then return a.boss end return a.name < b.name end)
        if #out > 0 then BANK._list = out end
        return out
    end
    function BANK.isWorn(id)
        local d = BANK.ById[id] or {}
        if d.Cloth then return pl:GetAttribute(d.Kind == "Shirt" and "WornShirt" or "WornPants") == d.Cloth end
        return d.Gear ~= nil and ("," .. tostring(pl:GetAttribute("WornGear")) .. ","):find("," .. d.Gear .. ",", 1, true) ~= nil
    end

    ---- configuracao: uma por conta (as contas dividem o arquivo). Padrao: todas as roupas e acessorios, sem armas.
    -- v = 2: quem tinha a selecao antiga (so boss) passa uma vez pra este padrao; depois vale o que voce marcar
    function BANK.cfg()
        if type(S.bank) ~= "table" then S.bank = {} end
        local c = S.bank[pl.Name]
        if type(c) ~= "table" then c = {on = true, go = true} S.bank[pl.Name] = c end
        if (type(c.sel) ~= "table" or c.v ~= 2) and #BANK.list() > 0 then   -- Items ainda nao leu: nao grava selecao vazia
            c.sel, c.v = {}, 2
            for _, it in ipairs(BANK.list()) do if it.kind ~= "Weapon" then c.sel[it.id] = true end end
        end
        return c
    end
    function BANK.say(s)
        BANK.state = s
        API.status("bank", s)
    end
    function BANK.log(tag, v)
        local function ser(x, d)
            if type(x) == "string" then return string.format("%q", #x > 3000 and x:sub(1, 3000) .. "..." or x) end
            if type(x) ~= "table" then return tostring(x) end
            if d > 6 then return "{...}" end
            local p = {}
            for k, y in pairs(x) do p[#p+1] = tostring(k) .. "=" .. ser(y, d + 1) if #p > 150 then break end end
            return "{" .. table.concat(p, ", ") .. "}"
        end
        if #BANK.raw >= 60 then table.remove(BANK.raw, 1) end
        BANK.raw[#BANK.raw+1] = os.date("%H:%M:%S") .. " " .. tag .. " " .. ser(v, 0):sub(1, 20000)
    end
    ---- mochila
    function BANK.count(id)
        local inv = pl:FindFirstChild("Inventory")
        return tonumber(inv and inv:GetAttribute(id)) or 0
    end
    -- retrato da mochila e o que entrou depois dele (historico do drop de cada boss)
    function BANK.bag()
        local inv = pl:FindFirstChild("Inventory")
        return inv and inv:GetAttributes() or {}
    end
    function BANK.gain(old)
        local out = {}
        for id, q in pairs(BANK.bag()) do
            local d = type(q) == "number" and q - (tonumber(old[id]) or 0) or 0
            if d > 0 then out[#out+1] = id .. " +" .. d end
        end
        table.sort(out)
        return #out > 0 and " (" .. table.concat(out, ", ") .. ")" or ""
    end
    -- quantas unidades podem sair da mochila (a arma na mao nunca sai; a roupa vestida ja nao conta aqui)
    function BANK.spare(id) return BANK.count(id) - (pl:GetAttribute("WeaponItem") == id and 1 or 0) end
    function BANK.pending()
        local out, c, inv = {}, BANK.cfg(), pl:FindFirstChild("Inventory")
        if not (c.on and c.sel and inv) then return out end
        for id in pairs(inv:GetAttributes()) do
            if c.sel[id] == true and BANK.single(id, BANK.ById[id]) and not BANK.ban[id] and os.clock() >= (BANK.wait[id] or 0)
                and BANK.spare(id) > 0 then out[#out+1] = id end
        end
        -- pecas de boss primeiro: se o cofre estiver quase cheio, o espaco fica pra elas
        table.sort(out, function(a, b)
            local x, y = BANK.ById[a].Rarity == "Boss", BANK.ById[b].Rarity == "Boss"
            if x ~= y then return x end
            return a < b
        end)
        return out
    end

    ---- baus
    function BANK.isChest(o) return o:IsA("ProximityPrompt") and (o.Name == "BankPrompt" or o:GetAttribute("BankPrompt") ~= nil) end
    function BANK.addChest(p)
        if type(S.chests) ~= "table" then S.chests = {} end
        for _, c in ipairs(S.chests) do if (Vector3.new(c[1], c[2], c[3]) - p).Magnitude < 6 then return false end end
        local function f(x) return math.floor(x * 10) / 10 end
        S.chests[#S.chests+1] = {f(p.X), f(p.Y), f(p.Z)}
        BANK.tripUntil = 0
        if API.save then API.save() end
        BANK.say(string.format("Cofre: bau gravado em %.0f, %.0f, %.0f", p.X, p.Y, p.Z))
        return true
    end
    function BANK.seePrompt(o)
        if not raidServer() and BANK.isChest(o) then
            local p = promptWorldPos(o)
            if not BANK.loaded[o] then BANK.log("bau visto", {o:GetFullName(), o.ActionText, o.ObjectText, tostring(p)}) end
            BANK.loaded[o] = true
            if p then BANK.addChest(p) end
        end
    end
    -- prompt de bau carregado mais perto de um ponto
    function BANK.promptNear(p, rad)
        local best, bd
        for o in pairs(BANK.loaded) do
            local q = o.Parent and o:IsDescendantOf(workspace) and promptWorldPos(o)
            local d = q and (q - p).Magnitude
            if d and d <= rad and (not bd or d < bd) then best, bd = o, d end
        end
        return best, best and promptWorldPos(best)
    end
    function BANK.nearest(skip)
        local me, best, bd = myPos(), nil, nil
        if not me then return nil end
        for i, c in ipairs(type(S.chests) == "table" and S.chests or {}) do
            local p = Vector3.new(c[1], c[2], c[3])
            local d = (p - me).Magnitude
            if not (skip and skip[i]) and (not bd or d < bd) then best, bd = i, d end
        end
        if best then local c = S.chests[best] return Vector3.new(c[1], c[2], c[3]), bd, best end
    end
    -- grava o bau perto de voce (ate 30 studs)
    function BANK.recordHere()
        for _, o in ipairs(workspace:GetDescendants()) do if BANK.isChest(o) then BANK.seePrompt(o) end end
        local me = myPos()
        local o, p = nil, nil
        if me then o, p = BANK.promptNear(me, 30) end
        return p, o and tostring(o.ObjectText)
    end

    ---- cofre remoto: nil = ainda nao testado nesta versao do jogo. Uma resposta por lugar (o servidor da raid e outro PlaceId)
    function BANK.remoteKey() return tostring(game.PlaceId) .. ":" .. tostring(game.PlaceVersion) end
    function BANK.remote()
        if BANK.remoteOff then return false end
        if type(S.bankRemote) ~= "table" then return nil end
        return S.bankRemote[BANK.remoteKey()]
    end
    function BANK.setRemote(ok)
        if BANK.remote() ~= ok then
            if type(S.bankRemote) ~= "table" then S.bankRemote = {} end
            S.bankRemote[BANK.remoteKey()] = ok
            if API.save then API.save() end
            if API.history then API.history("Cofre remoto: " .. (ok and "FUNCIONA de longe" or "recusado (longe demais do bau)")) end
        end
    end

    ---- guardar
    -- resposta do servidor, ou nil se nao respondeu em 5 s
    function BANK.ask(verb, id, n)
        local rem = Titan2 and Titan2:FindFirstChild("Remotes") and Titan2.Remotes:FindFirstChild("Bank")
        if not rem then return {Ok = false, Why = "shut"} end
        local r, t0 = nil, os.clock()
        task.spawn(function() r = table.pack(pcall(rem.InvokeServer, rem, verb, id, n)) end)
        while not r and os.clock() - t0 < 5 do task.wait(0.05) end
        local me = myPos()
        BANK.log(string.format("%s %s @ %s", verb, tostring(id), me and string.format("%.0f,%.0f,%.0f", me.X, me.Y, me.Z) or "?"), r and r[2] or "sem resposta em 5 s")
        if not (r and r[1] and type(r[2]) == "table") then return nil end
        if type(r[2].Bank) == "table" and (r[2].Ok or next(r[2].Bank) ~= nil) then BANK.vault = r[2].Bank end
        return r[2]
    end
    -- "ok" so com Ok do servidor e a peca fora da mochila; senao o motivo
    function BANK.deposit(id)
        while BANK.inDep do task.wait(0.05) end   -- monitor e viagem nunca pedem ao mesmo tempo
        BANK.inDep = true
        local ok, why = pcall(BANK.put, id)
        BANK.inDep = false
        return ok and why or "erro: " .. tostring(why):sub(1, 80)
    end
    function BANK.put(id)
        for try = 1, 3 do
            BANK.lockT = os.clock() + 15
            if BANK.spare(id) <= 0 then return "none" end
            local before, worn = BANK.count(id), BANK.isWorn(id)
            local r = BANK.ask("put", id, 1)
            if not r then return "sem resposta" end
            if r.Ok then
                local t0 = os.clock()
                while BANK.count(id) >= before and os.clock() - t0 < 3 do task.wait(0.05) end
                if BANK.count(id) >= before then return "nao saiu da mochila" end
                if worn and not BANK.isWorn(id) then BANK.ban[id] = "vestida" return "vestida" end   -- guardou a do corpo: nunca mais
                return "ok"
            end
            if r.Why ~= "busy" then return tostring(r.Why) end
            if try < 3 then task.wait(1) end
        end
        return "busy"
    end
    -- resultado de uma tentativa. Devolve true se guardou
    function BANK.result(id, why, how)
        local name = tostring((BANK.ById[id] or {}).Name or id)
        if why == "ok" then
            BANK.fails[id], BANK.stored = nil, BANK.stored + 1
            BANK.say("Cofre: guardado e conferido - " .. name .. " (" .. how .. ")")
            if API.history then API.history("Cofre: guardou " .. name .. " (" .. how .. ")") end
            return true
        elseif why == "none" then return false
        elseif why == "vestida" then
            BANK.say("Cofre: o jogo guardou a peca vestida (" .. name .. ") - nao guardo mais essa. Pegue de volta no cofre")
            if API.notify then API.notify("Cofre", "peca vestida foi pro cofre: " .. name) end
        elseif why == "full" then
            BANK.fullUntil = os.clock() + 600
            BANK.say("Cofre CHEIO - nova tentativa em 10 min. Tire algo do cofre")
            if API.notify then API.notify("Cofre", "Cofre cheio - tire algo dele") end
        elseif why == "shut" or why == "unsaved" then
            BANK.fullUntil = os.clock() + 600
            BANK.say("Cofre fechado neste servidor - nova tentativa em 10 min")
        elseif why == "bound" or why == "worm" or why == "uniform" or why == "head" then
            BANK.ban[id] = why
            BANK.say("Cofre: o jogo nao aceita guardar " .. name)
        elseif why == "worn" or why == "hand" or why == "down" then BANK.wait[id] = os.clock() + 20
        else
            local n = (BANK.fails[id] or 0) + 1
            BANK.fails[id] = n
            local s = math.min(30 * 2 ^ (n - 1), 900)
            BANK.wait[id] = os.clock() + s
            BANK.say(string.format("Cofre: nao guardou %s (%s) - nova tentativa em %d s", name, tostring(why), s))
        end
        return false
    end
    -- tela do cofre aberta por voce: espera fechar. O que voce TIRAR do cofre volta pra ele 10 s depois de fechar
    -- (tempo de vestir: vestida sai da mochila e nao e guardada)
    function BANK.manual()
        local _, d = BANK.nearest()
        local open = pl:GetAttribute("InMenu") == true and d ~= nil and d <= 16
        local inv = pl:FindFirstChild("Inventory")
        if open and inv then
            local now = inv:GetAttributes()
            for id, q in pairs(now) do
                if BANK.menuBag and type(q) == "number" and q > (tonumber(BANK.menuBag[id]) or 0) then BANK.taken[id] = true end
            end
            for id in pairs(BANK.taken) do BANK.wait[id] = os.clock() + 10 end
            BANK.menuBag = now
            -- em pe ao lado do bau com a tela dele aberta: aqui o servidor aceita. O hub passa a descer neste ponto
            local _, dd, i = BANK.nearest()
            local c, me, h = S.chests[i], myPos(), hum()
            if not c[4] and dd <= BANK.REACH - 1 and h and h.FloorMaterial ~= Enum.Material.Air then
                local function f(x) return math.floor(x * 10) / 10 end
                c[4], c[5], c[6] = f(me.X), f(me.Y), f(me.Z)
                if API.save then API.save() end
            end
        else BANK.menuBag, BANK.taken = nil, {} end
        return open
    end
    -- guarda sem sair do lugar: de longe, ou ao lado do bau
    function BANK.quiet()
        if BANK.tripping or BANK.manual() then return end
        if os.clock() < BANK.fullUntil or os.clock() < BANK.lockT or hpFrac() <= 0 then return end
        for _, id in ipairs(BANK.pending()) do
            local _, d = BANK.nearest()
            local near = d ~= nil and d <= BANK.REACH
            if BANK.tripping then return end   -- na ida ao bau, so a viagem guarda
            if BANK.remote() == false and not near then return end
            local why = BANK.deposit(id)
            BANK.lockT = 0
            if not near then
                if why == "ok" then BANK.setRemote(true)
                elseif why == "far" then BANK.setRemote(false) return
                elseif why == "sem resposta" or why == "nao saiu da mochila" then
                    BANK.unclear = BANK.unclear + 1
                    if BANK.unclear >= 2 and BANK.remote() ~= true then BANK.remoteOff = true end   -- so nesta sessao
                end
            elseif why == "far" then BANK.wait[id] = os.clock() + 20 return end
            BANK.result(id, why, near and "ao lado do bau" or "de longe")
            if os.clock() < BANK.fullUntil then return end
            task.wait(0.3)
        end
    end
    -- logo antes de coletar o drop: se o remoto funciona, espera ate `sec` a mochila liberar
    function BANK.flush(sec)
        local t0 = os.clock()
        while alive and running and BANK.cfg().on and BANK.remote() == true and os.clock() - t0 < sec and os.clock() > BANK.fullUntil
            and #BANK.pending() > 0 do task.wait(0.1) end
    end

    ---- caminho ate o bau
    -- Titan.Regions[56] (The Black Market, embaixo da mina velha, Y 5 a 42): bau ali dentro so com caminho gravado.
    -- O de Shimonuma (812.2, 34.9, -1914.5) fica na ferraria da vila (Regions[96]): da pra descer direto nele.
    BANK.CAVE = {x1 = 296, x2 = 533, z1 = -2560, z2 = -2410, y1 = 5, y2 = 42}
    BANK.bad = {}
    function BANK.inCave(p)
        local c = BANK.CAVE
        return p.X >= c.x1 and p.X <= c.x2 and p.Z >= c.z1 and p.Z <= c.z2 and p.Y >= c.y1 and p.Y <= c.y2
    end
    function BANK.key(c) return string.format("%d_%d_%d", math.floor(c[1] + 0.5), math.floor(c[2] + 0.5), math.floor(c[3] + 0.5)) end
    function BANK.route(c)
        local r = type(S.bankRoutes) == "table" and S.bankRoutes[BANK.key(c)]
        return type(r) == "table" and type(r.pts) == "table" and #r.pts >= 2 and r.pts or nil
    end
    -- baus que da pra tentar, em ordem: o que esta do lado, os de caminho gravado, os de fora de caverna (mais perto primeiro)
    function BANK.order()
        local me, out = myPos(), {}
        if not me then return out end
        for _, c in ipairs(type(S.chests) == "table" and S.chests or {}) do
            local p, rt = Vector3.new(c[1], c[2], c[3]), BANK.route(c)
            local d = (p - me).Magnitude
            local near = d <= 40 and math.abs(p.Y - me.Y) <= 12
            if (BANK.bad[BANK.key(c)] or 0) < 2 and (near or rt or not BANK.inCave(p)) then
                out[#out+1] = {c = c, p = p, d = d, near = near, pts = rt, rank = near and 0 or rt and 1 or 2}
            end
        end
        table.sort(out, function(a, b) if a.rank ~= b.rank then return a.rank < b.rank end return a.d < b.d end)
        return out
    end
    -- tira os pontos que estao quase na reta entre os vizinhos (Douglas-Peucker)
    function BANK.simplify(pts, eps)
        local keep = {[1] = true, [#pts] = true}
        local function cut(a, b)
            local A, B = pts[a], pts[b]
            local ab = B - A
            local L2 = ab.X ^ 2 + ab.Y ^ 2 + ab.Z ^ 2
            local worst, wi = eps, nil
            for i = a + 1, b - 1 do
                local ap = pts[i] - A
                local t = L2 > 0 and math.clamp((ap.X * ab.X + ap.Y * ab.Y + ap.Z * ab.Z) / L2, 0, 1) or 0
                local d = Vector3.new(ap.X - ab.X * t, ap.Y - ab.Y * t, ap.Z - ab.Z * t).Magnitude
                if d > worst then worst, wi = d, i end
            end
            if wi then keep[wi] = true cut(a, wi) cut(wi, b) end
        end
        if #pts > 2 then cut(1, #pts) end
        local out = {}
        for i, p in ipairs(pts) do if keep[i] then out[#out+1] = p end end
        return out
    end
    -- grava o caminho: 1o clique = ponto de inicio (fora da caverna), voce anda, 2o clique ao lado do bau = fim
    function BANK.recToggle()
        local me, _, d = myPos(), BANK.nearest()
        if not me or hpFrac() <= 0 then return "personagem ainda nao carregou" end
        if BANK.rec then return BANK.recEnd(me) end
        if d and d < 40 then return "comece mais longe, do lado de fora da caverna" end
        local rec = {me}
        BANK.rec = rec
        task.spawn(function()
            while alive and BANK.rec == rec do
                task.wait(0.1)
                if BANK.rec ~= rec then return end
                local p, last, msg = myPos(), rec[#rec], nil
                if not p or hpFrac() <= 0 then msg = "gravacao cancelada: o personagem morreu"
                elseif running then msg = "gravacao cancelada: um farm foi ligado"
                elseif (p - last).Magnitude > 60 then msg = "gravacao cancelada: teleporte no meio do caminho"
                elseif #rec > 2000 then msg = "gravacao cancelada: caminho longo demais"
                elseif (p - last).Magnitude >= 2 then rec[#rec+1] = p end
                if msg then
                    BANK.rec = nil
                    BANK.say("Cofre: " .. msg)
                    if API.notify then API.notify("Cofre", msg) end
                end
            end
        end)
        return "gravando daqui: ande ate o bau e clique de novo do lado dele"
    end
    function BANK.recEnd(me)
        local rec = BANK.rec
        if (me - rec[1]).Magnitude < 10 then BANK.rec = nil return "gravacao cancelada" end
        local o, q = BANK.promptNear(me, BANK.REACH - 0.5)
        if not o then return "ainda gravando: chegue mais perto do bau e clique de novo" end
        BANK.rec = nil
        rec[#rec+1] = me
        BANK.addChest(q)
        local _, _, i = BANK.nearest()
        local c, pts = S.chests[i], {}
        local function f(x) return math.floor(x * 10) / 10 end
        for _, v in ipairs(BANK.simplify(rec, 0.7)) do pts[#pts+1] = {f(v.X), f(v.Y), f(v.Z)} end
        if type(S.bankRoutes) ~= "table" then S.bankRoutes = {} end
        S.bankRoutes[BANK.key(c)] = {t = os.time(), pts = pts}
        c[4], c[5], c[6] = f(me.X), f(me.Y), f(me.Z)
        BANK.bad[BANK.key(c)], BANK.tripUntil, BANK.tripFails = nil, 0, 0
        if API.save then API.save() end
        BANK.say("Cofre: caminho gravado: " .. #pts .. " pontos")
        return "caminho gravado: " .. #pts .. " pontos"
    end

    ---- viagem: so quando o remoto nao serve, e so chamada entre uma atividade e outra
    function BANK.needTrip()
        local c = BANK.cfg()
        if BANK.rec or not (c.on and c.go ~= false) or os.clock() < BANK.tripUntil or os.clock() < BANK.fullUntil then return false end
        if BANK.remote() ~= false then return false end   -- de longe funciona, ou vai ser testado ja
        if hpFrac() <= 0 or pl:GetAttribute("InBossFight") or raidServer() or inRaid() then return false end
        return #BANK.pending() > 0
    end
    ---- farm de boss: antes de cada luta, so as pecas do PROXIMO boss decidem se passa no cofre
    -- dono da peca = comeco do id em Titan.Items (toji_shirt, naoya_hakama...), so nas de Rarity "Boss"
    function BANK.bossOf(id)
        return (BANK.ById[id] or {}).Rarity == "Boss" and tostring(id):match("^(%l+)_") or nil
    end
    -- pecas marcadas desse boss que estao na mochila, contando as que estao em espera por falha
    function BANK.have(boss)
        local out, c, inv = {}, BANK.cfg(), pl:FindFirstChild("Inventory")
        if not (c.on and c.go ~= false and c.sel and inv) then return out end
        for id in pairs(inv:GetAttributes()) do
            if BANK.bossOf(id) == boss and c.sel[id] == true and BANK.single(id, BANK.ById[id]) and BANK.spare(id) > 0 then out[#out+1] = id end
        end
        return out
    end
    function BANK.needFor(boss)
        if not boss or not BANK.needTrip() then return false end
        for _, id in ipairs(BANK.pending()) do if BANK.bossOf(id) == boss then return true end end
        return false
    end
    -- true = foi ao cofre (ou esta esperando sair de combate): o ciclo recomeca e confere de novo antes de lutar
    function BANK.prep(boss)
        if pl:GetAttribute("InBossFight") then return false end
        if BANK.needFor(boss) then
            BANK.skipSaid = nil
            status(string.format("Antes de %s: guardando %d peca(s) dele no cofre", boss, #BANK.have(boss)))
            BANK.trip(boss)
            return true
        end
        local left = #BANK.have(boss)
        if left > 0 and BANK.remote() == false and BANK.skipSaid ~= boss then
            BANK.skipSaid = boss
            local why = os.clock() < BANK.fullUntil and "cofre cheio ou fechado" or "nao consegui guardar"
            status(string.format("%s: %d peca(s) dele ainda na mochila (%s) - lutando assim mesmo", boss, left, why))
            if API.history then API.history("Cofre: luta com " .. boss .. " sem guardar " .. left .. " peca(s) (" .. why .. ")") end
            if API.notify then API.notify("Cofre", why) end
        elseif left == 0 then BANK.skipSaid = nil end
        return false
    end
    function BANK.search()
        if BANK.searched then return end
        BANK.searched = true
        local cs = regionCenters()
        for i, c in ipairs(cs) do
            if not (alive and running) or #(S.chests or {}) > 0 then return end
            status(string.format("Cofre: procurando o bau no mapa... %d/%d", i, #cs))
            GATE.stream(c, 2)
            task.wait(0.1)
        end
    end
    -- um trecho em linha reta, sem colisao. true, false (nao chegou no tempo) ou "abort"
    function BANK.leg(to, arrive, stop, speed)
        local me = myPos()
        if not me then return false end
        GATE.force = true
        return flyTo(to, (to - me).Magnitude / speed + 5, arrive, stop, speed)
    end
    function BANK.climb(y, stop)
        local me = myPos()
        return me ~= nil and (me.Y >= y - 6 or BANK.leg(Vector3.new(me.X, y, me.Z), 6, stop, S.b_travel or 150))
    end
    -- fica no alto, bem em cima de p
    function BANK.above(p, stop)
        local me, tsp = myPos(), S.b_travel or 150
        if not me then return false end
        if S.b_shrine ~= false and shrineTravel and (p - me).Magnitude > 450 then
            GATE.force = false   -- vai a pe ate o santuario: precisa de colisao
            pcall(shrineTravel, p)
            me = myPos()
            if not me or not running then return false end
            if stop() then return "abort" end
        end
        local hy = math.max(tonumber(S.b_cruise_y) or math.max(me.Y, p.Y) + 150, p.Y + 80, me.Y)
        local r = BANK.climb(hy, stop)
        if r ~= true then return r end
        GATE.stream(p, 1)
        return BANK.leg(Vector3.new(p.X, hy, p.Z), 4, stop, tsp)
    end
    function BANK.rays()
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {char()}
        rp.RespectCanCollide = true
        return rp
    end
    -- onde ficar: o ponto em que voce ja esteve, ou um lugar livre no chao ao lado do bau, sem parede entre ele e o bau
    function BANK.stand(p, c)
        if tonumber(c[6]) then return Vector3.new(c[4], c[5], c[6]) end
        local rp, op = BANK.rays(), OverlapParams.new()
        op.FilterType = Enum.RaycastFilterType.Exclude
        op.FilterDescendantsInstances = {char()}
        op.RespectCanCollide = true
        for _, r in ipairs({4, 5.5, 3}) do
            for i = 0, 11 do
                local a = i * math.pi / 6
                local x, z = p.X + math.cos(a) * r, p.Z + math.sin(a) * r
                local g = workspace:Raycast(Vector3.new(x, p.Y + 2, z), Vector3.new(0, -9, 0), rp)
                if g and g.Normal.Y > 0.7 then
                    local s = g.Position + Vector3.new(0, 3, 0)
                    local w = workspace:Raycast(s, p - s, rp)
                    if (s - p).Magnitude <= BANK.REACH - 1 and (not w or (w.Position - p).Magnitude < 2)
                        and #workspace:GetPartBoundsInBox(CFrame.new(s + Vector3.new(0, 0.4, 0)), Vector3.new(2, 4, 2), op) == 0 then return s end
                end
            end
        end
    end
    -- volta pelos pontos ja passados; se nem isso der, sobe reto sem colisao
    function BANK.retreat(pts, i)
        local function dead() return hpFrac() <= 0 end
        for j = i, 1, -1 do
            if BANK.leg(pts[j], j == 1 and 2.5 or 5, dead, FLY_SPEED) ~= true and BANK.leg(pts[j], 2.5, dead, 25) ~= true then
                status("Cofre: volta travada - saindo por cima")
                BANK.climb(math.max(tonumber(S.b_cruise_y) or 0, pts[1].Y + 80), dead)
                return false
            end
        end
        return true
    end
    -- chega ao alcance do bau. Devolve true / false / "abort" e a funcao que sai dali
    function BANK.reach(e, stop)
        local me0, p = myPos(), e.p
        if e.near then
            local s = BANK.stand(p, e.c)
            if not s then return false end
            local r = BANK.leg(s, 1.5, stop, 40)
            if not e.pts then return r, function() BANK.leg(me0, 2, nil, 40) end end
            return r, function()   -- ja estava no bau: sai pelo caminho gravado, ate o inicio dele
                local pts = {}
                for i, v in ipairs(e.pts) do pts[i] = Vector3.new(v[1], v[2], v[3]) end
                BANK.retreat(pts, #pts - 1)
            end
        end
        if e.pts then
            local pts = {}
            for i, v in ipairs(e.pts) do pts[i] = Vector3.new(v[1], v[2], v[3]) end
            local r = BANK.above(pts[1], stop)
            if r ~= true then return r end
            for i, q in ipairs(pts) do
                if i > 1 then status(string.format("Cofre: seguindo o caminho gravado %d/%d", i, #pts)) end
                -- velocidade de voo do hub (Bosses); se o jogo segurar, repete o trecho devagar
                r = BANK.leg(q, i == #pts and 1.5 or i == 1 and 2.5 or 5, stop, i == 1 and 150 or FLY_SPEED)
                if r == false and running and not stop() then r = BANK.leg(q, 2.5, stop, 25) end
                if r ~= true then
                    if running and hpFrac() > 0 then BANK.retreat(pts, i - 1) end
                    return r
                end
            end
            return true, function() BANK.retreat(pts, #pts - 1) end
        end
        local r = BANK.above(p, stop)
        if r ~= true then return r end
        r = BANK.leg(p + Vector3.new(0, 60, 0), 3, stop, S.b_travel or 150)
        if r ~= true then return r end
        local t0 = os.clock()
        while running and not BANK.promptNear(p, 10) and os.clock() - t0 < 8 do hover() task.wait(0.2) end
        local _, live = BANK.promptNear(p, 10)
        if not live then return false end
        task.wait(0.8)   -- o resto da casa termina de carregar
        local s = BANK.stand(live, e.c)
        if not s then return false end
        local function out()
            if BANK.climb(p.Y + 60) ~= true then return end
            -- pousa na rua: um farm a pe nao pode recomecar de dentro da casa
            local rp = BANK.rays()
            for _, d in ipairs({35, 50, 70}) do
                for i = 0, 7 do
                    local a = i * math.pi / 4
                    local q = Vector3.new(p.X + math.cos(a) * d, p.Y + 60, p.Z + math.sin(a) * d)
                    local g = workspace:Raycast(q, Vector3.new(0, -90, 0), rp)
                    if g and g.Normal.Y > 0.8 and g.Position.Y <= p.Y + 2 and g.Material ~= Enum.Material.Water then
                        if BANK.leg(q, 3, nil, 100) == true then BANK.leg(g.Position + Vector3.new(0, 4, 0), 2.5, nil, 70) end
                        return
                    end
                end
            end
        end
        r = BANK.leg(s + Vector3.new(0, 1, 0), 1.5, stop, 60)
        if r == false and running then out() end
        return r, out
    end
    function BANK.trip(boss)
        BANK.tripping = true
        local ok, err = pcall(BANK.tripInner, boss)
        BANK.tripping = false
        GATE.force = false
        BANK.lockT = 0
        stopFly()
        if not ok then
            BANK.tripUntil = os.clock() + 600
            BANK.say("ERRO na ida ao bau: " .. tostring(err):sub(1, 140))
        end
    end
    function BANK.tripInner(boss)
        local function give(s)
            BANK.tripFails = BANK.tripFails + 1
            BANK.tripUntil = os.clock() + math.min(120 * 2 ^ (BANK.tripFails - 1), 1800)
            BANK.say(s) status(s)
        end
        local function stop() return not BANK.cfg().on or needEscape() or GATE.on("InBossFight") or hpFrac() <= 0 end
        -- em combate o jogo recusa santuario: sai de perto, espera acalmar e so entao viaja
        if not GATE.calm(20) then
            BANK.calmFails = (BANK.calmFails or 0) + 1
            if BANK.calmFails >= 3 then BANK.calmFails = 0 give("Cofre: nao saiu do modo de combate - tentando depois") end
            return
        end
        BANK.calmFails = 0
        if API.save then API.save() end   -- traz os baus e caminhos que a outra conta ja gravou
        if not BANK.nearest() then BANK.search() end
        if not running then return end
        local list, done, arrived = BANK.order(), 0, false
        for n, e in ipairs(list) do
            if n > 3 then break end
            local key = BANK.key(e.c)
            local s = "Cofre: indo ate o bau (" .. #BANK.pending() .. " peca(s))"
            BANK.say(s) status(s)
            local r, leave = BANK.reach(e, stop)
            if not running then return end
            if r == "abort" or stop() then hover() return end
            local _, live = BANK.promptNear(e.p, 10)
            local me = myPos()
            local far = r ~= true or not me or (me - (live or e.p)).Magnitude > BANK.REACH
            if not far then
                hover()
                task.wait(0.4)   -- o servidor precisa ver voce ali
                arrived = true
                -- as do proximo boss primeiro; as outras marcadas aproveitam a mesma ida
                local list2 = BANK.pending()
                table.sort(list2, function(a, b)
                    local x, y = BANK.bossOf(a) == boss, BANK.bossOf(b) == boss
                    if boss and x ~= y then return x end
                    return a < b
                end)
                for _, id in ipairs(list2) do
                    for _ = 1, 5 do   -- mais de uma unidade da mesma peca
                        if not running or stop() or os.clock() < BANK.fullUntil or BANK.spare(id) <= 0 then break end
                        status("Cofre: guardando " .. tostring((BANK.ById[id] or {}).Name or id))
                        local why = BANK.deposit(id)
                        if why == "far" then far = true break end   -- o servidor nao te ve no bau: tenta outro
                        if not BANK.result(id, why, "no bau") then break end
                        done = done + 1
                        task.wait(0.3)
                    end
                    if far or not running then break end
                end
                BANK.lockT = 0
            end
            BANK.log("ida ao bau " .. key, {chegou = r, longe = far, caminho = e.pts and #e.pts or "direto", eu = tostring(me)})
            if r == true and not far and BANK.stay then
                -- nenhum farm ligado: fica no bau. A saida fica guardada pra quando voce ligar um farm
                if e.pts or not e.near or not BANK.parked then BANK.parked = {p = myPos() or e.p, leave = leave} end
            elseif r == true and leave and running and hpFrac() > 0 then
                BANK.parked = nil
                status("Cofre: saindo de perto do bau")
                leave()
            end
            if not far then BANK.bad[key] = nil break end
            BANK.bad[key] = (BANK.bad[key] or 0) + 1
        end
        if done > 0 then
            BANK.tripFails = 0
            local left = boss and #BANK.have(boss) or 0
            status("Cofre: " .. done .. " peca(s) guardada(s)" .. (left > 0 and ", " .. left .. " ainda na mochila" or "") .. (BANK.stay and " - ficando no bau" or " - voltando ao farm"))
        elseif running and not stop() and os.clock() >= BANK.fullUntil then
            give(#(S.chests or {}) == 0 and "Cofre: nenhum bau conhecido - chegue perto de um e use Cofre > Gravar bau aqui"
                or #list == 0 and "Cofre: nenhum bau com caminho - use Cofre > Gravar caminho ate o bau"
                or arrived and "Cofre: nao guardou nada nesta ida" or "Cofre: nao consegui chegar em nenhum bau")
        end
    end
    -- ficou no bau com os farms desligados e voce ligou um: sai pelo caminho gravado antes de comecar
    function BANK.isParked()
        local P, me = BANK.parked, myPos()
        if P and (not me or (me - P.p).Magnitude > 15) then BANK.parked, P = nil, nil end   -- voce ja saiu dali
        return P ~= nil
    end
    function BANK.unpark()
        if BANK.stay or hpFrac() <= 0 or not BANK.isParked() then return end
        local leave = BANK.parked.leave
        BANK.parked = nil
        if not leave then return end
        status("Cofre: saindo de perto do bau")
        leave()
        GATE.force = false
        stopFly()
    end
    -- modo "bank": o hub pausa contrato/auto farm, roda isto e devolve
    function BANK.step()
        GATE.fightNoclip = false
        if hpFrac() <= 0 then BANK.finished = true task.wait(0.5) return end
        if needEscape() then escapeAndHeal() return end
        if BANK.needTrip() then BANK.trip() return end
        BANK.finished = true
        task.wait(0.3)
    end
    function BANK.dump()
        local out = {"== COFRE " .. os.date("%d/%m %H:%M:%S") .. " conta " .. pl.Name .. " PlaceVersion " .. tostring(game.PlaceVersion) .. " =="}
        local function add(k, v) out[#out+1] = k .. ": " .. tostring(v) end
        local far = BANK.remote()
        add("remoto", far) add("remoto sem resposta", BANK.remoteOff) add("estado", BANK.state)
        for _, a in ipairs({"WornShirt", "WornPants", "WornGear", "WeaponItem"}) do local v = pl:GetAttribute(a) add(a, v) end
        local inv = pl:FindFirstChild("Inventory")
        for k, v in pairs({mochila = inv and inv:GetAttributes() or "sem Inventory", cofre = BANK.vault or "?", baus = S.chests or "?", caminhos = S.bankRoutes or "nenhum", falhas = BANK.bad,
            pendentes = BANK.pending(), recusadas = BANK.ban}) do
            local ok, js = pcall(function() return Http2:JSONEncode({v}) end)
            add(k, ok and js or "?")
        end
        for o in pairs(BANK.loaded) do pcall(function() add("prompt", o:GetFullName()) end) end
        for _, l in ipairs(BANK.raw) do out[#out+1] = l end
        return (pcall(function()
            local dir = "GameDump_" .. game.PlaceId
            if makefolder and not (isfolder and isfolder(dir)) then makefolder(dir) end
            writefile(dir .. "/cofre_" .. pl.Name .. ".txt", table.concat(out, "\n"))
            BANK.dumped = #BANK.raw > 0 and BANK.raw[#BANK.raw] or nil
        end))
    end
    do
        C(workspace.DescendantAdded:Connect(function(o)
            if o:IsA("ProximityPrompt") then task.delay(0.5, function() if alive then pcall(BANK.seePrompt, o) end end) end
        end))
        C(game:GetService("ProximityPromptService").PromptShown:Connect(function(o) pcall(BANK.seePrompt, o) end))
        task.spawn(function()
            for _, o in ipairs(workspace:GetDescendants()) do if o:IsA("ProximityPrompt") then pcall(BANK.seePrompt, o) end end
        end)
        -- monitor: so le atributos locais; o servidor so e chamado quando ha peca pra guardar
        task.spawn(function()
            while alive do
                task.wait(0.4)
                if BANK.cfg().on then
                    local ok, err = pcall(BANK.quiet)
                    if not ok then BANK.lockT = 0 BANK.say("ERRO: " .. tostring(err):sub(1, 140)) task.wait(5) end
                    if #BANK.raw > 0 and BANK.raw[#BANK.raw] ~= BANK.dumped and os.clock() - (BANK.dumpAt or -9) > 5 then BANK.dumpAt = os.clock() BANK.dump() end
                end
            end
        end)
    end

    -- prompts de bau/cache dentro da sala (o jogo da "A CACHE EVERY 5 WAVES")
    local function raidCachePrompt()
        local me = myPos(); if not me then return nil end
        for _, o in ipairs(workspace:GetDescendants()) do
            if o:IsA("ProximityPrompt") and o.Enabled then
                local t = ((o.ActionText or "") .. " " .. (o.ObjectText or "")):lower()
                local p = promptWorldPos(o)
                if p and inRaid(p) and (isDropPrompt(o) or t:find("cache", 1, true)) then return o, p end
            end
        end
    end
    local raidPressed = setmetatable({}, {__mode = "k"})
    local function raidTakeCache()
        local pp, p = raidCachePrompt()
        if not pp or (raidPressed[pp] and os.clock() - raidPressed[pp] < 8) then return false end
        raidPressed[pp] = os.clock()
        status("Pegando o cache: " .. tostring(pp.ObjectText ~= "" and pp.ObjectText or pp.ActionText))
        ensureFly(); flyTo(p + Vector3.new(0, 2, 0), 8, 4)
        pcall(function() pp.RequiresLineOfSight = false end)
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
        task.wait((pp.HoldDuration or 0) + 0.15)
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
        if fireproximityprompt then pcall(fireproximityprompt, pp) end
        task.wait(0.4)
        return true
    end
    -- luta contra um inimigo da onda (mesmas teclas e regras do farm de boss)
    local raidSk = {lastSkill = 0, si = 1, lastDomain = 0}
    local function raidSkills()
        if USE_SKILLS and os.clock() - raidSk.lastSkill > SKILL_EVERY then
            local function usable(i)
                local cost, nm2 = slotCost(i)
                local st = slotState(nm2)
                return ce() >= cost and (st == nil or st == "ready")
            end
            for _ = 1, #SKILL_KEYS do
                if usable(raidSk.si) then break end
                raidSk.si = raidSk.si % #SKILL_KEYS + 1
            end
            if usable(raidSk.si) then
                raidSk.lastSkill = os.clock()
                key(SKILL_KEYS[raidSk.si], (raidSk.si == 2) and (S.b_hold2 or 1.5) or SKILL_HOLD)
            end
            raidSk.si = raidSk.si % #SKILL_KEYS + 1
        end
        local dCost, dName = slotCost(5)
        local dSt = slotState(dName)
        if USE_DOMAIN and os.clock() - raidSk.lastDomain > DOMAIN_EVERY and ce() >= dCost and (dSt == nil or dSt == "ready") then
            raidSk.lastDomain = os.clock()
            key(DOMAIN_KEY, SKILL_HOLD)
        end
    end
    local function raidAttack(mob)
        local h = mob:FindFirstChildOfClass("Humanoid")
        local r = mob:FindFirstChild("HumanoidRootPart")
        if not (h and r) then return end
        local nm = nameOf(mob)
        local t0 = os.clock()
        local orbit = math.random() * math.pi * 2
        -- sem colisao na luta (igual boss: seu voo encostando arremessava o inimigo) e sem progresso -> troca
        GATE.fightNoclip = S.b_fight_noclip ~= false
        local hp0, hpT = h.Health, os.clock()
        while alive and running and mob.Parent and h.Health > 0 and os.clock() - t0 < 90 do
            local myH = hum()
            if not myH or myH.Health <= 0 then GATE.fightNoclip = false return end
            if h.Health < hp0 - 0.5 then hp0, hpT = h.Health, os.clock() elseif h.Health > hp0 then hp0 = h.Health end
            if os.clock() - hpT > 8 then orbit = orbit + 1.2 hpT = os.clock() - 4 end   -- muda de angulo
            if os.clock() - t0 > 20 and h.Health >= h.MaxHealth * 0.98 then
                -- 20 s e nao tirou nada: deixa esse de lado 20 s (outro inimigo primeiro)
                GATE.raidSkip = GATE.raidSkip or setmetatable({}, {__mode = "k"})
                GATE.raidSkip[mob] = os.clock() + 20
                status("Raid: " .. nm .. " nao toma dano - indo no proximo")
                break
            end
            if mode ~= "quest" and not inRaid() then return end
            if needEscape() then
                escapeAndHeal()
            elseif USE_SKILLS and ceFrac() < CE_LOW then
                local me = myPos()
                if me then flyTo(me + Vector3.new(0, 30, 0), 3, 4) end
                chargeCE(0.9, 7)
            else
                local gun = isGun()
                local spot
                -- ponto no ar gravado na raid: fica parado nele atirando em quem aparecer
                local camp = mode == "raid" and S.r_camp ~= false and fixedPoint(RD().air)
                if gun then
                    local rad = math.max(S.b_gun_dist or 22, 8)
                    spot = r.Position + Vector3.new(math.cos(orbit) * rad, S.b_gun_h or 12, math.sin(orbit) * rad)
                    if os.clock() - t0 > 0.5 and not clearShot((myPos() or spot) + Vector3.new(0, 1.5, 0), r, mob) then
                        orbit = orbit + 0.8
                    end
                else
                    spot = r.Position - r.CFrame.LookVector * BEHIND_DIST + Vector3.new(0, 1, 0)
                end
                -- PONTO GRAVADO DA RAID = centro: pode se mexer em volta dele so ate S.r_leash studs (padrao 25,
                -- max 30) e na mesma altura (+-8). Nunca sai do meio da arena (antes ia pra fora do mapa).
                if camp then
                    local lim = math.clamp(S.r_leash or 25, 5, 100)
                    local off = Vector3.new(spot.X - camp.X, 0, spot.Z - camp.Z)
                    if off.Magnitude > lim then off = off.Unit * lim end
                    spot = Vector3.new(camp.X + off.X, math.clamp(spot.Y, camp.Y - 8, camp.Y + 8), camp.Z + off.Z)
                end
                -- varias contas no mesmo ponto: cada uma num lugar proprio em volta dele (ordem do UserId)
                do
                    local ids = {pl.UserId}
                    for _, op in ipairs(Players:GetPlayers()) do
                        if op ~= pl then
                            local orr = op.Character and op.Character:FindFirstChild("HumanoidRootPart")
                            if orr and (orr.Position - spot).Magnitude < 18 then ids[#ids+1] = op.UserId end
                        end
                    end
                    if #ids > 1 then
                        table.sort(ids)
                        local a = ((table.find(ids, pl.UserId) or 1) - 1) * 2 * math.pi / #ids
                        local sep = math.max(S.b_sep or 8, 4)
                        spot = spot + Vector3.new(math.cos(a) * sep, 0, math.sin(a) * sep)
                    end
                end
                ensureFly()
                local me = myPos()
                if me and bv then
                    local d = spot - me
                    bv.Velocity = d.Magnitude > 1 and d.Unit * math.min(FLY_SPEED, d.Magnitude * 8) or Vector3.zero
                end
                face(r.Position)
                if not GATE.heavy(mode == "quest" and "missao" or "raid", mob, h, r) then
                    if gun then shootAt(r.Position, r.AssemblyLinearVelocity, r) else aimCam(r.Position) m1() end
                    raidSkills()
                end
                status(string.format("Raid: %s %d%% | vivos %d | vida %d%% | energia %d%%", nm,
                    math.floor(h.Health / math.max(h.MaxHealth, 1) * 100), #raidFoes(),
                    math.floor(hpFrac() * 100), math.floor(ceFrac() * 100)))
            end
            task.wait(0.1)
        end
        GATE.fightNoclip = false
        if h.Health <= 0 or not mob.Parent then
            GATE.raidKills = (GATE.raidKills or 0) + 1
            if GATE.raidKills % 25 == 0 and API.history then
                API.history(string.format("RAID em andamento: %d inimigos mortos em %d min", GATE.raidKills, math.floor((os.clock() - (GATE.raidIn or os.clock())) / 60)))
            end
        end
        hover()
    end
    ---------------- POCO: SAIR COM AS RECOMPENSAS NA ONDA 10 ----------------
    -- Tela de onda concluida (print de 21/12, Sala de Tons): titulo "Onda 14 concluída", botao "PULAR A ESPERA" e
    -- botao de SEGURAR "SAIA COM SUAS RECOMPENSAS" (atalho Backspace). So vale no Poco; na Sala de Tons nada muda.
    GATE.PIT_LEAVE = 10
    -- numero da onda no titulo. strict: so aceita texto que diga que a onda acabou
    function GATE.waveIn(texts, strict)
        local loose
        for _, t in ipairs(texts) do
            t = tostring(t):gsub("<[^>]->", ""):lower()
            local n = tonumber(t:match("onda%s+(%d+)") or t:match("wave%s+(%d+)"))
            if n then
                if t:find("conclu", 1, true) or t:find("clear", 1, true) or t:find("complet", 1, true) then return n end
                if not (t:find("best", 1, true) or t:find("melhor", 1, true) or t:find("next", 1, true) or t:find("proxima", 1, true)
                    or t:find("próxima", 1, true)) then loose = loose or n end
            end
        end
        return not strict and loose or nil
    end
    function GATE.isLeaveText(t)
        t = tostring(t):gsub("<[^>]->", ""):lower()
        return (t:find("saia", 1, true) or t:find("sair", 1, true) or t:find("leave", 1, true)) ~= nil
            and (t:find("recompensa", 1, true) or t:find("reward", 1, true)) ~= nil
    end
    function GATE.shownTexts(root)
        local out = {}
        for _, d in ipairs(root and root:GetDescendants() or {}) do
            if (d:IsA("TextLabel") or d:IsA("TextButton")) and d.Text ~= "" and guiShown(d) then out[#out+1] = d.Text end
        end
        return out
    end
    function GATE.waveNow(sg)
        return GATE.waveIn(GATE.shownTexts(sg)) or GATE.waveIn(GATE.shownTexts(pl:FindFirstChild("PlayerGui")), true)
    end
    function GATE.leaveButton()
        local pg = pl:FindFirstChild("PlayerGui")
        for _, b in ipairs(pg and pg:GetDescendants() or {}) do
            if b:IsA("GuiButton") and b.AbsoluteSize.X > 20 and guiShown(b) then
                local txt = b:IsA("TextButton") and b.Text or ""
                for _, d in ipairs(b:GetDescendants()) do
                    if d:IsA("TextLabel") or d:IsA("TextButton") then txt = txt .. " " .. d.Text end
                end
                if GATE.isLeaveText(txt) then return b, b:FindFirstAncestorWhichIsA("LayerCollector") end
            end
        end
    end
    -- no Poco so pula a espera sabendo que a onda e menor que a de saida. Sem conseguir ler o numero por 3 s: pula e
    -- grava os textos da tela no historico
    function GATE.maySkip(sg)
        if S.r_which ~= "pit" then return true end
        local n = GATE.waveNow(sg)
        if n then GATE.noWaveT = nil return n < GATE.PIT_LEAVE end
        if not GATE.noWaveT or os.clock() - GATE.noWaveT > 20 then GATE.noWaveT = os.clock() end
        if os.clock() - GATE.noWaveT < 3 then return false end
        if API.history and not GATE.noWaveSaid then
            GATE.noWaveSaid = true
            API.history("Poco: nao li o numero da onda. Textos: " .. table.concat(GATE.shownTexts(sg), " | "):sub(1, 400))
        end
        return true
    end
    -- true = esta saindo (ou esperando o jogo levar de volta): nada mais anda
    function GATE.raidLeave()
        if S.r_which ~= "pit" then return false end
        if #raidFoes() > 0 then
            if GATE.leftAt then
                GATE.leftAt = nil
                if API.history then API.history("Poco: apertei sair, mas a onda seguinte comecou - tento de novo na proxima tela") end
            end
            GATE.leaveTry = 0
            return false
        end
        ensureFly() hover()
        if GATE.leftAt then
            local el = os.clock() - GATE.leftAt
            status("Poco: saindo com as recompensas - esperando o jogo levar de volta")
            if el > 90 and S.r_home_place then
                -- resultados duram 24 a 45 s (Raids.K.Results/ResultsWon): passou muito disso
                GATE.leftAt = os.clock()
                status("Poco: o jogo nao levou de volta - teleportando pro servidor principal")
                queueReload()
                pcall(function() game:GetService("TeleportService"):Teleport(tonumber(S.r_home_place), pl) end)
                task.wait(5)
            end
            task.wait(0.5)
            return true
        end
        local b, sg = GATE.leaveButton()
        local n = b and sg and GATE.waveNow(sg)
        if not n or n < GATE.PIT_LEAVE then return false end
        -- 1a vez por dentro, depois segurando Backspace, depois o mouse. Segura o mesmo que o ENTRAR (2.5 s + folga)
        GATE.leaveTry = (GATE.leaveTry or 0) + 1
        local try = (GATE.leaveTry - 1) % 3 + 1
        status(string.format("Poco: onda %d concluida - saindo com as recompensas (tentativa %d)", n, GATE.leaveTry))
        queueReload()
        if try == 1 then
            clickGuiButton(b, sg, 2.9, true)
        elseif try == 2 then
            key(Enum.KeyCode.Backspace, 2.9)
        else
            clickGuiButton(b, sg, 2.9, true, true)
        end
        local t0 = os.clock()
        while alive and running and GATE.leaveButton() and os.clock() - t0 < 1.5 do task.wait(0.2) end
        if not GATE.leaveButton() and #raidFoes() == 0 then
            GATE.leftAt = os.clock()
            if API.history then API.history(string.format("RAID: sai na onda %d com as recompensas depois de %d min, %d inimigos mortos", n,
                math.floor((os.clock() - (GATE.raidIn or os.clock())) / 60), GATE.raidKills or 0)) end
        end
        return true
    end
    local raidIdleSince
    local raidLastEnter = 0
    local raidLeaveT = 0
    local function raidStep()
        local h = hum()
        if not h or h.Health <= 0 then
            status("Morto - esperando renascer")
            stopFly()
            task.wait(1)
            return
        end
        if tpRecent() then
            status("Teleportando - o hub recarrega sozinho no outro servidor")
            hover()
            task.wait(0.5)
            return
        end
        if inRaid() then
            raidLastEnter = 0
            -- CONTADOR: entrou numa raid nova (fica salvo em historico_<conta>.txt e no config por conta)
            if not GATE.raidIn then
                GATE.raidIn, GATE.raidKills = os.clock(), 0
                GATE.leftAt, GATE.leaveTry = nil, 0
                S.raid_count = S.raid_count or {}
                S.raid_count[pl.Name] = (S.raid_count[pl.Name] or 0) + 1
                if API.save then pcall(API.save) end
                if API.history then API.history(string.format("RAID #%d entrou (%s)", S.raid_count[pl.Name], tostring(S.r_which or "ton"))) end
            end
            if GATE.raidLeave() then return end   -- antes da cura: a tela so fica uns 12 s
            if needEscape() then escapeAndHeal() return end
            local foe = nearestFoe()
            if foe then
                raidIdleSince = nil
                raidAttack(foe)
                return
            end
            if raidTakeCache() then return end
            -- sem inimigo: intervalo entre ondas (Raids.K: Rest 6 s, LongRest 12 s, Results 24/45 s)
            raidIdleSince = raidIdleSince or os.clock()
            local idle = os.clock() - raidIdleSince
            ensureFly(); hover()
            -- tela de onda concluida (a cada 5 ondas): aperta PULAR A ESPERA por dentro.
            -- Aqui nunca toca em "SAIA COM SUAS RECOMPENSAS": quem sai e so GATE.raidLeave, no Poco.
            if S.r_skip ~= false and os.clock() - (raidSk.skipT or 0) > 3 then
                local pg = pl:FindFirstChild("PlayerGui")
                for _, b in ipairs(pg and pg:GetDescendants() or {}) do
                    if b:IsA("GuiButton") and b.AbsoluteSize.X > 20 and guiShown(b) then
                        local txt = b:IsA("TextButton") and b.Text or ""
                        for _, d in ipairs(b:GetDescendants()) do
                            if d:IsA("TextLabel") or d:IsA("TextButton") then txt = txt .. " " .. d.Text end
                        end
                        txt = txt:lower()
                        if (txt:find("pular a espera", 1, true) or txt:find("skip", 1, true))
                            and not (txt:find("saia", 1, true) or txt:find("sair", 1, true) or txt:find("leave", 1, true)
                            or txt:find("recompensa", 1, true) or txt:find("reward", 1, true)) then
                            local sg = b:FindFirstAncestorWhichIsA("LayerCollector")
                            if not GATE.maySkip(sg) then break end
                            raidSk.skipT = os.clock()
                            status("Onda concluida - pulando a espera")
                            if sg then clickGuiButton(b, sg, 0.15, true) end
                            break
                        end
                    end
                end
            end
            do
                local camp, me = S.r_camp ~= false and fixedPoint(RD().air), myPos()
                if camp and me and (me - camp).Magnitude > 4 then flyTo(camp, 4, 3) hover() end
            end
            local lim = S.r_idle or 120
            if idle > lim + 60 and raidServer() and S.r_autoleave ~= false and S.r_home_place
                and os.clock() - raidLeaveT > 30 then
                -- raid parada (acabou e o jogo nao mandou de volta, ou nao achei os inimigos): volta pro principal
                raidLeaveT = os.clock()
                status("Raid parada ha muito tempo - voltando pro servidor principal")
                queueReload()
                pcall(function() game:GetService("TeleportService"):Teleport(tonumber(S.r_home_place), pl) end)
                task.wait(5)
                return
            end
            if idle > lim then
                status(string.format("Raid: %ds sem inimigos. Se acabou e voce nao saiu, mande o raids.txt", math.floor(idle)))
            else
                status(string.format("Raid: esperando a proxima onda (%ds)", math.floor(idle)))
            end
            task.wait(0.5)
            return
        end
        raidIdleSince = nil
        if GATE.raidIn then
            if API.history then API.history(string.format("RAID saiu depois de %d min, %d inimigos mortos", math.floor((os.clock() - GATE.raidIn) / 60), GATE.raidKills or 0)) end
            GATE.raidIn = nil
        end
        stopFly()
        -- servidor principal: grava o PlaceId pra reconhecer o servidor da raid depois
        if tostring(S.r_home_place) ~= tostring(game.PlaceId) or S.r_home_reserved ~= isReserved() then
            S.r_home_place = tostring(game.PlaceId)
            S.r_home_reserved = isReserved()
            rsT = nil
            if API.save then pcall(API.save) end
        end
        -- COFRE: no servidor principal, antes de entrar na raid
        if BANK.needTrip() then BANK.trip() return end
        -- painel aberto? clica em ENTRAR
        local btn, sg = raidEnterButton()
        if btn then
            if os.clock() - raidLastEnter < 4 then task.wait(0.5) return end
            -- Poco: escolhe SEMPRE o ultimo grau (SG = Grau Especial) antes de entrar
            if S.r_which == "pit" and S.r_sg ~= false and not GATE.pitSG(sg) then
                status("Poco: nao consegui confirmar o grau SG - entrando com o que esta marcado")
            end
            raidLastEnter = os.clock()
            -- ENTRAR e botao de segurar: Raids.Common.Kit.ArmFor (2.5 s no dump de 2026-12-19)
            local hold = 2.5
            pcall(function()
                local v = require(pl.PlayerScripts.Raids.Common).Kit.ArmFor
                if type(v) == "number" and v > 0 and v < 10 then hold = v end
            end)
            hold = hold + 0.4
            queueReload()
            status(string.format("Painel da raid aberto - segurando ENTRAR por dentro (%.1fs)", hold))
            local how = clickGuiButton(btn, sg, hold)
            if not how then
                status("ENTRAR: executor sem getconnections e o hub esta na frente do botao - minimize o hub")
                task.wait(1)
                return
            end
            local t0 = os.clock()
            while alive and running and not inRaid() and not tpRecent() and os.clock() - t0 < 8 do task.wait(0.3) end
            if how == "interno" and not inRaid() and not tpRecent() and raidEnterButton() == btn then
                -- as conexoes rodaram mas nao entrou: tenta segurando com o mouse virtual
                status("ENTRAR por dentro nao pegou - tentando segurar com o mouse")
                local GuiSvc = game:GetService("GuiService")
                local cc = btn.AbsolutePosition + btn.AbsoluteSize / 2
                local yOff = (sg:IsA("ScreenGui") and sg.IgnoreGuiInset) and 0 or GuiSvc:GetGuiInset().Y
                local x, y = cc.X, cc.Y + yOff
                if API.clickAt then x, y = API.clickAt(x, y, false) end
                if x then
                    pcall(function()
                        VIM:SendMouseMoveEvent(x, y, game)
                        VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
                        task.wait(hold)
                        VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
                    end)
                end
                t0 = os.clock()
                while alive and running and not inRaid() and not tpRecent() and os.clock() - t0 < 12 do task.wait(0.3) end
            end
            if tpRecent() then status("ENTRAR aceito - teleportando pro servidor da raid") return end
            if not inRaid() and firesignal and raidEnterButton() == btn then
                -- o clique nao pegou: tenta o sinal do botao direto (se o executor tiver firesignal)
                pcall(firesignal, btn.MouseButton1Click)
                pcall(firesignal, btn.Activated)
                t0 = os.clock()
                while alive and running and not inRaid() and not tpRecent() and os.clock() - t0 < 15 do task.wait(0.3) end
            end
            status((inRaid() or tpRecent()) and "Entrando na " .. RD().name or "Cliquei em ENTRAR mas nao fui teleportado")
            return
        end
        -- vai ate o circulo
        local ring, src = raidRingPos()
        if not ring then
            status("Circulo da raid nao achado: va ate ele e use Raid > Gravar circulo aqui")
            task.wait(2)
            return
        end
        local me = myPos()
        if me and (me - ring).Magnitude > 6 then
            status("Indo ao circulo da " .. RD().name .. " (" .. src .. ")")
            travel(ring + Vector3.new(0, 3, 0), function() return raidEnterButton() ~= nil end)
            stopFly()
        end
        status("No circulo - esperando o painel da raid")
        walkTo(ring, 3)
        local t0 = os.clock()
        while alive and running and not raidEnterButton() and os.clock() - t0 < 8 do task.wait(0.25) end
        if not raidEnterButton() then
            -- o painel abre ao PISAR no circulo: sai e entra de novo
            status("Painel nao abriu - saindo e pisando no circulo de novo (" .. src .. ")")
            walkTo(ring + Vector3.new(14, 0, 0), 2)
            task.wait(0.4)
            walkTo(ring, 3)
            t0 = os.clock()
            while alive and running and not raidEnterButton() and os.clock() - t0 < 5 do task.wait(0.25) end
            if not raidEnterButton() then
                status("Painel da raid nao abriu no circulo (" .. src .. ") - confira o ponto gravado")
                task.wait(1)
            end
        end
    end

    ---------------- DONO DA LUTA: uma luta comecada so termina com morte confirmada ----------------
    -- 22/12 12:58 (Px_demonvx): o dominio do Naoya leva voce pra ~24000 studs dali; o modelo dele sai da memoria e o hub
    -- contava isso como "derrotado" -> saia voando com a luta viva. Medido: arena do dominio em X -23980, Y 3015, 12 s.
    GATE.stalls = {}
    function GATE.inDomain(p) return p ~= nil and p.X < -20000 end
    function GATE.liveBoss(id, rad)
        local ents, me = entities(), myPos()
        local best, bd, off
        if not (ents and me) then return nil end
        for _, m in ipairs(ents:GetChildren()) do
            local mid = m:IsA("Model") and bossId(m)
            local h, r = mid and m:FindFirstChildOfClass("Humanoid"), mid and m:FindFirstChild("HumanoidRootPart")
            if h and r and h.Health > 0.5 then
                local d = (r.Position - me).Magnitude
                if d < rad then
                    if not isBoss(m) then off = off or d < 250
                    else
                        if mid == id then d = d - rad end   -- o boss que voce ja estava lutando vem primeiro
                        if not bd or d < bd then best, bd = m, d end
                    end
                end
            end
        end
        return best, off
    end
    -- luta viva: volta pro boss, ou espera ele reaparecer. Enquanto devolver true nada mais anda (viagem, santuario, cofre)
    function GATE.holdFight()
        local me, flag = myPos(), GATE.on("InBossFight")
        if GATE.joined and not flag then
            flag = GATE.joined == lastBossId and (S.bosses or {})[lastBossId] ~= false and me and lastBossPos
                and (lastBossPos - me).Magnitude < 600 and GATE.ally(lastBossId) ~= nil
            if not flag then GATE.joined = nil end
        end
        if not (flag or GATE.inDomain(me) or os.clock() < (GATE.graceUntil or 0)) then GATE.holdT = nil return false end
        local b, off = GATE.liveBoss(lastBossId, 600)
        if b then
            GATE.holdT, skipBoss[b] = nil, nil
            status("Luta de boss em andamento - terminando antes de sair")
            fight(b)
            return true
        end
        if off then return false end   -- voce desmarcou esse boss no meio da luta
        GATE.holdT = GATE.holdT or os.clock()
        local el = os.clock() - GATE.holdT
        if el > 90 then
            if not GATE.holdSaid then
                GATE.holdSaid = true
                status("Luta marcada pelo jogo ha 90 s sem nenhum boss por perto - seguindo o ciclo")
                if API.history then API.history("InBossFight ligado ha 90 s sem boss por perto") end
            end
            return false
        end
        GATE.holdSaid = nil
        status(string.format("Luta em andamento - esperando o boss reaparecer (%d s)", math.floor(el / 5) * 5))
        local d = lastBossPos and me and (lastBossPos - me).Magnitude
        if d and d > 45 and d < 1500 then
            ensureFly() flyTo(lastBossPos + Vector3.new(0, 25, 0), 4, 15, function() return GATE.liveBoss(lastBossId, 600) ~= nil end)
        elseif me then
            ensureFly() hover()
        end
        task.wait(0.4)
        return true
    end
    -- luta que acabou sem o boss na tela, ou drop que nao deu pra pegar: procura antes de ir pra qualquer outro lugar
    function GATE.lootPending()
        local L, me = GATE.pend, myPos()
        if not L then return false end
        local b = GATE.liveBoss(L.id, 300)
        if S.b_loot == false or not (L.pos and me) or L.n >= 3 or os.clock() - L.t > 180 or (me - L.pos).Magnitude > 400
            or (b and bossId(b) == L.id) then GATE.pend = nil return false end
        L.n = L.n + 1
        GATE.lootUntil = os.clock() + 60
        status(L.nm .. ": procurando o drop antes de sair (" .. L.n .. "/3)")
        local bag0, seen = GATE.bank and GATE.bank.bag() or {}, false
        local got = collectDrops(L.pos, L.before, false) or 0
        seen = GATE.lootSeen
        if got == 0 then
            GATE.dropWide = true
            local ok, g = pcall(collectDrops, L.pos, L.before, false)
            GATE.dropWide = false
            got, seen = ok and g or 0, seen or GATE.lootSeen
        end
        if got > 0 then
            task.wait(1)
            lastBossPos = nil
            bossCD[L.id] = os.clock() + (S.b_respawn or 5) * 60
        end
        if API.history and (got > 0 or not seen or L.n >= 3) then
            API.history(string.format("%s: drop procurado depois da luta, coletados: %d%s", L.nm, got, GATE.bank and GATE.bank.gain(bag0) or ""))
        end
        if got > 0 or not seen then GATE.pend = nil end
        GATE.lootUntil = 0
        return true
    end
    -- PERSONAGEM PARADO: indo pra algum lugar e sem sair do lugar. O vigia cancela a etapa e chama isto
    GATE.MOVING = {"Indo", "Subindo", "Cofre: indo", "Cofre: seguindo", "Cofre: saindo", "Cofre: volta", "Travel", "Voltando", "Desafio", "Preso", "Ajoelhando", "Travel pelos",
        "Chegou", "Pisei", "Cutscene", "Sala do Hanami", "Antes de", "Nao cheg", "Saiu", "Entrou"}
    function GATE.moving()
        local s = tostring(GATE.lastStatus or "")
        for _, w in ipairs(GATE.MOVING) do if s:sub(1, #w) == w then return true end end
        return false
    end
    function GATE.unstick(n)
        status("Parado no mesmo lugar - destravando (" .. n .. ")")
        if API.history then API.history("Parado: " .. tostring(GATE.stuckOn) .. " - destravando (" .. n .. ")") end
        GATE.lastGoal = GATE.lastGoal or lastBossId
        if n >= 2 then GATE.shrineOff, lastBossPos = os.clock() + 300, nil end   -- sem santuario por 5 min
        if n >= 3 and GATE.lastGoal then bossCD[GATE.lastGoal] = os.clock() + 120 end   -- deixa esse boss pra depois
        local me = myPos()
        if me then
            GATE.force = true
            pcall(flyTo, me + Vector3.new(0, 60 + 40 * math.min(n, 3), 0), 4, 6)
            GATE.force = false
        end
        stopFly()
    end

    local spotIdx = 0
    local mamIdx, mamSince
    local function step()
        GATE.fightNoclip = false
        local h = hum()
        if not h or h.Health <= 0 then
            status("Morto - esperando renascer")
            stopFly()
            task.wait(1)
            return
        end
        if needEscape() then escapeAndHeal() return end
        -- LUTA DE BOSS JA EM ANDAMENTO (o jogo marca InBossFight): termina ela antes de qualquer coisa
        if GATE.holdFight() then return end
        if GATE.lootPending() then return end
        -- PRIORIDADE: dentro da sala do Hanami, so fica se tiver boss marcado VIVO ali dentro.
        -- Senao SAI PELO PORTAO antes de qualquer outra coisa (outro boss, mamute, defesa...)
        if inHanamiRoom() then
            local b = findBoss()
            if b then
                local r = b:FindFirstChild("HumanoidRootPart")
                if r and inHanamiRoom(r.Position) and not BANK.needFor(bossId(b)) then fight(b) return end
            end
            status("Sala do Hanami: saindo pelo portao antes de ir pro proximo")
            exitHanamiRoom()
            return
        end
        local boss = findBoss()
        if boss then
            -- COFRE: guarda as pecas deste boss antes de comecar
            if BANK.prep(bossId(boss)) then return end
            fight(boss)
            return
        end
        -- DEFESA: maldicao comum vindo te atacar (em qualquer momento sem boss): sobe, mata e segue
        if S.b_defend ~= false then
            local mob = nearbyCurse(S.b_defend_r or 45)
            if mob then defendAgainst(mob) return end
        end
        -- sem boss: volta pro ultimo lugar (ex: depois de morrer)
        if lastBossPos and lastBossId and (S.bosses or {})[lastBossId] == false then lastBossPos = nil end
        if lastBossPos then
            if BANK.prep(lastBossId) then return end
            status("Voltando pro lugar do " .. tostring(lastBossName))
            travel(lastBossPos + Vector3.new(0, 4, 0), function() return findBoss() ~= nil end)
            if not findBoss() then lastBossPos = nil end
            return
        end
        -- desafios: aprende os pontos e vai ate eles de qualquer lugar
        learnSpots()
        -- CACAR MAMUTE: espera dentro de uma area de spawn (o jogo sorteia a cada 30s)
        if (S.bosses or {}).mammoth ~= false and S.b_mammoth_hunt ~= false then
            local places = {}
            for _, mp in ipairs(MAMMOTH_PLACES) do
                if (S.b_mplaces or {})[mp.id] ~= false then places[#places+1] = mp end
            end
            -- desafios marcados tem prioridade se existirem; senao fica no mamute
            local hasChallenge = #targets() > 0 and S.b_mammoth_only ~= true
            if #places > 0 and not hasChallenge then
                mamIdx = mamIdx or 1
                if mamIdx > #places then mamIdx = 1 end
                -- area em cooldown (mamute ja nasceu la): vai pra outra area livre
                local function onCD(p) return mamPlaceCD[p.id] and mamPlaceCD[p.id] > os.clock() end
                if onCD(places[mamIdx]) then
                    local pick, soonest
                    for i = 1, #places do
                        local j = (mamIdx + i - 1) % #places + 1
                        if not onCD(places[j]) then pick = j break end
                    end
                    if not pick then
                        -- todas em cooldown: espera na que libera primeiro
                        for j, p in ipairs(places) do
                            if not soonest or mamPlaceCD[p.id] < mamPlaceCD[places[soonest].id] then soonest = j end
                        end
                        pick = soonest
                    end
                    if pick ~= mamIdx then mamIdx = pick; mamSince = nil end
                end
                local mp = places[mamIdx]
                local me = myPos()
                local inside = me and me.X >= mp.box[1] and me.X <= mp.box[2] and me.Z >= mp.box[3] and me.Z <= mp.box[4]
                -- espera no chao (ponto normal da area). O ponto de luta salvo so e usado quando o mamute nasce.
                local waitAt = mp.stand
                if not inside or (me - waitAt).Magnitude > 60 then
                    status("Indo esperar Mamute: " .. mp.name .. " (" .. mp.mob .. ")")
                    travel(mp.stand, function() return findBoss() ~= nil end)
                    mamSince = os.clock()
                    return
                end
                mamSince = mamSince or os.clock()
                local waitMin = S.b_mam_wait or 6
                local left = math.max(0, waitMin * 60 - (os.clock() - mamSince))
                local extra = ""
                if mamPlaceCD[mp.id] and mamPlaceCD[mp.id] > os.clock() then
                    local c = mamPlaceCD[mp.id] - os.clock()
                    extra = string.format(" | area libera em %d:%02d", math.floor(c / 60), math.floor(c % 60))
                elseif mamGapUntil > os.clock() then
                    local c = mamGapUntil - os.clock()
                    extra = string.format(" | servidor libera em %d:%02d", math.floor(c / 60), math.floor(c % 60))
                end
                status(string.format("Esperando Mamute em %s (%s) - troca em %d:%02d%s", mp.name, mp.mob, math.floor(left / 60), math.floor(left % 60), extra))
                stopFly()
                -- fica parado no chao dentro da area (tem que estar DENTRO pra ele nascer)
                local t0 = os.clock()
                while alive and running and os.clock() - t0 < 3 do
                    if findBoss() then return end
                    if needEscape() then escapeAndHeal() return end
                    -- maldicao comum vindo te atacar enquanto espera: sobe, mata e volta
                    if S.b_defend ~= false then
                        local mob = nearbyCurse(S.b_defend_r or 45)
                        if mob then
                            defendAgainst(mob)
                            return   -- proximo ciclo volta pro lugar de espera
                        end
                    end
                    task.wait(0.3)
                end
                if left <= 0 and #places > 1 then
                    mamIdx = mamIdx % #places + 1
                    mamSince = nil
                end
                return
            end
        end
        local spots = targets()
        if #spots == 0 and not scanned then scanMap() spots = targets() end
        if #spots > 0 then
            -- varios disponiveis: prioridade escolhida primeiro, depois o MAIS PERTO
            GATE.order(spots)
            spotIdx = 1
            local s = spots[spotIdx]
            GATE.lastGoal = s.boss or s.name
            -- COFRE: so as pecas deste boss decidem se passa no bau antes
            if BANK.prep(GATE.lastGoal) then return end
            if GATE.joinAlly(s) then return end
            status("Indo ao desafio: " .. s.name)
            local dest = GATE.startPos(s) or s.pos
            travel(dest + Vector3.new(0, 3, 0), function() return findBoss() ~= nil or (not s.gate and GATE.ally(s.boss) ~= nil) end)
            if not running then return end
            learnSpots()
            if not findBoss() and GATE.joinAlly(s) then return end   -- outra conta comecou a luta no meio do caminho
            -- nao chegou (preso/parou no caminho): NAO marca o boss como indisponivel, tenta de novo
            local arr = myPos()
            local bid = s.boss or s.name
            GATE.miss = GATE.miss or {}
            if not findBoss() and arr and (arr - dest).Magnitude > 80 and (GATE.miss[bid] or 0) < 2 then
                GATE.miss[bid] = (GATE.miss[bid] or 0) + 1
                status("Nao chegou em " .. s.name .. " (" .. math.floor((arr - dest).Magnitude) .. " studs) - tentando de novo")
                return
            end
            GATE.miss[bid] = 0
            if not findBoss() then
                stopFly()
                local started = tryStartChallenge(s)
                -- passou o portao (Jogo/Hanami): o boss so nasce la dentro - aperta o desafio de dentro
                if s.gate and hanamiInside and not findBoss() then
                    task.wait(1.5)
                    if not findBoss() then GATE.challengeInside(s.name) end
                end
                local t0 = os.clock()
                while alive and running and not findBoss() and not (not s.gate and GATE.ally(s.boss)) and os.clock() - t0 < 5 do task.wait(0.3) end
                if not findBoss() and GATE.joinAlly(s) then return end
                if not findBoss() then
                    -- boss nao esta la (ainda renascendo): marca e vai pro proximo
                    bossCD[s.boss or s.name] = os.clock() + (started and 60 or 120)
                    status(s.name .. " nao esta disponivel agora - indo pro proximo")
                end
            end
            return
        end
        -- nenhum boss marcado por perto: sai do chao e espera num lugar seguro no alto
        local names = {}
        for _, b in ipairs(BOSS_LIST) do if (S.bosses or {})[b.id] ~= false then names[#names+1] = b.label end end
        status("Esperando: " .. (#names > 0 and table.concat(names, ", ") or "nenhum boss marcado") .. " (nao esta por perto)")
        local me = myPos()
        local g = me and groundAt(me)
        if me and g and me.Y - g.Y < 50 then
            ensureFly(); flyTo(Vector3.new(me.X, g.Y + 70, me.Z), 4, 4)
        end
        ensureFly(); hover()
        local tw = os.clock()
        while alive and running and os.clock() - tw < 2 do
            if findBoss() then return end
            if S.b_defend ~= false then
                local mob = nearbyCurse(S.b_defend_r or 45)
                if mob then defendAgainst(mob) return end
            end
            task.wait(0.3)
        end
    end

    -- renascer: limpa o voo antigo
    C(pl.CharacterAdded:Connect(function()
        bv, bg, flying = nil, nil, false
        doorTrail = {}
        hanamiInside = false
        if running then status("Renasceu - voltando") end
    end))

    local M = {}
    function M.scan()
        task.spawn(function()
            scanMap(true)
        end)
    end
    function M.saveHere()
        local _, found = learnFromPrompts(true)
        learnSpots()
        return found or {}
    end
    function M.known()
        local t = {}
        for k in pairs(KNOWN) do t[#t+1] = k end
        return t
    end
    ---------------- AVAL DE GRADE (vouch) ----------------
    -- Barra de grade cheia -> um feiticeiro NPC de grade acima tem que dar o aval (Titan.Story: "get a sorcerer
    -- of the next grade or higher to vouch for you"). O dialogo e respondido apertando as teclas do proprio
    -- dialogo do jogo (1, 2, 3...), como voce faz na mao: nada de remote chutado.
    -- Medido: NPCs tem Kaisen (id), KaisenGrade, KaisenTitle, Faction. ASSUMIDO: KaisenGrade usa a mesma
    -- escala dos Grades do Config (1 = Grade 4 ... 6 = Special); civil tem 0.
    local VCH = {tried = setmetatable({}, {__mode = "k"}),
        GRADES = {"Grade 4", "Grade 3", "Grade 2", "Semi-Grade 1", "Grade 1", "Special Grade"},
        KEYS = {Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three, Enum.KeyCode.Four, Enum.KeyCode.Five, Enum.KeyCode.Six},
        WANT = {"vouch", "aval", "recommend", "put in a word", "grade"}}
    function VCH.myIdx()
        local g = tostring(pl:GetAttribute("Grade") or "")
        for i, n in ipairs(VCH.GRADES) do if n == g then return i end end
    end
    function VCH.done()
        local gn = tostring(pl:GetAttribute("GuideNext") or ""):lower()
        return gn:find("assess", 1, true) ~= nil
    end
    function VCH.pickNpc(need)
        local ents = entities(); local me = myPos()
        if not ents or not me then return nil end
        local best, bd
        for _, m in ipairs(ents:GetChildren()) do
            local kg = tonumber(m:GetAttribute("KaisenGrade"))
            local r = m:FindFirstChild("HumanoidRootPart")
            local h = m:FindFirstChildOfClass("Humanoid")
            if kg and kg >= need and m:GetAttribute("Kaisen") and m:GetAttribute("Faction") ~= "Curse"
                and r and h and h.Health > 0 and not (VCH.tried[m] and os.clock() < VCH.tried[m]) then
                local d = (r.Position - me).Magnitude
                if not bd or d < bd then best, bd = m, d end
            end
        end
        return best
    end
    -- opcoes do dialogo na tela: {texto, tecla}. Pega cada texto visivel e procura um numero curto ao lado.
    -- caixa de dialogo aberta: a ScreenGui que mostra a dica de tecla "Q" e "close/leave/fechar" ou "next/proximo"
    -- (print: "E PROXIMO  Q FECHAR"). So dentro dela procura opcoes: antes pegava os numeros da hotbar (1..7)
    -- como se fossem opcoes e ficava apertando 1 pra sempre.
    -- Pares "tecla -> texto" pela POSICAO NA TELA (print da Nao: a tecla "1"/"Q" fica numa caixinha propria e o
    -- texto "Para onde?"/"Nao agora." fica a direita, na mesma altura - nao sao irmaos na arvore da GUI).
    function VCH.keyPairs(sg)
        local keys, texts = {}, {}
        for _, t in ipairs(sg:GetDescendants()) do
            if (t:IsA("TextLabel") or t:IsA("TextButton")) and guiShown(t) then
                local s = t.Text:gsub("<[^>]->", ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
                if s:match("^[%dqe]$") then keys[#keys+1] = {k = s, g = t}
                elseif #s > 1 then texts[#texts+1] = {s = s, g = t} end
            end
        end
        local out = {}
        for _, kk in ipairs(keys) do
            local kp, ks = kk.g.AbsolutePosition, kk.g.AbsoluteSize
            local ky = kp.Y + ks.Y / 2
            local best, bd
            for _, tt in ipairs(texts) do
                local tp, ts = tt.g.AbsolutePosition, tt.g.AbsoluteSize
                local dx = tp.X - (kp.X + ks.X)
                if dx > -4 and dx < 260 and math.abs((tp.Y + ts.Y / 2) - ky) < math.max(14, ks.Y) then
                    if not bd or dx < bd then best, bd = tt, dx end
                end
            end
            if best then out[#out+1] = {k = kk.k, text = best.s, g = best.g} end
        end
        return out
    end
    -- caixa de dialogo aberta = ScreenGui com a tecla Q pareada com um texto (Q FECHAR / Q Nao agora). A hotbar
    -- (numeros 1..7) nao tem Q, entao nao conta mais como dialogo.
    function VCH.dialogRoot()
        local pg = pl:FindFirstChild("PlayerGui"); if not pg then return nil end
        for _, sg in ipairs(pg:GetChildren()) do
            if sg:IsA("ScreenGui") and sg.Enabled then
                local pairs_ = VCH.keyPairs(sg)
                local hasQ, nextLbl = false, nil
                for _, p in ipairs(pairs_) do
                    if p.k == "q" then hasQ = true end
                    if p.k == "e" and (p.text:find("next", 1, true) or p.text:find("pr.-ximo")) then nextLbl = p.g end
                end
                if hasQ then return sg, nextLbl, pairs_ end
            end
        end
    end
    function VCH.choices(root, pairs_)
        local out = {}
        if not pairs_ then
            root = root or VCH.dialogRoot()
            if not root then return out end
            pairs_ = VCH.keyPairs(root)
        end
        for _, p in ipairs(pairs_) do
            local n = tonumber(p.k)
            if n then out[#out+1] = {text = p.text, key = n} end
        end
        table.sort(out, function(a, b) return a.key < b.key end)
        return out
    end
    -- um passo da conversa (medido no print: fala sem opcoes mostra "E PROXIMO / Q FECHAR"; opcoes vem numeradas).
    -- Tem opcao numerada -> aperta a desejada (ou 1). Tem "proximo" -> E. Nada na tela -> "none" (conversa acabou).
    function VCH.advance(want)
        local root, nextLbl, pairs_ = VCH.dialogRoot()
        if not root then return "none" end
        -- protecao: se a "conversa" nao some depois de muitas teclas, ignora por 30 s (nao trava o farm)
        VCH.stuckN = (VCH.lastRoot == root and os.clock() - (VCH.lastAdv or 0) < 3) and (VCH.stuckN or 0) + 1 or 0
        VCH.lastRoot, VCH.lastAdv = root, os.clock()
        if VCH.stuckN > 40 then
            VCH.ignoreUntil = os.clock() + 30
            VCH.stuckN = 0
        end
        if VCH.ignoreUntil and os.clock() < VCH.ignoreUntil then return "none" end
        local list = VCH.choices(root, pairs_)
        if #list > 0 then
            local pick
            for _, w in ipairs(want or {}) do
                for _, c in ipairs(list) do if c.key and c.text:find(w, 1, true) then pick = c break end end
                if pick then break end
            end
            local k = pick and pick.key or 1
            key(VCH.KEYS[k] or Enum.KeyCode.One, 0.08)
            return "choice", k, list
        end
        -- .Text guarda o original (o Roblox traduz so na tela): "NEXT"; "proximo" cobre texto ja em portugues
        -- caixa aberta sem opcao numerada: so resta passar a fala (E). Mesmo que o rotulo nao diga "next".
        key(Enum.KeyCode.E, 0.08)
        return "next"
    end
    function VCH.step()
        local h = hum()
        if not h or h.Health <= 0 then task.wait(1) return end
        if VCH.done() then
            status("Aval conseguido! Agora bata ponto (Contrato > Jobs do Jujutsu Tech) pra fazer a avaliacao")
            running = false
            return
        end
        local idx = VCH.myIdx()
        if not idx or idx >= #VCH.GRADES then status("Grade atual desconhecida ou ja e a maxima") running = false return end
        local npc = VCH.pickNpc(idx + 1)
        if not npc then
            status(string.format("Nenhum feiticeiro %s ou acima carregado perto - va pra escola/cidade", VCH.GRADES[idx + 1]))
            task.wait(3)
            return
        end
        VCH.tried[npc] = os.clock() + 300
        local r = npc.HumanoidRootPart
        local nm = tostring(npc:GetAttribute("KaisenName") or npc.Name) .. " (" .. tostring(npc:GetAttribute("KaisenTitle") or "?") .. ")"
        status("Aval: indo falar com " .. nm)
        travel(r.Position + Vector3.new(0, 3, 0))
        stopFly()
        walkTo(r.Position, 3)
        -- abre o dialogo: prompt do NPC (ou E)
        local pp
        for _, o in ipairs(npc:GetDescendants()) do
            if o:IsA("ProximityPrompt") and o.Enabled then pp = o break end
        end
        if pp and fireproximityprompt then pcall(fireproximityprompt, pp) else key(Enum.KeyCode.E, 0.1) end
        task.wait(1)
        -- conversa: opcao de aval se aparecer; senao "1" (avanca a conversa), como no jogo
        local empty = 0
        for i = 1, 24 do
            if not (alive and running) then return end
            if VCH.done() then return end
            local what, k, list = VCH.advance(VCH.WANT)
            local seen = {}
            for _, c in ipairs(list or {}) do seen[#seen+1] = (c.key or "?") .. "=" .. c.text:sub(1, 28) end
            status(string.format("Aval com %s: %s%s", nm, what == "choice" and ("tecla " .. k) or what == "next" and "E (proximo)" or "sem dialogo",
                #seen > 0 and (" | " .. table.concat(seen, " / ")) or ""))
            if what == "none" then empty = empty + 1 if empty >= 3 then break end else empty = 0 end
            task.wait(0.9)
            local kg = npc:GetAttribute("KaisenAggro")
            if type(kg) == "number" and kg > 0 then
                status(nm .. " quer lutar antes (spar) - lute com ele; o farm ainda nao faz o spar")
                running = false
                return
            end
        end
        status("Conversa com " .. nm .. " terminou sem aval - tentando outro feiticeiro")
        key(Enum.KeyCode.Q, 0.08)
        task.wait(1)
    end

    ---------------- AUTO MISSAO (historia) ----------------
    -- Fonte (medida): atributo do Player "QuestBook" (JSON) = missoes abertas: q[i] = {id, s = passo, k = tipo,
    -- p = pino {a = posicao, k = "talk"/"onward", m = pessoa}, tr = trilha, rows = linhas (Count/Of/Done), w = lugar},
    -- t = missao rastreada, o = missoes oferecidas (ids). Titan.Story: Quests[id] (Giver, Steps[i] {Id, Kind,
    -- Items, Person, Where}) e People[id].Marker/Name. Conversa: aperta 1 (como voce faz) ou a opcao certa.
    -- Tipos feitos: report/talk (falar), go (ir), stay/lurk/hold/lower (esperar no ponto), residue (seguir a
    -- trilha), curse/hunt/boss (matar maldicoes), bring/search/take (coletar com E). veil/raid: ainda nao.
    local QST = {lastSig = nil, sigAt = 0, npcCache = {}, failed = {}}
    function QST.book()
        local raw = pl:GetAttribute("QuestBook")
        if type(raw) ~= "string" or raw == "" then return nil end
        local ok, b = pcall(function() return game:GetService("HttpService"):JSONDecode(raw) end)
        return ok and type(b) == "table" and b or nil
    end
    function QST.story()
        if QST.S == nil then
            local ok, st = pcall(function() return require(game:GetService("ReplicatedStorage").Titan.Story) end)
            QST.S = ok and type(st) == "table" and st or false
        end
        return QST.S or nil
    end
    function QST.stepDef(qid, sid)
        local st = QST.story()
        local q = st and st.Quests and st.Quests[qid]
        for _, s in ipairs(q and q.Steps or {}) do if s.Id == sid then return s, q end end
        return nil, q
    end
    function QST.sig(q)
        local parts = {tostring(q and q.id), tostring(q and q.s)}
        for _, r in ipairs(q and q.rows or {}) do parts[#parts+1] = tostring(r.Count) .. tostring(r.Done) end
        return table.concat(parts, "|")
    end
    function QST.vec(a)
        if type(a) == "table" and tonumber(a[1]) and tonumber(a[2]) and tonumber(a[3]) then
            return Vector3.new(tonumber(a[1]), tonumber(a[2]), tonumber(a[3]))
        end
    end
    -- NPC da historia no mundo: modelo com o nome do Marker/Name dele (People[id]), ou KaisenName igual
    function QST.npc(personId, near)
        if not personId then return nil end
        local st = QST.story()
        local P = st and st.People and st.People[personId]
        local names = {}
        if P then names[#names+1] = tostring(P.Marker or ""):lower() names[#names+1] = tostring(P.Name or ""):lower() end
        names[#names+1] = tostring(personId):lower()
        -- indice texto -> modelos (uma varredura a cada 4 s). Nao se sabe como o jogo nomeia os NPCs da
        -- historia no workspace, entao indexa tudo que pode carregar o nome: nome do Model (com ou sem Humanoid),
        -- atributos de texto curtos, ObjectText de ProximityPrompt e texto de BillboardGui (o marcador em cima).
        if not QST.idx or os.clock() - QST.idxT > 4 then
            local idx = {}
            local function add(x, m)
                x = tostring(x or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
                if x ~= "" and #x <= 40 and m then idx[x] = idx[x] or {} table.insert(idx[x], m) end
            end
            local function modelOf(o)
                local m = o:FindFirstAncestorOfClass("Model")
                while m and m.Parent and m.Parent:IsA("Model") and m.Parent ~= workspace do m = m.Parent end
                return m
            end
            local pg = pl:FindFirstChild("PlayerGui")
            local roots = {workspace}
            if pg then roots[2] = pg end
            for _, root in ipairs(roots) do
                for _, d in ipairs(root:GetDescendants()) do
                    if d:IsA("Model") and root == workspace and not Players:GetPlayerFromCharacter(d) then
                        add(d.Name, d)
                        for k, v in pairs(d:GetAttributes()) do if type(v) == "string" then add(v, d) end end
                        local h = d:FindFirstChildOfClass("Humanoid")
                        if h then add(h.DisplayName, d) end
                    elseif d:IsA("ProximityPrompt") then
                        add(d.ObjectText, modelOf(d) or d.Parent)
                    elseif d:IsA("TextLabel") and d:FindFirstAncestorOfClass("BillboardGui") then
                        local bb = d:FindFirstAncestorOfClass("BillboardGui")
                        local a = bb.Adornee or bb.Parent
                        if a and a:IsDescendantOf(workspace) then add(d.Text, modelOf(a) or a) end
                    end
                end
            end
            QST.idx, QST.idxT = idx, os.clock()
        end
        local best, bd
        local me = near or myPos()
        for _, n in ipairs(names) do
            for _, m in ipairs(n ~= "" and QST.idx[n] or {}) do
                local p = m.Parent and QST.posOf(m)
                if p and me and not Players:GetPlayerFromCharacter(m) then
                    local dd = (p - me).Magnitude
                    if not bd or dd < bd then best, bd = m, dd end
                end
            end
        end
        return best
    end
    -- id de oferta -> pessoa: se for id de pessoa (People[id]) e ela mesma; se for id de missao, o Giver
    function QST.giverOf(id)
        local st = QST.story()
        if not st or not id then return nil end
        if st.People and st.People[id] then return id end
        local qd = st.Quests and st.Quests[id]
        return qd and qd.Giver or nil
    end
    function QST.posOf(m)
        if not m then return nil end
        if m:IsA("BasePart") then return m.Position end
        if m:IsA("Model") then
            local r = m:FindFirstChild("HumanoidRootPart") or m.PrimaryPart
            if r then return r.Position end
            local ok, cf = pcall(m.GetPivot, m)
            if ok and cf then return cf.Position end
        end
        if m:IsA("Attachment") then return m.WorldPosition end
    end
    -- diagnostico: tudo no mundo/na tela que menciona a pessoa (pra medir como o jogo marca o NPC)
    function QST.dumpPerson(personId)
        if QST.dumped == personId or not writefile then return end
        QST.dumped = personId
        local out, n = {"procurando: " .. tostring(personId) .. "  (eu em " .. tostring(myPos()) .. ")"}, 0
        local w = tostring(personId):lower()
        local pg = pl:FindFirstChild("PlayerGui")
        for _, root in ipairs({workspace, pg or workspace}) do
            for _, d in ipairs(root:GetDescendants()) do
                if n > 80 then break end
                local txt = d.Name
                if d:IsA("TextLabel") or d:IsA("TextButton") then txt = txt .. " | " .. d.Text end
                if d:IsA("ProximityPrompt") then txt = txt .. " | " .. d.ObjectText .. " | " .. d.ActionText end
                for k, v in pairs(d:GetAttributes()) do txt = txt .. " | " .. k .. "=" .. tostring(v) end
                if txt:lower():find(w, 1, true) then
                    n = n + 1
                    out[#out+1] = d.ClassName .. "  " .. d:GetFullName() .. "  pos=" .. tostring(QST.posOf(d) or QST.posOf(d:FindFirstAncestorOfClass("Model"))) .. "  :: " .. txt:sub(1, 200)
                end
            end
        end
        pcall(writefile, "GameDump_" .. game.PlaceId .. "/npc_" .. tostring(personId) .. ".txt", table.concat(out, "\n"))
    end
    -- conversa: abre pelo prompt da pessoa e aperta a opcao certa (aceitar/entregar) ou 1
    function QST.talk(m, pos, q)
        local at = QST.posOf(m) or pos
        if m and not m:IsA("Model") then m = m:FindFirstAncestorOfClass("Model") or m.Parent end
        if not at then return false end
        local me = myPos()
        if me and (me - at).Magnitude > 12 then
            travel(at + Vector3.new(0, 3, 0))
            stopFly()
        end
        walkTo(at, 3)
        local pp, pd
        for _, o in ipairs((m or workspace):GetDescendants()) do
            if o:IsA("ProximityPrompt") and o.Enabled then
                local p = promptWorldPos(o)
                local d = p and (p - at).Magnitude
                if d and d < 14 and (not pd or d < pd) then pp, pd = o, d end
            end
        end
        if pp and fireproximityprompt then pcall(fireproximityprompt, pp) else key(Enum.KeyCode.E, 0.1) end
        task.wait(1)
        local before = QST.sig(q)
        -- vai ate o fim da conversa: opcao numerada (aceitar/entregar ou 1), "proximo" com E; para quando
        -- a caixa some (2 leituras seguidas sem dialogo). So depois olha se a missao andou.
        local empty, talked = 0, false
        for i = 1, 30 do
            if not (alive and running) then return false end
            local what, k, list = VCH.advance({"i'll", "here you go", "take", "sure", "yes"})
            status(string.format("Missao: conversando - %s%s", what == "choice" and ("tecla " .. k) or what == "next" and "E (proximo)" or "fim da conversa",
                (list and #list > 0) and (" | " .. list[1].text:sub(1, 30)) or ""))
            if what == "none" then
                empty = empty + 1
                if i == 1 and writefile then
                    -- diagnostico: o que esta visivel na tela quando nao reconheco o dialogo
                    local out = {}
                    for _, t in ipairs(pl.PlayerGui:GetDescendants()) do
                        if (t:IsA("TextLabel") or t:IsA("TextButton")) and t.Text ~= "" and guiShown(t) then
                            out[#out+1] = string.format("%s | %q | pos=%d,%d tam=%d,%d", t:GetFullName(), t.Text:sub(1, 60),
                                t.AbsolutePosition.X, t.AbsolutePosition.Y, t.AbsoluteSize.X, t.AbsoluteSize.Y)
                        end
                    end
                    pcall(writefile, "GameDump_" .. game.PlaceId .. "/dialogo_tela.txt", table.concat(out, "\n"))
                end
                if empty >= 2 then break end
            else
                empty, talked = 0, true
            end
            task.wait(0.9)
        end
        local b2 = QST.book()
        if b2 and q then
            for _, q2 in ipairs(b2.q or {}) do
                if q2.id == q.id and QST.sig(q2) == before then return false end
            end
            return true
        elseif b2 and not q then
            return #(b2.q or {}) > 0
        end
        if not talked then key(Enum.KeyCode.Q, 0.08) end
        return false
    end
    -- coleta: prompt com o nome do item (ou de coleta) mais perto; pega com E
    function QST.collect(def, pos, rad, qid)
        -- SO o que a missao pede: o texto do prompt do passo (Story: Prompt = "Take the parcels"), o que se
        -- carrega (Carry = "bag"), os itens (Items/Takes) e os substantivos do Prompt/Row ("parcels" -> "parcel").
        -- Coletavel generico (bambu, cogumelo...) so entra se o passo nao diz nada disso, e so colado no pino.
        local itemWords = {}
        local STOP = {take = 1, pick = 1, grab = 1, lift = 1, find = 1, bring = 1, search = 1, collect = 1, gather = 1,
            the = 1, some = 1, from = 1, with = 1, your = 1, their = 1, back = 1, into = 1, them = 1, this = 1, that = 1}
        if def and def.Prompt then itemWords[#itemWords+1] = tostring(def.Prompt):lower() end
        if def and def.Carry then itemWords[#itemWords+1] = tostring(def.Carry):lower() end
        for _, src in ipairs({def and def.Prompt, def and def.Row}) do
            for w in tostring(src or ""):lower():gmatch("[a-z]+") do
                if #w > 3 and not STOP[w] and not (QST.story() and QST.story().People and QST.story().People[w:gsub("s$", "")]) then
                    itemWords[#itemWords+1] = w
                    if w:sub(-1) == "s" then itemWords[#itemWords+1] = w:sub(1, -2) end
                end
            end
        end
        for _, it in ipairs(def and def.Items or def and def.Takes or {}) do
            itemWords[#itemWords+1] = tostring(it.Name or ""):lower()
            for w in tostring(it.Id or ""):lower():gmatch("[a-z]+") do if #w > 3 then itemWords[#itemWords+1] = w end end
        end
        local specific = #itemWords > 0
        -- o jogo traduz os textos pro portugues (a missao mostra "Cogumelos"/"Ervas"): inclui a traducao
        local PT = {mushroom = "cogumelo", herb = "erva", wood = "madeira", stone = "pedra", ice = "gelo", flower = "flor", leaves = "folha"}
        for i = 1, #itemWords do
            for en, pt in pairs(PT) do if itemWords[i]:find(en, 1, true) then itemWords[#itemWords+1] = pt end end
        end
        local me = myPos(); if not me then return false end
        local center = pos or me
        local best, bp, bd
        local all = workspace:GetDescendants()
        for pass = 1, (specific or not pos) and 1 or 2 do
        local words = pass == 1 and itemWords or {"pick", "gather", "collect", "colet", "pegar", "search", "procurar"}
        local lim = pass == 1 and (rad or 900) or 60
        for _, o in ipairs(all) do
            if o:IsA("ProximityPrompt") and o.Enabled and not (QST.failed[o] and os.clock() < QST.failed[o]) then
                local par = o.Parent
                local t = ((o.ActionText or "") .. " " .. (o.ObjectText or "") .. " " .. (par and par.Name or "")):lower()
                if par then
                    for k, v in pairs(par:GetAttributes()) do t = t .. " " .. tostring(k):lower() .. "=" .. tostring(v):lower() end
                    local pm = par:FindFirstAncestorOfClass("Model")
                    if pm then t = t .. " " .. pm.Name:lower() end
                end
                local hit = false
                for _, w in ipairs(words) do if w ~= "" and t:find(w, 1, true) then hit = true break end end
                local p = hit and promptWorldPos(o)
                if p and (p - center).Magnitude < lim then
                    local d = (p - me).Magnitude
                    if not bd or d < bd then best, bp, bd = o, p, d end
                end
            end
        end
        if best then break end
        end
        if not best then return false end
        QST.failed[best] = os.clock() + 20
        status("Missao: coletando " .. tostring(best.ObjectText ~= "" and best.ObjectText or best.ActionText))
        if bd > 12 then travel(bp + Vector3.new(0, 3, 0)) end
        stopFly()
        walkTo(bp, 3)
        pcall(function() best.RequiresLineOfSight = false end)
        if fireproximityprompt then pcall(fireproximityprompt, best) end
        pcall(function() VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game) end)
        task.wait((best.HoldDuration or 0) + 0.2)
        pcall(function() VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game) end)
        task.wait(0.5)
        return true
    end
    -- maldicoes vivas perto de um ponto (ou de voce)
    function QST.curse(pos, rad)
        local ents = entities(); local me = myPos()
        if not ents or not me then return nil end
        local center = pos or me
        local best, bd
        for _, m in ipairs(ents:GetChildren()) do
            if m:IsA("Model") and m:GetAttribute("Faction") == "Curse" then
                local h = m:FindFirstChildOfClass("Humanoid")
                local r = m:FindFirstChild("HumanoidRootPart")
                if h and r and h.Health > 0 and (r.Position - center).Magnitude < (rad or 300) then
                    local d = (r.Position - me).Magnitude
                    if not bd or d < bd then best, bd = m, d end
                end
            end
        end
        return best
    end
    function QST.step()
        local h = hum()
        if not h or h.Health <= 0 then status("Morto - esperando renascer") stopFly() task.wait(1) return end
        if needEscape() then escapeAndHeal() return end
        -- conversa aberta na tela (ex.: recompensa com "E PROXIMO"): termina ela antes de qualquer coisa
        if VCH.advance({"i'll", "here you go", "take", "sure", "yes"}) ~= "none" then
            status("Missao: terminando a conversa aberta")
            task.wait(0.9)
            return
        end
        local book = QST.book()
        local list = book and book.q or {}
        -- sem missao: procura quem oferece (lista "o") carregado perto e aceita
        if #list == 0 then
            local st = QST.story()
            -- 1) ofertas do guia ("AROUND YOU" na tela): GuideNext tem entradas "questoffer_<id>", as vezes com Pin
            local okG, guide = pcall(function()
                return game:GetService("HttpService"):JSONDecode(tostring(pl:GetAttribute("GuideNext") or "[]"))
            end)
            for _, g in ipairs(okG and type(guide) == "table" and guide or {}) do
                local gid = tostring(g.Id or "")
                if gid:sub(1, 11) == "questoffer_" and not (QST.skip and QST.skip[gid] and os.clock() < QST.skip[gid]) then
                    -- medido (missao_Px_demonvx.txt): "questoffer_nao" -> o sufixo e o id da PESSOA (People.nao),
                    -- nao o da missao (a missao dela e Quests.late, Giver = "nao")
                    local qid = gid:sub(12)
                    local who = QST.giverOf(qid)
                    local pin = QST.vec(g.Pin)
                    local m = QST.npc(who, pin)
                    if not m and pin then
                        -- ninguem com o nome certo: o NPC mais perto do pino
                        local bd
                        for _, d in ipairs(workspace:GetDescendants()) do
                            if d:IsA("Humanoid") and d.Parent and not Players:GetPlayerFromCharacter(d.Parent) then
                                local r = d.Parent:FindFirstChild("HumanoidRootPart")
                                local dd = r and (r.Position - pin).Magnitude
                                if dd and dd < 25 and (not bd or dd < bd) then m, bd = d.Parent, dd end
                            end
                        end
                    end
                    if m or pin then
                        QST.search = nil
                        status("Missao: indo pegar a oferta '" .. tostring(g.Text or qid) .. "'")
                        QST.skip = QST.skip or {}
                        if not QST.talk(m, pin, nil) then QST.skip[gid] = os.clock() + 120 end
                        return
                    end
                    QST.firstOffer = QST.firstOffer or {who = who, text = g.Text}
                end
            end
            -- 2) lista "o" do QuestBook (ids de pessoas ou de missoes): quem estiver carregado perto
            for _, id in ipairs(book and book.o or {}) do
                local who = QST.giverOf(id)
                local m = who and QST.npc(who)
                if m then
                    QST.search = nil
                    status("Missao: indo pegar a missao de " .. tostring(who))
                    QST.talk(m, nil, nil)
                    return
                end
            end
            -- 3) ninguem carregado: o jogo so carrega NPC perto de voce (streaming). Voa em espiral em volta de
            -- onde comecou (ate ~700 studs) procurando quem oferece; depois de uma volta completa, para e avisa.
            local fo = QST.firstOffer
            QST.firstOffer = nil
            if fo and fo.who then
                QST.dumpPerson(fo.who)
                local me = myPos()
                if me then
                    QST.search = QST.search or {c = me, i = 0}
                    local sr = QST.search
                    sr.i = sr.i + 1
                    if sr.i <= 36 then
                        local rad = 120 + math.floor((sr.i - 1) / 8) * 150
                        local a = (sr.i % 8) * math.pi / 4
                        local p = sr.c + Vector3.new(math.cos(a) * rad, 0, math.sin(a) * rad)
                        status(string.format("Missao: procurando %s (%s) - ponto %d/36, raio %d", tostring(fo.who), tostring(fo.text or ""), sr.i, rad))
                        travel(Vector3.new(p.X, math.max(sr.c.Y, p.Y) + 40, p.Z))
                        task.wait(1.5)   -- tempo pro jogo carregar os NPCs do lugar
                        return
                    end
                    status("Missao: nao achei " .. tostring(fo.who) .. " em 700 studs - va pra outra area e ligue de novo (salvei npc_" .. tostring(fo.who) .. ".txt)")
                    QST.search = nil
                    running = false
                    return
                end
            end
            -- diagnostico: grava o guia e o QuestBook pra medir quando nada bate
            pcall(function()
                writefile("GameDump_" .. game.PlaceId .. "/missao_" .. pl.Name .. ".txt",
                    "GuideNext=" .. tostring(pl:GetAttribute("GuideNext")) .. "\n\nQuestBook=" .. tostring(pl:GetAttribute("QuestBook")))
            end)
            status("Missao: nenhuma ativa e ninguem com missao carregado perto (" .. #(book and book.o or {}) .. " oferecidas) - salvei missao_" .. pl.Name .. ".txt")
            task.wait(3)
            return
        end
        -- missao rastreada primeiro; missao parada ha 5 min fica de lado por 10 min (se houver outra)
        QST.skip = QST.skip or {}
        local q
        for _, x in ipairs(list) do
            if book.t and x.id == book.t and not (QST.skip[x.id] and os.clock() < QST.skip[x.id]) then q = x break end
        end
        if not q then
            for _, x in ipairs(list) do
                if not (QST.skip[x.id] and os.clock() < QST.skip[x.id]) then q = x break end
            end
        end
        q = q or list[1]
        local sig = QST.sig(q)
        if sig ~= QST.lastSig then QST.lastSig, QST.sigAt = sig, os.clock() end
        if os.clock() - QST.sigAt > 300 and #list > 1 then
            QST.skip[q.id] = os.clock() + 600
            QST.sigAt = os.clock()
            status("Missao '" .. tostring(q.ti or q.id) .. "' parada ha 5 min - tentando outra")
            return
        end
        local def = QST.stepDef(q.id, q.s)
        local kind = tostring((def and def.Kind) or q.k or ""):lower()
        local pin = q.p or {}
        local pos = QST.vec(pin.a)
        local title = tostring(q.ti or q.id)
        local me = myPos() or pos or Vector3.zero
        if kind == "report" or kind == "talk" or pin.k == "talk" then
            local who = pin.m or (def and def.Person)
            local m = QST.npc(who, pos)
            status("Missao " .. title .. ": falar com " .. tostring(pin.n or who))
            if not m and not pos then status("Missao " .. title .. ": nao sei onde esta " .. tostring(who)) task.wait(3) return end
            QST.talk(m, pos, q)
        elseif kind == "bring" or kind == "search" or kind == "take" then
            -- prioridade = o pino da missao: vai pra la ANTES de procurar (e la que o item da missao aparece)
            if pos and (me - pos).Magnitude > 60 then
                status("Missao " .. title .. ": indo pro lugar da missao (" .. tostring(def and def.Row or q.w or "") .. ")")
                travel(pos + Vector3.new(0, 3, 0))
                stopFly()
                task.wait(0.8)
                return
            end
            if not QST.collect(def, pos, pos and 120 or 900) then
                status("Missao " .. title .. ": nao achei '" .. tostring(def and (def.Prompt or def.Row) or "?") .. "' aqui - salvei prompts_missao.txt")
                if writefile and pos and QST.dumpedPin ~= tostring(pos) then
                    QST.dumpedPin = tostring(pos)
                    local out = {"passo: " .. tostring(q.id) .. "/" .. tostring(q.s) .. "  pino " .. tostring(pos)}
                    for _, o in ipairs(workspace:GetDescendants()) do
                        if o:IsA("ProximityPrompt") then
                            local p = promptWorldPos(o)
                            if p and (p - pos).Magnitude < 150 then
                                out[#out+1] = string.format("%s | acao=%q obj=%q on=%s dist=%d", o:GetFullName(), o.ActionText, o.ObjectText, tostring(o.Enabled), (p - pos).Magnitude)
                            end
                        end
                    end
                    pcall(writefile, "GameDump_" .. game.PlaceId .. "/prompts_missao.txt", table.concat(out, "\n"))
                end
                task.wait(2)
            end
        elseif kind == "curse" or kind == "hunt" or kind == "boss" then
            local foe = QST.curse(pos, pos and 300 or 2000)
            if foe then
                raidAttack(foe)
            elseif pos and (me - pos).Magnitude > 40 then
                status("Missao " .. title .. ": indo ate as maldicoes")
                travel(pos + Vector3.new(0, 3, 0))
            else
                status("Missao " .. title .. ": esperando maldicao aparecer")
                ensureFly() hover() task.wait(1)
            end
        elseif kind == "residue" or q.tr then
            for _, a in ipairs(q.tr or {}) do
                if not (alive and running) then return end
                local p = QST.vec(a)
                if p then status("Missao " .. title .. ": seguindo a trilha") travel(p + Vector3.new(0, 3, 0)) end
            end
            if pos then travel(pos + Vector3.new(0, 3, 0)) end
            stopFly()
            local foe = QST.curse(myPos(), 120)
            if foe then raidAttack(foe) else task.wait(1.5) end
        elseif kind == "go" or kind == "stay" or kind == "lurk" or kind == "hold" or kind == "lower" or pin.k == "onward" then
            if pos and (me - pos).Magnitude > 12 then
                status("Missao " .. title .. ": indo ao ponto")
                travel(pos + Vector3.new(0, 3, 0))
                stopFly()
                walkTo(pos, 3)
            else
                local foe = QST.curse(myPos(), 90)
                if foe then raidAttack(foe) else
                    status("Missao " .. title .. ": esperando no ponto (" .. kind .. ")")
                    stopFly() task.wait(1.5)
                end
            end
        else
            status("Missao " .. title .. ": passo '" .. kind .. "' ainda nao automatizado - faca na mao")
            task.wait(4)
        end
    end

    ---------------- AUTO COLLECT MATERIALS ----------------
    -- Medido nos modulos do jogo (dump 2026-12-19, PlaceId 92364864530407):
    --   ids: Titan.Items (Kind = "Material"). Onde/como: Titan.Crafting.From e as falas de Titan.Story:
    --   wood "Knock a tree down" | stone "break boulders for stone [E]" | wild_mushroom/herbs "Pick them [E]"
    --   bamboo_pole "Cut bamboo in the groves" | iron_ore "The ore piles in the Old Mine" | ice_shard "Chip the ice
    --   off the frozen river [E]". Arvores/bambus: caminhos e posicoes em Utilities.Visuals.TreeSway.
    -- NAO MEDIDO: nomes dos prompts/modelos de pedra, erva, cogumelo, minerio e gelo; dano pra derrubar arvore; tempo
    -- de renascer; formato do InventoryEvent. Por isso: acha por texto/nome/tag em runtime, testa os metodos do
    -- material na ordem abaixo, guarda o que deu certo e grava o que viu em materiais_<conta>.txt.
    -- "prompt" = ProximityPrompt do proprio recurso; "m1" = combo + pesado com a arma; "fist" = guarda a arma de fogo e
    -- bate no soco; "skill" = skill 1 (so com Skills ligado).
    local MAT = {
        ORDER = {"wood", "stone", "wild_mushroom", "herbs", "bamboo_pole", "iron_ore", "ice_shard"},
        DEF = {
            wood = {pt = "Madeira", en = "Wood", verb = {"cortando", "chopping"}, how = {"m1", "fist", "skill", "prompt"},
                text = {"wood", "firewood", "madeira", "lenha"}, names = {"tree", "conifer"}, model = true},
            stone = {pt = "Pedra", en = "Stone", verb = {"quebrando", "breaking"}, how = {"prompt", "m1", "fist", "skill"},
                text = {"boulder", "boulders", "stone", "rock", "pedra", "pedregulho", "rocha"}, names = {"boulder", "boulders"}},
            wild_mushroom = {pt = "Cogumelo Selvagem", en = "Wild Mushroom", verb = {"colhendo", "picking"}, how = {"prompt"},
                text = {"mushroom", "mushrooms", "cogumelo", "cogumelos"}, names = {"mushroom", "mushrooms"}},
            herbs = {pt = "Ervas", en = "Herbs", verb = {"colhendo", "picking"}, how = {"prompt"},
                text = {"herb", "herbs", "weed", "weeds", "flower", "flowers", "wildflower", "wildflowers", "erva", "ervas", "flor", "flores"},
                names = {"herb", "herbs", "weed", "weeds", "wildflower", "wildflowers"}},
            bamboo_pole = {pt = "Bambu", en = "Bamboo Pole", verb = {"cortando", "cutting"}, how = {"prompt", "m1", "fist", "skill"},
                text = {"bamboo", "bambu"}, names = {"bamboo", "bamboostraight"}, part = true},
            iron_ore = {pt = "Minerio de Ferro", en = "Iron Ore", verb = {"minerando", "mining"}, how = {"prompt", "m1", "fist"},
                text = {"ore", "iron", "minerio", "minério", "ferro"}, names = {"ore", "ores"}},
            ice_shard = {pt = "Lasca de Gelo", en = "Ice Shard", verb = {"quebrando", "chipping"}, how = {"prompt", "m1", "fist"},
                text = {"ice", "gelo"}, names = {"ice"}},
        },
        -- prompt com uma destas palavras nunca e coleta (a arvore caida tem um "segurar E" pra ERGUER e arremessar)
        BAN = {"throw", "lift", "carry", "challenge", "kneel", "talk", "look", "read", "open", "sit", "buy", "sell", "shop", "enter", "leave",
            "give", "place", "light", "offer", "pray", "use", "examine", "inspect", "search", "touch", "knock", "fish", "cook", "rest", "sleep", "drink", "eat",
            "mist", "seal", "remnant", "craft", "forge", "pass", "arremessar", "erguer", "falar", "ler", "abrir", "comprar", "entrar", "selo"},
        -- material achado so pelo NOME do objeto: a acao do prompt tem que ser de coleta
        ACT = {"pick", "gather", "harvest", "chip", "mine", "break", "cut", "chop", "collect", "smash", "dig", "forage",
            "colher", "quebrar", "cortar", "minerar", "coletar", "pegar", "lascar"},
        -- cenario de cidade/propriedade (gente perto) e coisas que so tem o nome parecido
        SKIP_IN = {Town = true, Estate = true, School = true, AbandonedSchool = true, Fences = true, BackGardens = true, Gardens = true, Entities = true},
        SKIP_NAME = {stump = true, sapling = true, leaves = true, leaf = true, fence = true, house = true, lantern = true},
        -- regioes pra procurar quando nao ha nada carregado perto. Bosques/bambuzais: arvores reais do dump (fora das
        -- areas de Mamute). Mina: Titan.Story QK.Anchors (entrada e Black Market) e o
        -- portao do Jogo gravado no config. Pedreira: arvore do dump. Rio: Titan.Regions[14] (so X/Z; o Y e o do santuario
        -- northtrail e serve so pra passar por cima). O lago congelado fica por ultimo (area do Ice Serpent).
        SEEDS = {
            woods = {{-1005, 24, 37}, {-507, 27, 4}, {-1974, 22, -478}, {510, 0, 493}, {-489, 26, 529}, {977, 0, 1507}, {-30, -1, 465},
                {-4, 0, 2027}, {-35, 30, -538}, {-503, 23, -466}, {-477, 0, 1474}, {536, 0, 2001}, {-953, 14, 414}, {-2987, 23, 411}, {-2996, 23, -145}, {36, 2, 2381}},
            bamboo_pole = {{-212, 11, 700}, {-174, 14, 803}, {-47, 38, 338}, {-9, 12, 847}, {148, 42, 240}, {340, 12, 560}, {441, 12, 730}},
            iron_ore = {{705, 23.8, -2215, land = true}, {850, 28.4, -2396, land = true}, {538, 24.6, -2490, land = true}},
            ice_shard = {{275, 40, -1200}, {275, 40, -1600}, {435, 40, -2000}, {300, 40, -2350}, {310, 40, -2900}},
        },
        WORLD = {x1 = -3900, x2 = 2100, z1 = -3200, z2 = 3100, y1 = -300, y2 = 1000},   -- Titan.Regions[1], [3] e [7]
        MINE = {x1 = 430, x2 = 1090, z1 = -2500, z2 = -2214, y1 = -20, y2 = 84},        -- Titan.Regions[13]
        QUARRY = {1607, 137, -448},
        names = {}, base = setmetatable({}, {__mode = "k"}), badName = {},
        cache = nil, cacheT = 0, cachePos = nil,
        spent = {}, wait = {}, fails = {}, seedWait = {}, how = {}, pause = {}, resp = {}, ev = {}, total = {}, raw = {},
        cur = nil, state = "off",
    }
    -- pedra: "Outside Kagenuma" (Titan.Story) = os mesmos bosques, mais a Old Quarry
    MAT.SEEDS.stone = {MAT.QUARRY}
    for _, s in ipairs(MAT.SEEDS.woods) do table.insert(MAT.SEEDS.stone, s) end
    env.KAGE_MAT = env.KAGE_MAT or {got = {}, sure = {}}   -- a contagem sobrevive a reexecucao do hub no mesmo servidor
    function MAT.t(pt, en) return S.lang == "pt" and pt or en end
    function MAT.label(id) local d = MAT.DEF[id] return MAT.t(d.pt, d.en) end
    -- uma configuracao por conta (as contas dividem o arquivo): S.mat[<conta>] = {all, sel, prio, goal}
    function MAT.cfg()
        if type(S.mat) ~= "table" then S.mat = {} end
        local c = S.mat[pl.Name]
        if type(c) ~= "table" then c = {} S.mat[pl.Name] = c end
        for _, k in ipairs({"sel", "prio", "goal"}) do if type(c[k]) ~= "table" then c[k] = {} end end
        return c
    end
    function MAT.goal(id) return tonumber(MAT.cfg().goal[id]) or 0 end
    function MAT.prio(id) return tonumber(MAT.cfg().prio[id]) or 5 end
    function MAT.got(id) return env.KAGE_MAT.got[id] or 0 end
    function MAT.selected(id) local c = MAT.cfg() return c.all == true or c.sel[id] == true end
    function MAT.wanted(id)
        if not MAT.selected(id) then return false end
        local g = MAT.goal(id)
        return g <= 0 or MAT.got(id) < g
    end
    -- arma na mao e de fogo? (isGun() obedece a opcao "Atirar do alto", que vale pras duas contas)
    function MAT.gun()
        local w = (tostring(char() and char():GetAttribute("Weapon") or "") .. " " .. tostring(pl:GetAttribute("WeaponItem") or "")):lower()
        for _, k in ipairs({"pistol", "gun", "glock", "bow", "rifle", "revolver"}) do if w:find(k, 1, true) then return true end end
        return false
    end
    function MAT.on() return alive and running and mode == "mat" end

    ---- logica pura (sem o jogo)
    function MAT.tokens(s)
        local out = {}
        for w in (tostring(s or ""):gsub("(%l)(%u)", "%1 %2")):lower():gmatch("[%a\128-\255]+") do out[w] = true end
        return out
    end
    function MAT.hasAny(tok, list)
        for _, w in ipairs(list) do if tok[w] then return true end end
        return false
    end
    function MAT.byWords(tok, field)
        for _, id in ipairs(MAT.ORDER) do if MAT.hasAny(tok, MAT.DEF[id][field]) then return id end end
    end
    -- que material um prompt da: texto = ActionText + ObjectText; chain = nomes do objeto e dos pais
    function MAT.classifyPrompt(text, chain)
        local tt = MAT.tokens(text)
        if MAT.hasAny(tt, MAT.BAN) then return nil end
        local id = MAT.byWords(tt, "text")
        if id then return id end
        if not MAT.hasAny(tt, MAT.ACT) then return nil end
        for _, n in ipairs(chain) do
            id = MAT.byWords(MAT.tokens(n), "text") or MAT.byWords(MAT.tokens(n), "names")
            if id then return id end
        end
    end
    function MAT.classifyName(name)
        local c = MAT.names[name]
        if c == nil then
            local tok = MAT.tokens(name)
            c = MAT.byWords(tok, "names") or false
            for w in pairs(tok) do if MAT.SKIP_NAME[w] then c = false end end
            MAT.names[name] = c
        end
        return c or nil
    end
    function MAT.inBox(p, b) return p.X >= b.x1 and p.X <= b.x2 and p.Z >= b.z1 and p.Z <= b.z2 and p.Y >= b.y1 and p.Y <= b.y2 end
    function MAT.key(id, p) return string.format("%s:%d:%d:%d", id, math.floor(p.X / 4 + 0.5), math.floor(p.Y / 8 + 0.5), math.floor(p.Z / 4 + 0.5)) end
    function MAT.backoff(n) return math.min(60 * 2 ^ (n - 1), 900) end
    -- prioridade primeiro (1 = antes), depois o mais perto
    function MAT.pick(list, me, ok)
        local best, bp, bd
        for _, n in ipairs(list) do
            local p, d = MAT.prio(n.id), (n.pos - me).Magnitude
            if (not best or p < bp or (p == bp and d < bd)) and ok(n) then best, bp, bd = n, p, d end
        end
        return best, bd
    end
    -- metodos do material: o que ja funcionou primeiro; o que falhou 4x sem nenhum acerto sai da lista
    function MAT.methods(id)
        local h, out = MAT.how[id] or {}, {}
        for i, m in ipairs(MAT.DEF[id].how) do
            local r = h[m] or {ok = 0, bad = 0}
            if (r.ok > 0 or r.bad < 4) and (m ~= "skill" or USE_SKILLS) and (m ~= "fist" or MAT.gun()) then out[#out+1] = {m = m, ok = r.ok, i = i} end
        end
        table.sort(out, function(a, b) if a.ok ~= b.ok then return a.ok > b.ok end return a.i < b.i end)
        return out
    end
    function MAT.learn(id, m, ok)
        MAT.how[id] = MAT.how[id] or {}
        local r = MAT.how[id][m] or {ok = 0, bad = 0}
        MAT.how[id][m] = r
        if ok then
            r.ok, r.bad = r.ok + 1, 0
            if r.ok == 1 and API.history then API.history("Materiais: " .. id .. " coletado com '" .. m .. "'") end
        else r.bad = r.bad + 1 end
    end
    -- procura ids de material num pacote do servidor. Devolve {id = quantidade} e quantos ids diferentes ele lista
    -- (3 ou mais = lista do inventario; menos = aviso de um item, e ai a quantidade nao e confiavel)
    function MAT.readPacket(v, st, depth)
        st = st or {found = {}, ids = {}, distinct = 0, n = 0}
        depth = depth or 0
        if type(v) == "string" and #v < 200000 and (v:sub(1, 1) == "{" or v:sub(1, 1) == "[") then
            local ok, d = pcall(function() return Http2:JSONDecode(v) end)
            v = ok and d or nil
        end
        if type(v) ~= "table" or depth > 6 then return st.found, st.distinct end
        local function seen(id, q)
            if not st.ids[id] then st.ids[id] = true st.distinct = st.distinct + 1 end
            if MAT.DEF[id] then st.found[id] = (st.found[id] or 0) + q end
        end
        local id = v.Id or v.id or v.Item or v.item
        if type(id) == "string" then
            local q
            for _, k in ipairs({"Count", "count", "N", "n", "Amount", "amount", "Qty", "Quantity"}) do q = q or tonumber(v[k]) end
            seen(id, q or 1)
        end
        for k, x in pairs(v) do
            st.n = st.n + 1
            if st.n > 4000 then break end
            if type(k) == "string" and MAT.DEF[k] and type(x) == "number" then seen(k, x)
            elseif type(k) == "number" and type(x) == "string" and MAT.DEF[x] then
                seen(x, type(v[k + 1]) == "number" and v[k + 1] or 1)
            elseif type(x) == "table" or type(x) == "string" then MAT.readPacket(x, st, depth + 1) end
        end
        return st.found, st.distinct
    end
    -- texto de aviso na tela que e SO o nome do item com numero/sinal ("+2 Wood", "Herbs x3"); "+N" = ganho exato
    function MAT.readToast(text)
        local s = tostring(text or ""):gsub("<[^>]->", ""):lower()
        if #s > 40 or not s:find("[%d%+]") then return nil end   -- so o nome, sem numero, pode ser lista de missao/loja
        local plus = tonumber(s:match("%+%s*(%d+)"))
        local bare = s:gsub("%s*x%s*%d+", ""):gsub("%d+%s*x%s*", ""):gsub("[%d%+%(%)]", ""):gsub("^%s+", ""):gsub("%s+$", "")
        for id, d in pairs(MAT.DEF) do
            if bare == d.en:lower() or bare == id:gsub("_", " ") or (id == "bamboo_pole" and bare == "bamboo") then return id, plus or 1 end
        end
    end

    ---- confirmacao da coleta: pacotes do inventario e aviso na tela (so escuta, nao chama nenhum remote)
    function MAT.evidence(id, n, src) MAT.ev[id] = {t = os.clock(), n = math.max(n, 1), src = src} end
    function MAT.onPacket(name, ...)
        local args = {...}
        local found, distinct = MAT.readPacket(args)
        if next(found) == nil and distinct < 3 then return end
        if MAT.on() and #MAT.raw < 40 then
            local ok, js = pcall(function() return Http2:JSONEncode(args) end)
            MAT.raw[#MAT.raw+1] = os.date("%H:%M:%S") .. " " .. name .. " " .. (ok and js:sub(1, 1500) or "(nao serializavel)")
        end
        for _, id in ipairs(MAT.ORDER) do
            local q = found[id]
            if distinct >= 3 then
                local tk = name .. id   -- por remote: uma lista de outra coisa nao zera o total do inventario
                local old = MAT.total[tk]
                MAT.total[tk] = q or 0
                if old and (q or 0) > old then MAT.evidence(id, q - old, "inventario") end
            elseif q then MAT.evidence(id, 1, "inventario") end
        end
    end
    do
        local rem = game:GetService("ReplicatedStorage").Titan.Remotes
        for _, nm in ipairs({"InventoryEvent", "Belongings", "ProfileChanged", "PickupEvent"}) do
            local r = rem:FindFirstChild(nm)
            if r and r:IsA("RemoteEvent") then
                C(r.OnClientEvent:Connect(function(...) if MAT.on() or nm == "InventoryEvent" or nm == "Belongings" then pcall(MAT.onPacket, nm, ...) end end))
            end
        end
        local pg = pl:FindFirstChild("PlayerGui")
        if pg then
            C(pg.DescendantAdded:Connect(function(o)
                if not (MAT.on() and o:IsA("TextLabel")) or pl:GetAttribute("InventoryOpen") == true then return end
                task.delay(0.1, function()
                    local id, n = MAT.readToast(o.Text)
                    if id and not (MAT.ev[id] and os.clock() - MAT.ev[id].t < 1) then MAT.evidence(id, n, "tela") end
                end)
            end))
        end
    end

    ---- recursos no mapa
    -- atributo que diz que o recurso esta esgotado/caido, seja qual for o nome exato que o jogo usa
    function MAT.usedUp(o)
        for k, v in pairs(o:GetAttributes()) do
            if v == true then
                local tk = MAT.tokens(k)
                if not tk.can and not tk.no and MAT.hasAny(tk, {"cut", "fallen", "felled", "down", "broken", "gone", "empty", "taken", "depleted", "harvested", "picked"}) then return true end
            end
        end
        return false
    end
    function MAT.main(o)
        if o:IsA("BasePart") then return o end
        local best, bv2
        for _, p in ipairs(o:GetDescendants()) do
            if p:IsA("BasePart") then
                local vol = p.Size.X * p.Size.Y * p.Size.Z
                if not bv2 or vol > bv2 then best, bv2 = p, vol end
            end
        end
        return best
    end
    -- disponivel agora? prompt: ligado. Objeto: no lugar, em pe e visivel (compara com a 1a vez que foi visto)
    function MAT.alive(n)
        local o = n.o
        if not o.Parent or not o:IsDescendantOf(workspace) then return false end
        if n.kind == "prompt" then return o.Enabled and not MAT.usedUp(o.Parent) end
        if MAT.usedUp(o) then return false end
        local b = MAT.base[o]
        if not b or not b.part.Parent then
            local p = MAT.main(o)
            if not p then return false end
            b = {part = p, cf = p.CFrame}
            MAT.base[o] = b
        end
        if b.part.Transparency >= 0.95 then return false end
        local rel = b.cf:ToObjectSpace(b.part.CFrame)
        -- o vento do jogo (TreeSway) balanca pouco; caida = virou mais de ~30 graus ou saiu do lugar
        local _, ang = rel:ToAxisAngle()
        return rel.Position.Magnitude < 8 and math.abs(ang) < 0.5
    end
    function MAT.scan()
        local out, seen, n = {}, {}, 0
        local function add(o, id, kind, pos)
            if seen[o] or not pos or not MAT.inBox(pos, MAT.WORLD) then return end
            -- area de Mamute: ficar la dentro chama o mamute. So o gelo (lago) entra
            if id ~= "ice_shard" then
                for _, mp in ipairs(MAMMOTH_PLACES) do
                    local b = mp.box
                    if pos.X >= b[1] and pos.X <= b[2] and pos.Z >= b[3] and pos.Z <= b[4] then return end
                end
            end
            seen[o] = true
            out[#out+1] = {o = o, id = id, kind = kind, pos = pos, key = MAT.key(id, pos)}
        end
        local function object(o, id)
            local d = MAT.DEF[id]
            if (d.model and not o:IsA("Model")) or (d.part and not o:IsA("BasePart")) or (MAT.badName[o.Name] or 0) >= 3 then return end
            if not d.part and o.Parent:IsA("Model") and MAT.classifyName(o.Parent.Name) == id then return end   -- pedaco do mesmo recurso
            if o:IsA("Model") and o:FindFirstChildOfClass("Humanoid") then return end
            local a = o.Parent
            while a and a ~= workspace do
                if MAT.SKIP_IN[a.Name] then return end
                a = a.Parent
            end
            local ok, p = pcall(function() return o:IsA("Model") and o:GetPivot().Position or o.Position end)
            if ok then add(o, id, "object", p) end
        end
        for _, o in ipairs(workspace:GetDescendants()) do
            n = n + 1
            if n % 6000 == 0 then
                task.wait()
                if not MAT.on() then return nil end
            end
            if o.Parent then
                if o:IsA("ProximityPrompt") then
                    local chain, a = {}, o.Parent
                    while a and a ~= workspace and #chain < 4 do chain[#chain+1] = a.Name a = a.Parent end
                    local text = (o.ActionText or "") .. " " .. (o.ObjectText or "")
                    local id = MAT.classifyPrompt(text, chain)
                    if not id and not MAT.hasAny(MAT.tokens(text), MAT.BAN) then   -- atributo com o proprio id do item
                        for _, v in pairs(o.Parent:GetAttributes()) do if type(v) == "string" and MAT.DEF[v] then id = v end end
                    end
                    if id then add(o, id, "prompt", promptWorldPos(o)) end
                elseif o:IsA("Model") or o:IsA("BasePart") then
                    local id = MAT.classifyName(o.Name)
                    if id then object(o, id) end
                end
            end
        end
        -- recursos marcados com CollectionService (nome da tag em vez do nome do objeto)
        pcall(function()
            for _, tag in ipairs(CS:GetAllTags()) do
                local id = MAT.classifyName(tag)
                if id then
                    for _, o in ipairs(CS:GetTagged(tag)) do
                        if o:IsDescendantOf(workspace) and (o:IsA("Model") or o:IsA("BasePart")) then object(o, id) end
                    end
                end
            end
        end)
        -- voltou a aparecer um que tinha acabado: aprende o tempo de renascer (limite superior: so se ve quando passa la)
        for _, x in ipairs(out) do
            local s = MAT.spent[x.key]
            if s and os.clock() - s.t > 8 and MAT.alive(x) then
                local dt = os.clock() - s.t
                if not MAT.resp[x.id] or dt < MAT.resp[x.id] then MAT.resp[x.id] = dt end
                MAT.spent[x.key], MAT.wait[x.key] = nil, nil
            end
        end
        return out
    end
    function MAT.nodes()
        local me = myPos(); if not me then return {} end
        if not MAT.cache or os.clock() - MAT.cacheT > 15 or (me - MAT.cachePos).Magnitude > 180 then
            local l = MAT.scan()
            if not l then return {} end
            MAT.cache, MAT.cacheT, MAT.cachePos = l, os.clock(), me
        end
        return MAT.cache
    end
    -- objeto sem prompt so vale pra material que se quebra batendo, ou se nenhum prompt desse material esta carregado
    function MAT.usable(list)
        local has = {}
        for _, n in ipairs(list) do if n.kind == "prompt" then has[n.id] = true end end
        return function(n)
            if not MAT.wanted(n.id) or os.clock() < (MAT.pause[n.id] or 0) or os.clock() < (MAT.wait[n.key] or 0) then return false end
            if n.kind == "object" and has[n.id] and MAT.DEF[n.id].how[1] == "prompt" then return false end
            return MAT.alive(n)
        end
    end

    ---- ir ate o recurso
    function MAT.ground(p, node)
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {char(), node.kind == "object" and node.o or node.o.Parent}
        local hit = workspace:Raycast(p + Vector3.new(0, 10, 0), Vector3.new(0, -60, 0), rp)
        return hit and hit.Position.Y
    end
    function MAT.stand(node, method)
        local me = myPos(); if not me then return nil end
        local flat = Vector3.new(me.X - node.pos.X, 0, me.Z - node.pos.Z)
        local dir = flat.Magnitude > 0.5 and flat.Unit or Vector3.new(1, 0, 0)
        local reach
        if method == "prompt" then
            reach = node.kind == "prompt" and math.clamp(node.o.MaxActivationDistance - 3, 1.5, 5) or 4
        else
            -- raio do tronco/pedra na altura do golpe
            local rp = RaycastParams.new()
            rp.FilterType = Enum.RaycastFilterType.Include
            rp.FilterDescendantsInstances = {node.kind == "object" and node.o or node.o.Parent}
            local gy = MAT.ground(node.pos, node) or node.pos.Y
            local from = Vector3.new(node.pos.X, gy + 3, node.pos.Z) + dir * 25
            local hit = workspace:Raycast(from, -dir * 25, rp)
            local rad = hit and (Vector3.new(hit.Position.X, 0, hit.Position.Z) - Vector3.new(node.pos.X, 0, node.pos.Z)).Magnitude or 1.5
            reach = rad + (method == "m1" and MAT.gun() and 9 or 3)
        end
        local p = node.pos + dir * reach
        local gy = MAT.ground(p, node)
        return Vector3.new(p.X, (gy or node.pos.Y) + 3, p.Z)
    end
    -- perto (ate 300 studs): pulo curto por cima das copas, sem subir ate a altura de viagem. Longe: travel() do hub.
    function MAT.go(pos, abort)
        local me = myPos(); if not me then return false end
        local d = (pos - me).Magnitude
        if d < 5 then return true end
        if d < 14 then
            walkTo(pos, 3)
            local m1p = myPos()
            if m1p and (m1p - pos).Magnitude > 4 then
                GATE.force = true
                pcall(flyTo, pos, 3, 1.5, abort)
                GATE.force = false
                stopFly()
            end
        elseif d <= 300 then
            local sp, flat = S.b_travel or 150, Vector3.new(pos.X - me.X, 0, pos.Z - me.Z).Magnitude
            GATE.force = true
            local ok, r = pcall(function()
                if not (MAT.inBox(pos, MAT.MINE) and MAT.inBox(me, MAT.MINE)) then
                    local y = math.max(me.Y, pos.Y) + (flat > 60 and 35 or 14)
                    if flyTo(Vector3.new(me.X, y, me.Z), 5, 4, abort, sp) == "abort" then return "abort" end
                    if flyTo(Vector3.new(pos.X, y, pos.Z), flat / sp + 6, 4, abort, sp) == "abort" then return "abort" end
                end
                return flyTo(pos, d / sp + 5, 2, abort, sp)
            end)
            GATE.force = false
            stopFly()
            if not ok then error(r, 0) end
            if r == "abort" then return "abort" end
        elseif travel(pos, abort) == "abort" then stopFly() return "abort" end
        local m2 = myPos()
        return m2 ~= nil and (m2 - pos).Magnitude < 10
    end

    ---- coletar
    function MAT.wait4(node, t0, sec)
        local tEnd = os.clock() + sec
        repeat
            local e = MAT.ev[node.id]
            if e and e.t >= t0 then return "gain", e.n end
            if not MAT.alive(node) then
                task.wait(0.4)   -- o aviso do inventario pode chegar logo depois do objeto sumir
                e = MAT.ev[node.id]
                if e and e.t >= t0 then return "gain", e.n end
                return "gone", 1
            end
            task.wait(0.1)
        until os.clock() > tEnd or not MAT.on()
        return nil
    end
    function MAT.promptOf(node)
        if node.kind == "prompt" then return node.o end
        local best, bd
        for _, x in ipairs(MAT.cache or {}) do
            local d = x.kind == "prompt" and x.id == node.id and (x.pos - node.pos).Magnitude
            if d and d < 14 and x.o.Enabled and (not bd or d < bd) then best, bd = x.o, d end
        end
        return best
    end
    -- desce ate o chao antes de soltar o voo (sem queda)
    function MAT.land()
        local me = myPos()
        if me and flying then
            local rp = RaycastParams.new()
            rp.FilterType = Enum.RaycastFilterType.Exclude
            rp.FilterDescendantsInstances = {char()}
            local hit = workspace:Raycast(me, Vector3.new(0, -500, 0), rp)
            if hit and me.Y - hit.Position.Y > 6 then flyTo(hit.Position + Vector3.new(0, 3, 0), 8, 2) end
        end
        stopFly()
    end
    -- guarda/saca a arma (Z). Com API.holster ligado o "Equipar arma sozinho" espera
    function MAT.holster(v)
        API.holster = v
        local c = char()
        if c and (c:GetAttribute("HasWeapon") == true) == v and (v or S.autoweapon == false) then key(Enum.KeyCode.Z, 0.05) task.wait(0.6) end
    end
    function MAT.act(node, method)
        if method == "fist" then
            MAT.holster(true)
            local r, n = MAT.act(node, "punch")
            MAT.holster(false)
            return r, n
        end
        local t0 = os.clock()
        if method == "prompt" then
            local o = MAT.promptOf(node)
            if not o then return nil end
            pcall(function() o.RequiresLineOfSight = false end)
            if fireproximityprompt then
                pcall(fireproximityprompt, o)
                local r, n = MAT.wait4(node, t0, (o.HoldDuration or 0) + 1.2)
                if r then return r, n end
            end
            -- segura o PROPRIO prompt (a tecla E poderia acionar outro prompt do lado)
            pcall(function() o:InputHoldBegin() end)
            task.wait((o.HoldDuration or 0) + 0.25)
            pcall(function() o:InputHoldEnd() end)
            return MAT.wait4(node, t0, 1.5)
        end
        local aim = Vector3.new(node.pos.X, (myPos() or node.pos).Y + 0.5, node.pos.Z)
        local function swing()
            local r = hrp(); if not r then return end
            local f = Vector3.new(aim.X - r.Position.X, 0, aim.Z - r.Position.Z)
            if f.Magnitude > 0.3 then r.CFrame = CFrame.lookAt(r.Position, r.Position + f) end
            if method == "m1" and MAT.gun() then shootAt(aim, Vector3.zero, nil) else aimCam(aim) m1() end
        end
        local limit, i = method == "skill" and 4 or 9, 0
        while MAT.on() and os.clock() - t0 < limit and not needEscape() do
            i = i + 1
            if method == "skill" then
                swing()
                key(SKILL_KEYS[1], SKILL_HOLD)
            else
                swing()
                if i % 4 == 0 and S.b_heavy ~= false then task.wait(0.15) key(Enum.KeyCode.R, 0.1) end
            end
            local r, n = MAT.wait4(node, t0, 0.3)
            if r then return r, n end
        end
        return MAT.wait4(node, t0, 0.8)
    end
    function MAT.say(id, pt, en)
        local g = MAT.goal(id)
        MAT.cur, MAT.state = id, MAT.t(pt, en)
        status(string.format("%s: %s (%d%s)", MAT.label(id), MAT.state, MAT.got(id), g > 0 and "/" .. g or ""))
    end
    function MAT.count(id, n, sure)
        local K = env.KAGE_MAT
        K.got[id] = (K.got[id] or 0) + n
        if sure then K.sure[id] = (K.sure[id] or 0) + n end
    end
    function MAT.harvest(node)
        local id, d = node.id, MAT.DEF[node.id]
        local function abort() return not MAT.on() or not MAT.wanted(id) or hpFrac() < LOW_HP or not MAT.alive(node) end
        local list, hasPrompt = {}, MAT.promptOf(node) ~= nil
        for _, x in ipairs(MAT.methods(id)) do
            if x.m ~= "prompt" then list[#list+1] = x
            elseif hasPrompt then table.insert(list, node.kind == "prompt" and 1 or #list + 1, x) end
        end
        if #list == 0 and not hasPrompt and d.how[1] == "prompt" then
            -- tem o nome do material mas nenhum prompt carregado: vai olhar de perto (o jogo pode criar o prompt so perto).
            -- 3 vezes sem prompt = cenario, esse nome sai da busca
            local p = MAT.stand(node, "prompt")
            MAT.say(id, "conferindo de perto", "checking up close")
            if not p or MAT.go(p, abort) == "abort" then return end
            task.wait(1)
            MAT.cache = nil
            MAT.nodes()
            if not MAT.promptOf(node) then
                local nm = node.o.Name
                MAT.badName[nm] = (MAT.badName[nm] or 0) + 1
                MAT.wait[node.key] = os.clock() + 900
            end
            return
        end
        if #list == 0 then
            MAT.pause[id], MAT.how[id] = os.clock() + 300, nil
            MAT.say(id, "nenhum metodo funcionou - pausado 5 min", "no method worked - paused 5 min")
            MAT.dump()
            return
        end
        for _, x in ipairs(list) do
            do
                local p = MAT.stand(node, x.m)
                if not p then return end
                MAT.say(id, string.format("indo ate o recurso (%d studs)", math.floor((p - myPos()).Magnitude)), string.format("going to the resource (%d studs)", math.floor((p - myPos()).Magnitude)))
                local g = MAT.go(p, abort)
                if g == "abort" then
                    -- sumiu no caminho (outro jogador pegou): nao e falha de metodo
                    if not MAT.alive(node) then MAT.spent[node.key] = {t = os.clock()} end
                    return
                end
                if not MAT.alive(node) then MAT.spent[node.key] = {t = os.clock()} return end
                if g then
                    MAT.say(id, d.verb[1], d.verb[2])
                    -- recurso que da varias vezes (ex.: monte de minerio): continua nele enquanto render
                    local any = false
                    for _ = 1, 15 do
                        local r, n = MAT.act(node, x.m)
                        if not r then break end
                        any = true
                        MAT.count(id, n, r == "gain")
                        MAT.say(id, d.verb[1], d.verb[2])
                        if r == "gone" or not MAT.alive(node) then
                            MAT.spent[node.key], MAT.wait[node.key] = {t = os.clock()}, os.clock() + 8
                            break
                        end
                        if not MAT.on() or not MAT.wanted(id) then break end
                    end
                    if not MAT.on() or needEscape() then return end
                    -- voce mexendo no hub: os cliques ficam suspensos, entao nao conta como falha do metodo
                    local vs = workspace.CurrentCamera.ViewportSize
                    if any or x.m == "prompt" or not API.clickAt or API.clickAt(vs.X / 2, vs.Y / 2, true) then MAT.learn(id, x.m, any) end
                    if any then
                        MAT.fails[node.key] = nil
                        if not MAT.spent[node.key] then MAT.wait[node.key] = os.clock() + 60 end
                        return
                    end
                end
            end
        end
        -- nada funcionou neste: espera cada vez maior antes de voltar nele
        local f = (MAT.fails[node.key] or 0) + 1
        MAT.fails[node.key], MAT.wait[node.key] = f, os.clock() + MAT.backoff(f)
        MAT.say(id, "nao consegui esse - tentando outro", "couldn't get this one - trying another")
        task.wait(0.3)
    end

    ---- procurar em outra regiao
    function MAT.nextSeed(me)
        local best, bp, bd, soon
        for _, id in ipairs(MAT.ORDER) do
            if MAT.wanted(id) and os.clock() >= (MAT.pause[id] or 0) then
                for i, s in ipairs(MAT.SEEDS[id] or MAT.SEEDS.woods) do
                    local k = id .. i
                    local p, dd = MAT.prio(id), (Vector3.new(s[1], s[2], s[3]) - me).Magnitude
                    local w = MAT.seedWait[k] or 0
                    if os.clock() < w then soon = math.min(soon or w, w)
                    elseif not best or p < bp or (p == bp and dd < bd) then best, bp, bd = {id = id, s = s, k = k}, p, dd end
                end
            elseif MAT.wanted(id) then soon = math.min(soon or MAT.pause[id], MAT.pause[id]) end
        end
        return best, soon
    end
    function MAT.explore()
        local me = myPos(); if not me then return end
        local x, soon = MAT.nextSeed(me)
        if not x then
            MAT.land()
            if not MAT.dumped then MAT.dumped = true MAT.dump() end
            local s = math.max(0, math.ceil((soon or os.clock()) - os.clock()))
            MAT.state = MAT.t("tudo esgotado - esperando renascer", "all depleted - waiting for respawn")
            status(string.format("%s (%d s)", MAT.state, s - s % 5))
            task.wait(2)
            return
        end
        local pos = Vector3.new(x.s[1], x.s[2], x.s[3])
        -- a regiao fica de fora ate dar tempo de renascer (aprendido; 4 min enquanto nao se sabe). O mesmo bosque serve
        -- pra varios materiais: marca pra todos, senao voltaria no mesmo lugar uma vez por material
        local till = os.clock() + math.clamp(MAT.resp[x.id] or 240, 60, 900)
        for _, id in ipairs(MAT.ORDER) do
            for i, s in ipairs(MAT.SEEDS[id] or MAT.SEEDS.woods) do if s == x.s then MAT.seedWait[id .. i] = till end end
        end
        MAT.say(x.id, "nada perto - procurando em outra regiao", "nothing nearby - searching another region")
        local function abort() return not MAT.on() or not MAT.wanted(x.id) or hpFrac() < LOW_HP end
        if x.s.land then
            if (pos - me).Magnitude > 20 then travel(pos, abort) end
            stopFly()
        else
            if (pos - me).Magnitude > 450 and S.b_shrine ~= false then
                pcall(shrineTravel, pos)
                me = myPos()
                if not me or abort() then return end
            end
            local sp, flat = S.b_travel or 150, Vector3.new(pos.X - me.X, 0, pos.Z - me.Z).Magnitude
            local y = math.max(me.Y, pos.Y + 90, flat > 250 and tonumber(S.b_cruise_y) or 0)
            GATE.force = true
            local ok, err = pcall(function()
                if flyTo(Vector3.new(me.X, y, me.Z), 15, 6, abort, sp) == "abort" then return end
                GATE.stream(pos, 1)
                if flyTo(Vector3.new(pos.X, y, pos.Z), flat / sp + 20, 8, abort, sp) == "abort" then return end
                flyTo(pos + Vector3.new(0, 45, 0), 12, 6, abort, sp)
            end)
            GATE.force = false
            hover()
            if not ok then error(err, 0) end
        end
        if abort() then   -- interrompido (vida baixa, selecao mudou): essa regiao ainda nao foi vista
            for k, w in pairs(MAT.seedWait) do if w == till then MAT.seedWait[k] = nil end end
            return
        end
        task.wait(1)   -- tempo pro jogo carregar o lugar
        MAT.cache = nil
    end

    -- o que o hub enxergou (pra completar o que nao esta nos arquivos): tags, prompts e nomes por material, pacotes
    function MAT.dump()
        local me = myPos()
        local out = {"Materiais - " .. pl.Name .. " - " .. os.date("%d/%m %H:%M:%S") .. " - PlaceId " .. game.PlaceId .. " v" .. game.PlaceVersion .. " @ " .. tostring(me)}
        for _, id in ipairs(MAT.ORDER) do
            local np, no = 0, 0
            for _, n in ipairs(MAT.cache or {}) do if n.id == id then if n.kind == "prompt" then np = np + 1 else no = no + 1 end end end
            local hs = {}
            for m, r in pairs(MAT.how[id] or {}) do hs[#hs+1] = m .. " ok=" .. r.ok .. " falhou=" .. r.bad end
            out[#out+1] = string.format("%s: coletado=%d (confirmado %d) prompts=%d objetos=%d renascer<=%s metodos: %s", id, MAT.got(id), env.KAGE_MAT.sure[id] or 0,
                np, no, MAT.resp[id] and math.floor(MAT.resp[id]) .. "s" or "?", #hs > 0 and table.concat(hs, ", ") or "-")
        end
        local groups, order = {}, {}
        for _, o in ipairs(workspace:GetDescendants()) do
            if o:IsA("ProximityPrompt") and o.Parent then
                local g = string.format("acao=%q obj=%q pai=%s", o.ActionText, o.ObjectText, o.Parent.Name)
                if not groups[g] then
                    local at = {}
                    for k, v in pairs(o.Parent:GetAttributes()) do at[#at+1] = k .. "=" .. tostring(v):sub(1, 40) end
                    groups[g] = {n = 0, path = o:GetFullName(), pos = promptWorldPos(o), tecla = o.KeyboardKeyCode.Name, hold = o.HoldDuration, dist = o.MaxActivationDistance, at = table.concat(at, ", ")}
                    order[#order+1] = g
                end
                groups[g].n = groups[g].n + 1
            end
        end
        out[#out+1] = "\n== PROMPTS CARREGADOS =="
        for _, g in ipairs(order) do
            local x = groups[g]
            out[#out+1] = string.format("%dx %s | %s | pos=%s tecla=%s segurar=%.1f alcance=%.0f | %s", x.n, g, x.path, tostring(x.pos), x.tecla, x.hold, x.dist, x.at)
        end
        out[#out+1] = "\n== TAGS =="
        pcall(function() for _, t in ipairs(CS:GetAllTags()) do out[#out+1] = t .. " (" .. #CS:GetTagged(t) .. ")" end end)
        out[#out+1] = "\n== NOMES PARECIDOS COM MATERIAL =="
        for nm, id in pairs(MAT.names) do if id then out[#out+1] = nm .. " -> " .. id .. ((MAT.badName[nm] or 0) >= 3 and " (ignorado: sem prompt)" or "") end end
        out[#out+1] = "\n== PACOTES DO INVENTARIO =="
        for _, l in ipairs(MAT.raw) do out[#out+1] = l end
        if not writefile then return false end
        return (pcall(writefile, "GameDump_" .. game.PlaceId .. "/materiais_" .. pl.Name .. ".txt", table.concat(out, "\n")))
    end
    function MAT.reset()
        MAT.cache, MAT.cur, MAT.dumped = nil, nil, nil
        MAT.wait, MAT.fails, MAT.seedWait, MAT.pause, MAT.how, MAT.badName = {}, {}, {}, {}, {}, {}
    end
    function MAT.step()
        GATE.fightNoclip = false
        API.holster = false
        local h = hum()
        if not h or h.Health <= 0 then
            MAT.state = MAT.t("morto - esperando renascer", "dead - waiting to respawn")
            status(MAT.state) stopFly() task.wait(1) return
        end
        if raidServer() then status(MAT.t("Servidor de raid: aqui nao tem material", "Raid server: no materials here")) task.wait(3) return end
        if needEscape() then escapeAndHeal() return end
        local boss = findBoss()
        if boss and pl:GetAttribute("InBossFight") then
            local r = boss:FindFirstChild("HumanoidRootPart")
            if r and (r.Position - myPos()).Magnitude < 250 then fight(boss) return end
        end
        if inHanamiRoom() then exitHanamiRoom() return end
        if S.b_defend ~= false and not boss then
            local mob = nearbyCurse(S.b_defend_r or 45)
            if mob then defendAgainst(mob) return end
        end
        local any, sel = false, false
        for _, id in ipairs(MAT.ORDER) do any, sel = any or MAT.wanted(id), sel or MAT.selected(id) end
        if not any then
            MAT.land()
            MAT.cur = nil
            MAT.state = sel and MAT.t("quantidade desejada atingida", "target amount reached") or MAT.t("escolha pelo menos um material", "pick at least one material")
            status(MAT.state)
            task.wait(1)
            return
        end
        local me = myPos(); if not me then task.wait(0.5) return end
        local list = MAT.nodes()
        if not MAT.on() then return end
        local node = MAT.pick(list, me, MAT.usable(list))
        if node then MAT.harvest(node) else MAT.explore() end
    end

    function M.setRunning(v, m)
        if m then mode = m end
        running = v
        if v and mode == "mat" then MAT.reset() end
        if not v then MAT.state = "off" API.holster = false end
        if v then refreshCfg() status("ligado") else AIM.lock = nil GATE.fightNoclip = false GATE.force = false stopFly() status("parado") end
        if v and mode == "raid" and not queueReload() then
            status("Aviso: o executor nao tem queue_on_teleport - no servidor da raid rode o hub na mao")
        end
    end
    function M.saveRaidAir()
        local me = myPos(); if not me then return nil end
        S.fixed = S.fixed or {}
        S.fixed[RD().air] = {me.X, me.Y, me.Z}
        if S._deleted then S._deleted[RD().air] = nil end
        return me
    end
    function M.saveRaidRing()
        local me = myPos(); if not me then return nil end
        S.fixed = S.fixed or {}
        S.fixed[RD().ring] = {me.X, me.Y, me.Z}
        return me
    end
    -- tem boss marcado pra lutar AGORA? (luta em andamento, boss vivo carregado perto, ou desafio marcado com ponto
    -- conhecido que nao esta em espera de renascer/indisponivel). Mamute so conta quando ja nasceu (findBoss).
    -- Auto Collect Materials (menu)
    M.matCfg, M.matDump = MAT.cfg, MAT.dump
    function M.matList()
        local t = {}
        for _, id in ipairs(MAT.ORDER) do t[#t+1] = {id = id, pt = MAT.DEF[id].pt} end
        return t
    end
    function M.matClear() env.KAGE_MAT.got, env.KAGE_MAT.sure = {}, {} end
    function M.matInfo()
        local loaded, out = {}, {}
        for _, n in ipairs(MAT.cache or {}) do
            if os.clock() >= (MAT.wait[n.key] or 0) and n.o.Parent then loaded[n.id] = (loaded[n.id] or 0) + 1 end
        end
        for _, id in ipairs(MAT.ORDER) do
            out[id] = {got = MAT.got(id), sure = env.KAGE_MAT.sure[id] or 0, goal = MAT.goal(id), on = MAT.selected(id), near = loaded[id] or 0}
        end
        return out, MAT.cur and MAT.label(MAT.cur), MAT.state
    end
    -- Cofre (menu e ciclo do hub)
    M.bankCfg, M.bankList, M.bankNeed, M.bankRecord, M.bankDump = BANK.cfg, BANK.list, BANK.needTrip, BANK.recordHere, BANK.dump
    M.bankRoute = BANK.recToggle
    function M.bankWake()
        BANK.wait, BANK.fails, BANK.fullUntil, BANK.tripUntil, BANK.tripFails = {}, {}, 0, 0, 0
        BANK.remoteOff, BANK.unclear, BANK.searched, BANK.bad = nil, 0, nil, {}
        if not BANK.cfg().on then BANK.say("parado") end
    end
    function M.bankParked() return BANK.isParked() end
    function M.bankStart(stay)   -- stay: nenhum farm ligado, fica no bau depois de guardar
        BANK.finished, BANK.stay = false, stay == true
        M.setRunning(true, "bank")
    end
    function M.bankDone() return BANK.finished == true or mode ~= "bank" end
    function M.bankStop()
        if mode ~= "bank" then return end
        if not BANK.finished then BANK.tripUntil = os.clock() + 300 end   -- estourou o tempo: deixa o farm trabalhar antes de tentar outra vez
        M.setRunning(false, "boss")
    end
    function M.bankInfo()
        local used, routes = nil, 0
        for _, c in ipairs(type(S.chests) == "table" and S.chests or {}) do if BANK.route(c) then routes = routes + 1 end end
        if BANK.vault and BANK.Game.Used then pcall(function() used = BANK.Game.Used(BANK.vault) end) end
        return {read = pl:FindFirstChild("Inventory") ~= nil, pending = #BANK.pending(), remote = BANK.remote(), used = used,
            spaces = type(BANK.Game.K) == "table" and BANK.Game.K.Spaces, chests = type(S.chests) == "table" and #S.chests or 0, stored = BANK.stored,
            routes = routes, rec = BANK.rec and #BANK.rec or nil}
    end
    function M.tojiReport() return GATE.tojiReport() end
    function M.tojiReset() S.toji_stats = nil GATE.tojiRun = nil end
    function M.available()
        local h = hum()
        if not h or h.Health <= 0 then return false end
        if pl:GetAttribute("InBossFight") then return true, "luta em andamento" end
        if inHanamiRoom() then return true, "dentro da sala do boss" end
        local b = findBoss()
        if b then return true, tostring(b.Name) end
        if BANK.tripping then return true, "guardando equipamentos no cofre" end
        if os.clock() < (GATE.lootUntil or 0) or (GATE.pend and os.clock() - GATE.pend.t < 60) then return true, "coletando o drop" end   -- nao troca pro contrato no meio
        local t = targets()
        if #t > 0 then
            GATE.order(t)
            return true, t[1].name
        end
        -- ainda nao varreu o mapa atras dos desafios marcados: deixa o boss fazer isso uma vez
        if not scanned then return true, "procurando os desafios no mapa" end
        return false
    end
    -- proximo boss marcado a sair da espera (pro status do modo automatico)
    function M.nextReady()
        local best
        for id, untilT in pairs(bossCD) do
            if (S.bosses or {})[id] ~= false and untilT > os.clock() and (not best or untilT < best[2]) then best = {id, untilT} end
        end
        return best and best[1], best and (best[2] - os.clock())
    end
    function M.raidInfo()
        local ring, src = raidRingPos()
        return ring, src, inRaid(), raidServer()
    end
    function M.kill()
        alive = false; running = false
        AIM.lock = nil
        pcall(function() RunS:UnbindFromRenderStep("KageAimLock") end)
        stopFly()
        for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
    end
    task.spawn(function()
        while alive do
            if running then
                refreshCfg()
                -- VIGIA: o passo roda numa thread propria. Se ficar 4 min sem dar NENHUM status (log da Px 22/12: parou
                -- 04:24 depois de renascer e ficou 4,5 h parado sem uma linha), cancela a thread, solta teclas e voo e
                -- recomeca o ciclo do zero.
                local fn = mode == "raid" and raidStep or mode == "vouch" and VCH.step or mode == "quest" and QST.step or mode == "mat" and MAT.step or mode == "bank" and BANK.step or step
                local startMode = mode
                if mode ~= "bank" then BANK.stay = false end
                local ok, err, done = true, nil, false
                API.bossBeat = os.clock()
                local th = task.spawn(function()
                    ok, err = pcall(function()
                        if not (fn == BANK.step and BANK.needTrip()) then BANK.unpark() end
                        fn()
                    end)
                    done = true
                end)
                -- log JosseirGAG2 22/12 10:03:39: na luta do Naoya o ciclo parou de dar sinal e ela ficou 55 s parada
                -- no chao apanhando (vida 74% -> morreu). Vigia rapido: sem sinal ha 6 s E a vida caiu 20% nesse
                -- tempo -> cancela a etapa e recomeca (o ciclo novo ve a vida baixa e sobe pra curar).
                local lastBeat, beatHp = nil, nil
                local moveAt, moveT, offT = myPos(), os.clock(), nil
                if GATE.stillAt and moveAt and (GATE.stillAt - moveAt).Magnitude < 6 and GATE.moving() then moveT = GATE.stillT end   -- o passo recomecou no mesmo lugar
                while not done and alive do
                    if API.bossBeat ~= lastBeat then lastBeat, beatHp = API.bossBeat, hpFrac() end
                    local stale = os.clock() - (API.bossBeat or os.clock())
                    local hpNow = hpFrac()
                    local hurtStuck = stale > 6 and beatHp and hpNow > 0 and hpNow < beatHp - 0.2
                    -- entrou/saiu da coleta de materiais com um passo da outra funcao ainda rodando: corta ele
                    local swapped = mode ~= startMode and true
                    -- parado no mesmo lugar por 40 s com o farm tentando andar (fora de luta de boss)
                    local pNow = myPos()
                    if not pNow or not moveAt or (pNow - moveAt).Magnitude > 6 or not GATE.moving() or pl:GetAttribute("InBossFight") then
                        if pNow and moveAt and (pNow - moveAt).Magnitude > 60 then GATE.stuckN = 0 end
                        if not pNow or not moveAt or (pNow - moveAt).Magnitude > 6 then moveAt = pNow end
                        moveT = os.clock()
                    end
                    -- farm desligado e a etapa ainda andando: corta, senao dois farms mexem no personagem
                    if running then offT = nil else offT = offT or os.clock() end
                    local dropped = offT ~= nil and os.clock() - offT > 1.5
                    local still = running and mode == "boss" and os.clock() - moveT > 40
                    if stale > 240 or hurtStuck or swapped or still or dropped then
                        pcall(task.cancel, th)
                        done = true
                        GATE.stuckOn = GATE.lastStatus
                        AIM.lock = nil
                        GATE.force, GATE.fightNoclip, GATE.blockUntil = false, false, 0
                        GATE.lootUntil, GATE.dropWide = 0, false
                        if BANK.tripping then BANK.tripping, BANK.inDep, BANK.lockT = false, false, 0 end   -- cancelado no meio da ida
                        for _, kc in ipairs({Enum.KeyCode.F, Enum.KeyCode.C, Enum.KeyCode.E, Enum.KeyCode.Q, Enum.KeyCode.R}) do
                            pcall(function() VIM:SendKeyEvent(false, kc, false, game) end)
                        end
                        pcall(function() VIM:SendMouseButtonEvent(0, 0, 0, false, game, 0) end)
                        stopFly()
                        status(dropped and "parado" or swapped and MAT.t("Trocando de funcao", "Switching task") or hurtStuck and string.format("Travado %d s tomando dano (vida %d%%) - reiniciando o ciclo", math.floor(stale), math.floor(hpNow * 100))
                            or still and "Parado ha 40 s no mesmo lugar - reiniciando o ciclo" or "Travado 4 min sem progresso - reiniciando o ciclo")
                        if still then
                            GATE.stuckOn = GATE.stuckOn or "sem status"
                            GATE.stuckN = (GATE.stuckN or 0) + 1
                            pcall(GATE.unstick, GATE.stuckN)
                            moveT = os.clock()
                        end
                        task.wait(1)
                    else
                        task.wait(0.5)
                    end
                end
                GATE.stillAt, GATE.stillT = moveAt, moveT
                if not ok then
                    GATE.fightNoclip, GATE.force, GATE.lootUntil, GATE.dropWide = false, false, 0, false
                    warn("[" .. (mode == "raid" and "Raid" or "Boss") .. "] erro: " .. tostring(err))
                    status("ERRO: " .. tostring(err):sub(1, 140))
                    stopFly() task.wait(1)
                end
            else
                -- farm parado: se algum passo que estava no meio recriou o voo depois do "parar" (corrida entre
                -- o botao e o loop), desfaz aqui - senao o personagem fica preso no ar sem conseguir andar
                if bv or bg or GATE.force then GATE.force = false stopFly() end
                task.wait(0.3)
            end
        end
    end)
    return M

end


---------------------------------------------------------------------
--  INTERFACE
---------------------------------------------------------------------
local Players = game:GetService("Players")
local UIS     = game:GetService("UserInputService")
local TS      = game:GetService("TweenService")
local Http    = game:GetService("HttpService")
local RunSv   = game:GetService("RunService")
local pl      = Players.LocalPlayer
local env     = (getgenv and getgenv()) or _G

local cfgDisk
if env.KHUB_CFG ~= 2 and env.KHUB_KILL then
    pcall(function() if isfile("KageHub_config.json") then cfgDisk = readfile("KageHub_config.json") end end)
end
for _, k in ipairs({"KHUB_KILL", "KAGE_KILL", "KBOSS_KILL"}) do
    if env[k] then pcall(env[k]) env[k] = nil end
end
if cfgDisk then pcall(function() Http:JSONDecode(cfgDisk) writefile("KageHub_config.json", cfgDisk) end) end
env.KHUB_CFG = 2

-- configuracao (salva sozinha)
local SAVE_FILE = "KageHub_config.json"
-- PADRAO DO HUB (config de 23/12/2026): vale pra quem abre sem KageHub_config.json; com o arquivo, quem manda e ele.
-- Estado do momento (raid ligada, servidor de volta, contagens, notas do Toji) nao entra
local S = {
    a_curse = true, antiafk = true, antistun = true, autoweapon = true, b_ce_low = 40, b_domain = true, b_gun_dist = 45,
    b_gun_h = 50, b_heal = true, b_height = 140, b_hitbox = false, b_hold = 0.1, b_hold2 = 2, b_jogo_r = 16, b_low = 35,
    b_mam_h = 35, b_mammoth_hunt = true, b_mammoth_only = false, b_mplaces = {school = true},
    b_prio = {jogo = 3, naoya = 2, toji = 1}, b_ranged = true, b_safe = 65, b_skills = false, b_speed = 70, b_suk_cd = 360,
    b_toji_method = "lateral", b_travel = 150, bankRemote = {["92364864530407:1328"] = false},
    bosses = {choso = false, hanami = false, jogo = true, maki = false, mammoth = true, meimei = false, mission = false, naoya = true, ogi = false, toji = true, yuta = false},
    c_carscan = false, c_loot = true, c_move = "hybrid", c_nofight = false, c_source = "kagemura", c_speed = 70,
    chestText = "storage", manspeed = 150, r_camp = true, r_leash = 100, r_which = "pit",
    fixed = {},
}
pcall(function()
    if isfile and isfile(SAVE_FILE) then
        local disk = Http:JSONDecode(readfile(SAVE_FILE))
        if type(disk) ~= "table" then return end
        -- config que ja existe: o que ela nao diz continua com o padrao antigo do hub, nada muda sozinho
        S = {
            c_move = "hybrid", c_speed = 70,
            b_speed = 70, b_travel = 150, b_low = 35, b_safe = 90, b_height = 140,
            b_skills = true, b_domain = true, b_heal = true,
            antistun = true, autoweapon = true, antiafk = true, bosses = {}, fixed = {},
        }
        for k, v in pairs(disk) do S[k] = v end
    end
end)
-- CONFIG DIVIDIDA: configuracoes e gravacoes valem pra todas as contas. So isto e de cada uma (S.run[<conta>]): farm de raid ligado
-- e de onde ela saiu pra raid, senao abrir o hub numa conta ligava a raid que estava ligada na outra
local CF = {run = {"raid_on", "r_tp_t", "r_home_place", "r_home_reserved"}, base = {},
    merged = {fixed = true, fixedT = true, gates = true, b_cruise_y = true, b_jogo_h = true, _deleted = true, mat = true, bank = true,
        chests = true, bankRoutes = true, run = true, raid_count = true}}
function CF.copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = CF.copy(x) end
    return t
end
function CF.same(a, b)
    if type(a) ~= "table" or type(b) ~= "table" then return a == b end
    for k, x in pairs(a) do if not CF.same(x, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
function CF.load()
    if type(S.run) ~= "table" then S.run = {} end
    local mine = S.run[pl.Name]
    -- config antiga (sem S.run): o estado solto e de quem ja entrou em raid
    if type(mine) ~= "table" and type(S.raid_count) == "table" and S.raid_count[pl.Name] then mine = S end
    local v = {}
    for _, k in ipairs(CF.run) do v[k] = type(mine) == "table" and mine[k] or nil end
    for _, k in ipairs(CF.run) do S[k] = v[k] end
    CF.base = CF.copy(S)
end
-- o que vai pro arquivo: so o que esta conta mudou desde que leu; o resto fica como a outra conta deixou
function CF.out(disk)
    local r = {}
    for _, k in ipairs(CF.run) do r[k] = S[k] end
    S.run = type(S.run) == "table" and S.run or {}
    S.run[pl.Name] = r
    if type(disk) ~= "table" then CF.base = CF.copy(S) return S end
    local out, isRun = {}, {}
    for _, k in ipairs(CF.run) do isRun[k] = true end
    for k, v in pairs(disk) do if not CF.merged[k] then out[k] = v end end
    for k in pairs(CF.merged) do out[k] = S[k] end
    for _, src in ipairs({S, CF.base}) do
        for k in pairs(src) do
            if not CF.merged[k] and not isRun[k] and not CF.same(S[k], CF.base[k]) then out[k] = S[k] CF.base[k] = CF.copy(S[k]) end
        end
    end
    return out
end
CF.load()
-- GRAVACOES QUE JA VEM NO HUB (config de 23/12/2026, PlaceVersion 1328): bau, caminho, pontos de boss e raid. Valem em qualquer conta que ainda nao tenha a propria; o que voce gravar ou apagar vence.
local REC = {
    b_cruise_y = 422, b_jogo_h = 20.4,
    fixed = {
        gate_jogo = {850, 28.4, -2396, 851.9, 27.5, -2401.2},
        hanami = {-2855.6, 63.5, 614.9},
        jogo = {851.1, 46.9, -2324.6},
        maki = {-1592.2, 57.7, -218.2},
        naoya = {1605, 127, -610.2},
        raid_air = {-12003.1, 2631.5, 12016.5},
        raid_air_pit = {-12002.2, 2637.4, 14004.3},
        raid_pit = {1536.2, 87.3, -599.4},
        raid_ton = {849, 99.5, -678.7},
        start_naoya = {1131, 117.2, -666},
    },
    gates = {{850, 28.4, -2396}},
    chests = {{417.5, 11.8, -2479.8, 423, 13.8, -2480.9}, {385.6, 11.3, -2547.2}, {398.3, 11.3, -2547.2}, {392, 11.3, -2547.2}, {812.2, 34.9, -1914.5}, {1507.6, 49.2, -2482.5}, {313.8, 0.6, 1191.7}, {-3021.8, 26, 198.1}, {-1427, 62.4, 822.2}},
    bankRoutes = {["418_12_-2480"] = {t = 1797951130, pts = {
        {699.1, 26.4, -2185.9}, {699, 26.5, -2213.8}, {699, 27.6, -2225}, {696.3, 27.5, -2241.5}, {684.8, 27.5, -2267}, {665, 27.5, -2290.1},
        {664.6, 27.5, -2295.7}, {661.3, 27.5, -2300.3}, {651.3, 27.9, -2306.9}, {640, 27.5, -2310.9}, {610.2, 27.5, -2311.8}, {604.7, 27.5, -2313.8},
        {600.1, 27.5, -2317.5}, {603.5, 27.5, -2334.6}, {596.8, 27.5, -2351.9}, {589.9, 27.5, -2374.2}, {590.2, 27.5, -2385.4}, {569.8, 27.5, -2457.7},
        {569.3, 27.5, -2463.2}, {570.6, 27.5, -2468.9}, {567.5, 27.5, -2473.8}, {557.4, 27.5, -2480.2}, {549, 27.5, -2487.4}, {543.3, 27.5, -2489},
        {525.5, 27.5, -2490.8}, {519.4, 26.3, -2490.4}, {501.5, 15, -2489.7}, {496, 13.3, -2489.5}, {487.6, 13.5, -2491.6}, {481.2, 13.4, -2496.8},
        {476.4, 13.5, -2497.6}, {466.7, 13.5, -2492.8}, {455.4, 13.6, -2493.4}, {450.7, 13.6, -2491.7}, {446.8, 13.5, -2488}, {423, 13.8, -2480.9}}}},
}
local function useRec()
    local del, t = S._deleted or {}, type(S.fixedT) == "table" and S.fixedT or {}
    S.fixed = type(S.fixed) == "table" and S.fixed or {}
    for k, v in pairs(REC.fixed) do if S.fixed[k] == nil and not del[k] and not t[k] then S.fixed[k] = v end end
    for _, k in ipairs({"b_cruise_y", "b_jogo_h"}) do if S[k] == nil and not del[k] and not t[k] then S[k] = REC[k] end end
    if S.gates == nil and not t.gates then S.gates = REC.gates end
    if type(S.chests) ~= "table" or #S.chests == 0 then S.chests = REC.chests end
    if type(S.bankRoutes) ~= "table" then S.bankRoutes = {} end
    for k, v in pairs(REC.bankRoutes) do if not S.bankRoutes[k] then S.bankRoutes[k] = v end end
end
useRec()
-- PONTOS GRAVADOS (S.fixed, portoes, altura de viagem e do Jogo): cada um leva a hora em que mudou (S.fixedT). Entre duas contas
-- com o hub aberto vale a gravacao (ou o apagar) mais nova; antes a conta que salvava por ultimo devolvia o ponto velho dela.
local PT = {scalar = {"b_cruise_y", "b_jogo_h", "gates"}, seen = {}}
function PT.get(k)
    for _, s in ipairs(PT.scalar) do if k == s then return S[k] end end
    return S.fixed[k]
end
function PT.set(k, v)
    for _, s in ipairs(PT.scalar) do if k == s then S[k] = v return end end
    S.fixed[k] = v
end
function PT.str(v) return v == nil and "" or Http:JSONEncode({v}) end
function PT.keys(...)
    local out = {}
    for _, k in ipairs(PT.scalar) do out[k] = true end
    for _, t in ipairs({...}) do for k in pairs(t) do out[k] = true end end
    return out
end
-- marca a hora do que mudou nesta conta desde a ultima olhada
function PT.stamp()
    if type(S.fixedT) ~= "table" then S.fixedT = {} end
    if type(S.fixed) ~= "table" then S.fixed = {} end
    for k in pairs(PT.keys(S.fixed, PT.seen)) do
        local s = PT.str(PT.get(k))
        if s ~= (PT.seen[k] or "") then S.fixedT[k] = os.time() end
        PT.seen[k] = s
    end
end
function PT.merge(disk)
    PT.stamp()
    local df, dt = type(disk.fixed) == "table" and disk.fixed or {}, type(disk.fixedT) == "table" and disk.fixedT or {}
    local del = S._deleted or {}
    for k in pairs(PT.keys(df, dt)) do
        local v = df[k]
        if v == nil then v = disk[k] end
        local theirs, mine = tonumber(dt[k]) or 0, tonumber(S.fixedT[k]) or 0
        if theirs > mine or (theirs == mine and mine == 0 and PT.get(k) == nil and v ~= nil and not del[k]) then
            PT.set(k, v)
            if theirs > 0 then S.fixedT[k] = theirs end
            if v ~= nil then del[k] = nil end
            PT.seen[k] = PT.str(v)
        end
    end
end
for k in pairs(PT.keys(S.fixed)) do PT.seen[k] = PT.str(PT.get(k)) end
local function save(pullOnly)
    -- VARIAS CONTAS no mesmo config: antes cada conta gravava o S inteiro dela e APAGAVA os pontos que a outra
    -- tinha gravado (ex.: o ponto no ar da raid sumiu do config). Agora junta os pontos gravados (fixed/gates)
    -- que estao no arquivo e esta conta nao conhece; o que esta conta apagou de proposito fica apagado.
    pcall(function()
        if not writefile then return end
        local onDisk
        if readfile and isfile and isfile(SAVE_FILE) then
            local ok, disk
            for _ = 1, 3 do   -- a outra conta pode estar gravando neste instante
                ok, disk = pcall(function() return Http:JSONDecode(readfile(SAVE_FILE)) end)
                if ok then break end
            end
            if ok and type(disk) == "table" then
                onDisk = disk
                for _, kk in ipairs({"run", "raid_count"}) do
                    if type(disk[kk]) == "table" then
                        if type(S[kk]) ~= "table" then S[kk] = {} end
                        for acc, v in pairs(disk[kk]) do if acc ~= pl.Name then S[kk][acc] = v end end
                    end
                end
                S._deleted = S._deleted or {}
                PT.merge(disk)
                -- materiais: cada conta manda so na propria configuracao; a das outras vem sempre do arquivo
                if type(disk.mat) == "table" then
                    if type(S.mat) ~= "table" then S.mat = {} end
                    for acc, v in pairs(disk.mat) do if acc ~= pl.Name then S.mat[acc] = v end end
                end
                -- cofre: selecao de cada conta e so dela; os baus conhecidos sao de todas
                if type(disk.bank) == "table" then
                    if type(S.bank) ~= "table" then S.bank = {} end
                    for acc, v in pairs(disk.bank) do if acc ~= pl.Name then S.bank[acc] = v end end
                end
                if type(disk.chests) == "table" then
                    if type(S.chests) ~= "table" then S.chests = {} end
                    for _, d in ipairs(disk.chests) do
                        local has = false
                        for _, c in ipairs(S.chests) do
                            if math.abs(c[1] - d[1]) + math.abs(c[2] - d[2]) + math.abs(c[3] - d[3]) < 6 then
                                has = true
                                if not c[4] then c[4], c[5], c[6] = d[4], d[5], d[6] end   -- ponto onde a outra conta ficou
                            end
                        end
                        if not has then S.chests[#S.chests+1] = d end
                    end
                end
                if type(disk.bankRoutes) == "table" then   -- vale a gravacao mais nova
                    if type(S.bankRoutes) ~= "table" then S.bankRoutes = {} end
                    for k, r in pairs(disk.bankRoutes) do
                        if type(r) == "table" and (not S.bankRoutes[k] or (r.t or 0) > (S.bankRoutes[k].t or 0)) then S.bankRoutes[k] = r end
                    end
                end
                for _, kk in ipairs({"b_prio"}) do
                    if S[kk] == nil and disk[kk] ~= nil and not S._deleted[kk] then S[kk] = disk[kk] end
                end
            end
        end
        PT.stamp()
        if pullOnly ~= "pull" then writefile(SAVE_FILE, Http:JSONEncode(CF.out(onDisk))) end
    end)
end

---------------- IDIOMA ----------------
-- Ingles e o padrao. Ajustes > Idioma troca pra portugues (S.lang = "pt") na hora, sem reabrir o hub.
-- O texto-fonte no codigo continua em portugues; esta tabela da a versao em ingles de cada um.
local LANG = {}
LANG.en = {
    ["Cofre"] = "Bank",
    ["Guarda no cofre as pecas que so cabem uma na mochila"] = "Stores in the bank the pieces you can only carry one of",
    ["Armazenamento automatico"] = "Auto Store Equipment",
    ["Guardar equipamentos no cofre"] = "Auto Store Equipment",
    ["Vigia a mochila e guarda as pecas marcadas. Nunca guarda o que esta equipado"] = "Watches your bag and stores the selected pieces. Never stores what you're wearing",
    ["Ir ate o bau quando precisar"] = "Travel to the chest when needed",
    ["Vai sozinho assim que a peca aparece, mesmo com os farms desligados. Farm de boss: antes de cada boss, se tiver peca dele. Contrato: no fim dele"] = "Goes by itself as soon as a piece shows up, even with farms off. Boss farm: before each boss, if you carry its pieces. Contracts: after each one",
    ["peca nova na mochila - indo guardar no bau"] = "new piece in your bag - going to the chest",
    ["Peca pra guardar no cofre - indo ao bau antes do proximo contrato"] = "Piece to store - going to the chest before the next contract",
    ["Situacao"] = "Status",
    ["Em modo de combate - esperando acalmar antes de viajar"] = "In combat - waiting to calm down before travelling",
    ["Santuario recusado: em modo de combate - indo voando"] = "Shrine refused: in combat - flying instead",
    ["Luta marcada pelo jogo ha 90 s sem nenhum boss por perto - seguindo o ciclo"] = "Fight flag on for 90 s with no boss nearby - moving on",
    ["cofre cheio ou fechado"] = "bank full or closed - fighting anyway",
    ["nao consegui guardar"] = "could not store - fighting anyway",
    ["Gravar caminho ate o bau"] = "Record route to chest",
    ["Fora da caverna clique pra comecar, ande ate o bau e clique de novo do lado dele"] = "Click outside the cave to start, walk to the chest, then click again next to it",
    ["Iniciar / Parar"] = "Start / Stop",
    ["gravacao cancelada"] = "recording cancelled",
    ["personagem ainda nao carregou"] = "character not loaded yet",
    ["comece mais longe, do lado de fora da caverna"] = "start farther away, outside the cave",
    ["gravacao cancelada: o personagem morreu"] = "recording cancelled: you died",
    ["gravacao cancelada: um farm foi ligado"] = "recording cancelled: a farm was turned on",
    ["gravacao cancelada: teleporte no meio do caminho"] = "recording cancelled: teleported midway",
    ["gravacao cancelada: caminho longo demais"] = "recording cancelled: route too long",
    ["gravando daqui: ande ate o bau e clique de novo do lado dele"] = "recording from here: walk to the chest and click again next to it",
    ["ainda gravando: chegue mais perto do bau e clique de novo"] = "still recording: get closer to the chest and click again",
    ["nao consegui gravar"] = "couldn't record",
    ["Cofre: volta travada - saindo por cima"] = "Bank: way back blocked - leaving upwards",
    ["Cofre: saindo de perto do bau"] = "Bank: leaving the chest",
    ["Cofre: nenhum bau com caminho - use Cofre > Gravar caminho ate o bau"] = "Bank: no chest with a route - use Bank > Record route to chest",
    ["Guardar tudo agora"] = "Store everything now",
    ["Tambem o que ja esta na mochila. Com os farms desligados vai ate o bau e volta"] = "Includes what's already in your bag. With farms off, goes to the chest and back",
    ["Guardar"] = "Store",
    ["ligue Guardar equipamentos no cofre primeiro"] = "turn on Auto Store Equipment first",
    ["nenhuma peca marcada na mochila"] = "no selected piece in the bag",
    ["guardando as pecas da mochila"] = "storing the pieces in your bag",
    ["Gravar bau aqui"] = "Record chest here",
    ["Fique ao lado do bau Armazenamento (ate 30 studs)"] = "Stand next to the Storage chest (within 30 studs)",
    ["Tentar de novo agora"] = "Retry now",
    ["Zera as esperas de cofre cheio e de falha"] = "Clears the bank-full and failure waits",
    ["Tentar"] = "Retry",
    ["Mochila, baus e respostas do cofre -> cofre_<conta>.txt"] = "Bag, chests and bank replies -> cofre_<account>.txt",
    ["Selecao rapida"] = "Quick selection",
    ["So pecas de boss"] = "Boss pieces only",
    ["Camisas, calcas e acessorios de boss (sem armas)"] = "Boss shirts, pants and accessories (no weapons)",
    ["Todas as roupas e acessorios"] = "All clothes and accessories",
    ["Armas continuam desmarcadas"] = "Weapons stay unselected",
    ["Nenhuma"] = "None",
    ["Marcar"] = "Select",
    ["Lista vazia"] = "Empty list",
    ["Nao consegui ler Titan.Items neste servidor. Reabra o hub depois que o jogo carregar."] = "Couldn't read Titan.Items on this server. Reopen the hub once the game has loaded.",
    ["Camisas e capas"] = "Shirts and capes",
    ["Calcas"] = "Pants",
    ["Acessorios e colares"] = "Accessories and necklaces",
    ["Armas"] = "Weapons",
    ["Cofre cheio - tire algo dele"] = "Bank full - take something out",
    ["nenhum bau perto de voce"] = "no chest near you",
    ["esperas zeradas"] = "waits cleared",
    ["Cofre CHEIO - nova tentativa em 10 min. Tire algo do cofre"] = "Bank FULL - retrying in 10 min. Take something out",
    ["Cofre fechado neste servidor - nova tentativa em 10 min"] = "Bank closed on this server - retrying in 10 min",
    ["Tambem o que ja esta na mochila. Com os farms desligados vai ate o bau e fica la"] = "Includes what's already in your bag. With farms off, goes to the chest and stays there",
    ["Cofre: nenhum bau conhecido - chegue perto de um e use Cofre > Gravar bau aqui"] = "Bank: no known chest - get near one and use Bank > Record chest here",
    ["Cofre: nao consegui chegar em nenhum bau"] = "Bank: couldn't reach any chest",
    ["Cofre: nao guardou nada nesta ida"] = "Bank: stored nothing this trip",
    ["Agora: boss - guardando equipamentos no cofre"] = "Now: boss - storing equipment in the bank",
    ["Materiais"] = "Materials", ["Acha, vai ate la e coleta os materiais do mapa"] = "Finds, travels to and collects the map's materials",
    ["Coleta"] = "Collection", ["Coletar materiais"] = "Auto Collect Materials",
    ["Corta, quebra ou colhe conforme o material. Desliga os outros farms"] = "Chops, breaks or picks depending on the material. Turns the other farms off",
    ["Coletar todos"] = "Collect All", ["Ignora a selecao abaixo e coleta os sete"] = "Ignores the selection below and collects all seven",
    ["Selecionar materiais"] = "Select Materials", ["Prioridade dos materiais"] = "Material Priority", ["Ordem dos materiais"] = "Material order",
    ["1 = coleta primeiro. Mesmo numero: vai no mais perto. O que ja esta carregado perto vem antes de viajar pra outra regiao."] = "1 = collected first. Same number: the closest one. Whatever is already loaded nearby comes before traveling to another region.",
    ["Quantidade desejada"] = "Target Amount", ["Meta de cada material"] = "Goal for each material",
    ["Conta o que foi coletado desde o ultimo zerar, nao o que ja estava no inventario. 0 = sem limite."] = "Counts what was collected since the last reset, not what was already in the inventory. 0 = no limit.",
    ["Estado da coleta"] = "Collection Status", ["Zerar contagem"] = "Reset count", ["contagem zerada"] = "count reset",
    ["Gravar diagnostico"] = "Save diagnostics", ["Prompts, tags e pacotes vistos perto de voce -> materiais_<conta>.txt"] = "Prompts, tags and packets seen near you -> materiais_<account>.txt",
    ["nao consegui salvar"] = "couldn't save",
    ["Madeira"] = "Wood", ["Pedra"] = "Stone", ["Cogumelo Selvagem"] = "Wild Mushroom", ["Ervas"] = "Herbs", ["Bambu"] = "Bamboo Pole",
    ["Minerio de Ferro"] = "Iron Ore", ["Lasca de Gelo"] = "Ice Shard",
    ["Raid"] = "Raid", ["Contrato"] = "Contract", ["Boss"] = "Boss", ["Farm"] = "Farm", ["Luta"] = "Fight", ["Geral"] = "General",
    ["Toque no K para esconder"] = "Tap K to hide", ["RShift esconde"] = "RShift hides",
    ["Inicio"] = "Home", ["Liga e acompanha os farms"] = "Turn farms on and follow them",
    ["Farm de contrato"] = "Contract farm", ["Kagemura: ligacao, carro, objeto, loot e volta"] = "Kagemura: call, car, item, loot and back",
    ["Farm de boss"] = "Boss farm", ["Desafios, Mamutes, drops e defesa"] = "Challenges, Mammoths, drops and defense",
    ["Farm de raid"] = "Raid farm",
    ["Raid escolhida na pagina Raid: circulo, ENTRAR, outro servidor e as ondas  (L)"] = "Raid picked on the Raid page: circle, ENTER, other server and the waves  (L)",
    ["Sala de Tons (15 ondas + Ogi) ou Poco Disciplinar (sem fim)"] = "Ton Room (15 waves + Ogi) or Disciplinary Pit (endless)",
    ["Qual raid"] = "Which raid", ["Sala de Tons"] = "Ton Room", ["Poco Disciplinar"] = "Disciplinary Pit",
    ["Entrada"] = "Entrance", ["Gravar circulo aqui"] = "Record circle here",
    ["Fique dentro do circulo da raid escolhida (vermelho = Tons, azul = Poco)"] = "Stand inside the chosen raid's circle (red = Ton, blue = Pit)",
    ["Gravar"] = "Record", ["Conferir"] = "Check", ["Mostra onde o farm acha o circulo"] = "Shows where the farm finds the circle",
    ["Apagar ponto"] = "Delete point", ["Volta a procurar o circulo pelo letreiro"] = "Goes back to finding the circle by its sign",
    ["Apagar"] = "Delete", ["Dentro da raid"] = "Inside the raid", ["Gravar ponto no ar"] = "Record air spot",
    ["Dentro da raid, voe (G) ate o lugar e grave: o farm fica parado ali atirando"] = "Inside the raid, fly (G) to the spot and record: the farm stays there shooting",
    ["Poco: sempre grau SG"] = "Pit: always grade SG", ["Antes do ENTRAR seleciona o ultimo grau (Grau Especial)"] = "Before ENTER picks the last grade (Special Grade)",
    ["Pular a espera entre ondas"] = "Skip the wait between waves", ["Aperta PULAR A ESPERA na tela de onda concluida. No Poco, na onda 10, sai com as recompensas"] = "Presses SKIP WAIT on the wave-cleared screen. In the Pit, at wave 10, leaves with the rewards",
    ["Ficar no ponto gravado"] = "Stay on the recorded spot", ["Desligado: volta a rodear cada inimigo"] = "Off: circles each enemy again",
    ["Apagar ponto no ar"] = "Delete air spot", ["Aviso sem inimigos"] = "No-enemy warning",
    ["Voltar se a raid travar"] = "Leave if the raid gets stuck",
    ["Sem inimigos por (aviso + 60 s) no servidor da raid: teleporta pro principal"] = "No enemies for (warning + 60 s) on the raid server: teleports to the main one",
    ["Como o personagem se move na missao"] = "How the character moves in the mission",
    ["Movimento"] = "Movement", ["Modo"] = "Mode", ["Misto"] = "Mixed", ["Andar"] = "Walk", ["Voar"] = "Fly", ["Velocidade do voo"] = "Fly speed",
    ["Combate"] = "Combat", ["Sem combate"] = "No combat", ["Nao para pra matar maldicoes, so pega o objetivo"] = "Never stops to kill curses, only grabs the objective",
    ["Matar as maldicoes do predio"] = "Kill the building's curses",
    ["Para e mata as maldicoes perto antes de seguir: atira do chao mantendo distancia (use arma de fogo)"] = "Stops and kills nearby curses before moving on: shoots from the ground keeping distance (use a firearm)",
    ["Distancia da maldicao"] = "Distance from curse", ["Raio pra procurar maldicao"] = "Curse search radius",
    ["Jobs do Jujutsu Tech (subir grade)"] = "Jujutsu Tech jobs (rank up)",
    ["Bate ponto no celular e faz os jobs do Ijichi em vez dos contratos do Kagemura"] = "Clocks in on the phone and does Ijichi's jobs instead of Kagemura contracts",
    ["Subir grade"] = "Rank up", ["Pedir aval (vouch)"] = "Ask for a vouch",
    ["Com a barra de grade cheia: acha um feiticeiro de grade acima e conversa (teclas 1, 2...)"] = "With the grade bar full: finds a higher-grade sorcerer and talks (keys 1, 2...)",
    ["Pedir"] = "Ask", ["Grade"] = "Grade", ["Auto missao (historia)"] = "Auto mission (story)",
    ["Segue as missoes do QuestBook: pega com os NPCs, coleta, mata, vai e entrega"] = "Follows the QuestBook: takes quests from NPCs, collects, kills, travels and hands in",
    ["Iniciar"] = "Start", ["Missao"] = "Mission", ["Parar aval / missao"] = "Stop vouch / mission", ["Parar"] = "Stop",
    ["Procurar carro no mapa todo"] = "Search the whole map for the car",
    ["So se o carro do contrato nao for achado. Lento e pode pegar carro errado"] = "Only if the contract car isn't found. Slow and may pick the wrong car",
    ["Bosses"] = "Bosses", ["Escolha quem farmar"] = "Pick who to farm", ["Alvos"] = "Targets",
    ["Maldicao Mamute"] = "Mammoth Curse", ["As quatro areas, ver aba Mamute"] = "The four areas, see the Mammoth tab",
    ["Charm de arma"] = "Weapon charm", ["Entra e sai pelo portao de nevoa"] = "Goes in and out through the mist gate",
    ["Boss de missao"] = "Mission boss", ["Maldicao mais forte das missoes"] = "Strongest curse of the missions",
    ["Desafios"] = "Challenges", ["Tempo para renascer"] = "Respawn time", ["Coletar o drop"] = "Collect the drop",
    ["Remnant e selo depois da luta"] = "Remnant and seal after the fight", ["Gravar boss proximo"] = "Record nearby boss",
    ["Fique perto do prompt Challenge"] = "Stand near the Challenge prompt", ["Procurar no mapa"] = "Search the map",
    ["Varre as regioes atras dos desafios"] = "Sweeps the regions for challenges", ["Procurar"] = "Search",
    ["Gravar portao do Hanami"] = "Record Hanami's gate", ["Fique do lado de FORA, na frente do portao de nevoa do Hanami"] = "Stand OUTSIDE, in front of Hanami's mist gate",
    ["Gravar portao do Jogo"] = "Record Jogo's gate", ["Fique do lado de FORA, na frente do portao de nevoa da caverna do Jogo"] = "Stand OUTSIDE, in front of the mist gate of Jogo's cave",
    ["Gravar altura do Jogo"] = "Record Jogo height", ["Na arena do Jogo, voe (G) na altura boa (abaixo do teto) e grave"] = "In Jogo's arena, fly (G) to a good height (below the ceiling) and record",
    ["Gravar ponto de regenerar (Jogo)"] = "Record heal spot (Jogo)",
    ["Na arena do Jogo, va (G) num canto seguro e grave: com vida baixa o farm vai pra la em vez de subir"] = "In Jogo's arena, go (G) to a safe corner and record: on low health the farm goes there instead of flying up",
    ["Apagar ponto de regenerar (Jogo)"] = "Delete heal spot (Jogo)", ["Jogo: distancia do circulo"] = "Jogo: circle distance",
    ["Jogo: velocidade andando"] = "Jogo: moving speed", ["Apagar portoes gravados"] = "Delete recorded gates",
    ["Mamute"] = "Mammoth", ["18% a cada 30 s para quem esta dentro da area"] = "18% every 30 s for players inside the area",
    ["Caca"] = "Hunt", ["Esperar nas areas"] = "Wait in the areas", ["Somente Mamute"] = "Mammoth only", ["Ignora os desafios"] = "Ignores challenges",
    ["Tempo em cada area"] = "Time in each area", ["Altura sem ponto fixo"] = "Height without a fixed spot", ["Areas"] = "Areas",
    ["Centopeia"] = "Centipede", ["Aranha"] = "Spider", ["Louva-a-deus, volta em 30 min"] = "Mantis, back in 30 min", ["Serpente"] = "Serpent",
    ["Louva-a-deus"] = "Mantis", ["Arma, ataques e energia"] = "Weapon, attacks and energy", ["Arma de fogo"] = "Firearm",
    ["Atirar do alto"] = "Shoot from above", ["Liga sozinho com pistola"] = "Turns on by itself with a pistol",
    ["Altura"] = "Height", ["Distancia"] = "Distance", ["Ataques"] = "Attacks", ["Pesado (R)"] = "Heavy (R)", ["Em todos os farms com combate, depois do combo de M1"] = "In every combat farm, after the M1 combo",
    ["M1 antes do pesado"] = "M1 before heavy", ["Intervalo do pesado"] = "Heavy interval", ["Skills 1 a 4"] = "Skills 1 to 4",
    ["Somente as prontas"] = "Only the ready ones", ["Dominio (5)"] = "Domain (5)", ["Segurar skills"] = "Hold skills", ["Segurar skill 2"] = "Hold skill 2",
    ["Energia e Sukuna"] = "Energy and Sukuna", ["Carregar energia abaixo de"] = "Charge energy below", ["Transformar (7)"] = "Transform (7)",
    ["Le o slot e transforma com a vida baixa"] = "Reads the slot and transforms on low health", ["Vida para transformar"] = "Health to transform",
    ["Sobreviver"] = "Survive", ["Fuga, cura e defesa"] = "Escape, healing and defense", ["Fuga"] = "Escape", ["Fugir abaixo de"] = "Escape below",
    ["Voltar acima de"] = "Return above", ["Altura da fuga"] = "Escape height", ["Curar com CT Invertido"] = "Heal with Reverse CT", ["Defesa"] = "Defense",
    ["Matar maldicoes por perto"] = "Kill nearby curses", ["Fora da luta de boss"] = "Outside boss fights",
    ["Maldicoes antes do Toji"] = "Curses before Toji", ["Na luta e durante a cura"] = "During the fight and while healing", ["Raio na luta do Toji"] = "Radius in Toji fight",
    ["Pontos"] = "Spots", ["Voe ate o lugar, pare e grave"] = "Fly to the place, stop and record", ["Voo"] = "Flight",
    ["Analogico anda, botoes subir e descer"] = "Stick moves, buttons go up and down", ["WASD, Espaco sobe, Ctrl desce  (G)"] = "WASD, Space up, Ctrl down  (G)",
    ["Velocidade"] = "Speed", ["Pontos de luta"] = "Fight spots", ["Ponto"] = "Spot", ["Limpar"] = "Clear",
    ["Ajustes"] = "Settings", ["Viagem"] = "Travel", ["Usar santuarios"] = "Use shrines", ["Ajoelha no mais perto e viaja"] = "Kneels at the nearest one and travels",
    ["Velocidade na luta"] = "Fight speed", ["Velocidade de viagem"] = "Travel speed", ["Protecao"] = "Protection",
    ["Destravar personagem"] = "Unstick character",
    ["Personagem preso/sem andar: tira o voo do hub (inclusive de hub antigo), volta colisao e velocidade"] = "Stuck/can't walk: removes the hub's flight (old hubs too), restores collision and speed",
    ["Destravar"] = "Unstick", ["Anti AFK"] = "Anti AFK", ["Anti stun"] = "Anti stun", ["Equipar arma sozinho (Z)"] = "Auto-equip weapon (Z)",
    ["Diagnostico"] = "Diagnostics", ["Salvar progresso da conta"] = "Save account progress", ["Salvar"] = "Save",
    ["Grade, nivel, rank, missoes e guia -> progresso_<conta>.json"] = "Grade, level, rank, quests and guide -> progresso_<account>.json",
    ["Gravar conversas com NPC"] = "Record NPC conversations",
    ["Grava o que o jogo manda no KaisenTalk (pra automatizar o aval de grade)"] = "Records what the game sends on KaisenTalk (to automate the grade vouch)",
    ["Ligar"] = "Turn on", ["Fechar o hub"] = "Close the hub", ["Desliga tudo"] = "Turns everything off", ["Fechar"] = "Close",
    ["Farmar as maldicoes da missao"] = "Farm the mission's curses",
    ["Mata todas antes de pegar o item e as novas que aparecerem no caminho"] = "Kills them all before grabbing the item, plus new ones that show up on the way",
    ["Continuar farmando depois do item"] = "Keep farming after the item",
    ["So volta pro carro quando parar de aparecer maldicao (ou o timer do carro acabar)"] = "Only goes back to the car once curses stop showing up (or the car timer runs low)",
    ["Sair depois de sem maldicao por"] = "Leave after no curses for", ["Combate inteligente"] = "Smart combat",
    ["Grau especial a partir de"] = "Special grade from", ["Graus do jogo (atributo CurseGrade)"] = "Game grades (CurseGrade attribute)",
    ["1 = Grau 4, 2 = Grau 3, 3 = Grau 2, 4 = Semi-Grau 1, 5 = Grau 1, 6 = Grau Especial. Sempre fica nas costas da maldicao atirando; no grau especial fica mais longe e mudando de lugar."] = "1 = Grade 4, 2 = Grade 3, 3 = Grade 2, 4 = Semi-Grade 1, 5 = Grade 1, 6 = Special Grade. Always stays behind the curse shooting; for special grade it stays farther and keeps moving.",
    ["Distancia da normal (nas costas)"] = "Normal curse distance (behind it)", ["Altura da fuga (area aberta)"] = "Escape height (open area)", ["Fugir de novo se a maldicao chegar a"] = "Flee again if a curse gets within", ["Tempo maximo la em cima"] = "Max time up there", ["Distancia do grau especial"] = "Special grade distance", ["Seguranca"] = "Safety",
    ["Recuar com vida abaixo de"] = "Retreat below health", ["Voltar com vida acima de"] = "Return above health", ["Tempo maximo recuado"] = "Max retreat time",
    ["Automatico"] = "Automatic", ["Boss + contrato (automatico)"] = "Boss + contract (automatic)",
    ["Mata os bosses marcados (o mais perto primeiro) e faz contrato enquanto eles renascem. Contrato comecado nunca e interrompido."] = "Kills the selected bosses (nearest first) and does contracts while they respawn. A started contract is never interrupted.",
    ["Prioridade"] = "Priority", ["Ordem dos bosses"] = "Boss order",
    ["1 = mata primeiro. Bosses com o mesmo numero: vai no mais perto. So vale pros bosses marcados e disponiveis."] = "1 = killed first. Bosses with the same number: nearest first. Only applies to selected, available bosses.",
    ["Gravar altura de viagem"] = "Record travel height", ["Apagar altura de viagem"] = "Clear travel height",
    ["Voe (G) na altura acima das montanhas e grave: pra ir a outro boss/santuario ele sempre sobe ate essa altura, atravessa e desce reto"] = "Fly (G) at a height above the mountains and record it: to go to another boss/shrine it always climbs to this height, crosses and drops straight down",
    ["Volta pro jeito automatico (sobe so o necessario)"] = "Back to automatic (climbs only as needed)",
    ["altura de viagem apagada"] = "travel height cleared",
    ["Gravar inicio do Naoya"] = "Record Naoya start",
    ["Fique em cima do circulo azul (marcador Naoya Zenin BOSS) e grave: ele vai sempre nesse ponto pra iniciar"] = "Stand on the blue circle (Naoya Zenin BOSS marker) and record: it always goes to this spot to start",
    ["Auto farm (voando)"] = "Auto farm (flying)", ["So maldicoes"] = "Curses only",
    ["Sobe numa boa distancia e mata tudo que estiver perto, um por vez. Vida baixa: foge e cura."] = "Flies up at a good distance and kills everything nearby, one at a time. Low health: flees and heals.",
    ["Desligado ataca qualquer NPC perto (inclusive gente da cidade)"] = "Off attacks any nearby NPC (townsfolk included)",
    ["Altura acima do inimigo"] = "Height above the enemy", ["Distancia do inimigo"] = "Distance from the enemy", ["Raio de busca"] = "Search radius",
    ["Folga minima do corpo do boss"] = "Minimum gap from the boss body", ["Sem colisao na luta"] = "No collision in fights",
    ["Seu corpo nao encosta no boss (evita arremessar o boss / ele sair voando)"] = "Your body never touches the boss (stops flinging it / it flying off)",
    ["O ponto e o centro: se mexe em volta dele so ate a distancia abaixo. Desligado: rodeia cada inimigo livre"] = "The point is the center: moves around it only up to the distance below. Off: circles each enemy freely",
    ["Distancia maxima do ponto"] = "Max distance from the point",
    ["Jogo: raio em volta do ponto gravado"] = "Jogo: radius around the recorded point",
    ["Toji no chao (recuando)"] = "Toji on the ground (backing off)",
    ["Prender o boss (posse de rede)"] = "Pin the boss (network ownership)",
    ["Toji: metodo de luta"] = "Toji: fight method", ["Bloq"] = "Block", ["Chao"] = "Ground", ["Longe"] = "Far", ["Lado"] = "Strafe", ["Alto"] = "High",
    ["Toji: resultados dos metodos"] = "Toji: method results", ["Ver"] = "View", ["Toji: zerar resultados"] = "Toji: reset results", ["Zerar"] = "Reset",
    ["Auto testa os 5 metodos (2 lutas cada) e depois usa o de melhor nota. Os danos que voce toma vao pra toji_ataques_<conta>.txt"] = "Auto tests the 5 methods (2 fights each) then uses the best-scoring one. Damage you take goes to toji_ataques_<account>.txt",
    ["Fica baixo e longe do Toji, recuando atirando quando ele avanca. Desligado: circula no alto"] = "Stays low and far from Toji, backing off while shooting when he advances. Off: circles up high",
    ["Distancia do boss (tiro livre)"] = "Boss distance (clear shot)",
    ["Altura acima do terreno (tiro livre)"] = "Height above terrain (clear shot)",
    ["Tiro livre acima do terreno (outros bosses)"] = "Clear shot above terrain (other bosses)",
    ["Maki, Yuta e os outros de area aberta: flutua acima do relevo, so para onde nada tapa o tiro e recua quando ele avanca. Ponto fixo gravado so vale se o boss estiver perto dele com tiro livre"] = "Maki, Yuta and other open-area bosses: floats above terrain, only stops where nothing blocks the shot and backs off when he advances. A recorded fixed point is only used if the boss is near it with a clear shot",
    ["Idioma"] = "Language", ["Dicas"] = "Tips", ["Texto do hub"] = "Hub text",
    ["Use arma de fogo"] = "Use a firearm",
    ["Recomendado equipar arma de fogo (pistola) pra farmar: o contrato mata as maldicoes atirando de longe e boss/raid atiram do alto. Arma corpo a corpo nao alcanca dessa distancia."] = "Equipping a firearm (pistol) is recommended for farming: the contract kills curses by shooting from a distance and boss/raid shoot from above. Melee weapons can't reach from that distance.",
    ["Raid em outro servidor"] = "Raid on another server",
    ["A raid roda em outro servidor: o executor precisa de queue_on_teleport (auto execute) pro hub recarregar sozinho la. Grave o circulo e o ponto no ar na pagina Raid."] = "The raid runs on another server: the executor needs queue_on_teleport (auto execute) so the hub reloads by itself there. Record the circle and the air spot on the Raid page.",
    ["Hanami e Jogo"] = "Hanami and Jogo",
    ["Antes do farm de boss grave os portoes de nevoa (Bosses > Desafios). No Jogo grave tambem a altura (teto baixo) e o ponto de regenerar."] = "Before the boss farm, record the mist gates (Bosses > Challenges). For Jogo also record the height (low ceiling) and the heal spot.",
    ["Varias contas"] = "Multiple accounts",
    ["Pontos e configuracoes valem pra todas as contas (KageHub_config.json). O log e de cada conta: GameDump_<jogo>/hub_log_<conta>.txt."] = "Spots and settings apply to every account (KageHub_config.json). Each account keeps its own log: GameDump_<game>/hub_log_<account>.txt.",
    ["Personagem travado"] = "Stuck character",
    ["Se o boneco ficar preso no ar ou sem andar: Ajustes > Destravar personagem."] = "If the character gets stuck in the air or can't walk: Settings > Unstick character.",
    ["Teclas"] = "Hotkeys", ["P contrato, O boss, L raid, G voo manual, RShift esconde o hub."] = "P contract, O boss, L raid, G manual flight, RShift hides the hub.",
    -- avisos
    ["ligado"] = "on", ["desligado"] = "off", ["parado"] = "stopped", ["pronto"] = "ready", ["sem personagem"] = "no character",
    ["voce esta dentro da raid"] = "you are inside the raid", ["circulo nao achado - grave o ponto"] = "circle not found - record the spot",
    ["ponto apagado"] = "spot deleted", ["ponto no ar apagado"] = "air spot deleted", ["portoes apagados"] = "gates deleted",
    ["procurando no mapa"] = "searching the map", ["nenhum prompt Challenge perto"] = "no Challenge prompt nearby",
    ["achei o prompt"] = "found the prompt", ["sem prompt perto - usei sua posicao"] = "no prompt nearby - used your position",
    ["nao achei o chao embaixo de voce"] = "couldn't find the ground below you", ["ponto de regenerar apagado (volta a subir pra curar)"] = "heal spot deleted (flies up to heal again)",
    ["desligue os farms primeiro"] = "turn the farms off first", ["gravador ja esta ligado"] = "recorder is already on",
    ["executor sem hookmetamethod"] = "executor has no hookmetamethod", ["KaisenTalk nao existe neste servidor"] = "KaisenTalk doesn't exist on this server",
    ["gravando em kaisentalk.txt - converse com o NPC e peca o aval"] = "recording to kaisentalk.txt - talk to the NPC and ask for the vouch",
    ["toque no K para abrir"] = "tap K to open", ["RShift para mostrar"] = "RShift to show", ["continuando o farm de raid neste servidor"] = "resuming the raid farm on this server",
    ["Erro ao carregar"] = "Failed to load", ["pedindo aval - acompanhe na linha do Boss"] = "asking for a vouch - follow it on the Boss line",
    ["auto missao ligada - acompanhe na linha do Boss"] = "auto mission on - follow it on the Boss line",
}
-- textos que mudam (status dos farms, avisos com numeros): troca so o comeco
LANG.prefix = {
    {"Cofre: indo ate o bau (", "Bank: going to the chest ("},
    {"Luta em andamento - esperando o boss reaparecer (", "Fight in progress - waiting for the boss to reappear ("},
    {"Parado no mesmo lugar - destravando (", "Stuck in place - freeing the character ("},
    {"Cofre: procurando o bau no mapa... ", "Bank: searching the map for the chest... "},
    {"Cofre: guardando ", "Bank: storing "},
    {"Cofre: guardado e conferido - ", "Bank: stored and verified - "},
    {"Cofre: o jogo guardou a peca vestida (", "Bank: the game stored the worn piece ("},
    {"peca vestida foi pro cofre: ", "worn piece went to the bank: "},
    {"Cofre: nao guardou ", "Bank: didn't store "},
    {"Cofre: o jogo nao aceita guardar ", "Bank: the game won't store "},
    {"Cofre: bau gravado em ", "Bank: chest recorded at "},
    {"bau gravado: ", "chest recorded: "},
    {"caminho gravado: ", "route recorded: "},
    {"Cofre: seguindo o caminho gravado ", "Bank: following the recorded route "},
    {"Cofre: caminho gravado: ", "Bank: route recorded: "},
    {"salvo: cofre_", "saved: cofre_"},
    {"Cofre: ", "Bank: "},
    {"Matando maldicao (grau ", "Killing curse (grade "}, {"): longe e se mexendo - ", "): far and moving - "}, {" perto", " near"},
    {"Grau especial (", "Special grade ("}, {" nao toma dano - indo no proximo", " takes no damage - going to the next one"}, {"Energia baixa pra cura (", "Low energy to heal ("}, {"Travel pelos santuarios nao funcionou - indo voando direto pelos proximos 10 min", "Shrine travel failed - flying directly for the next 10 min"}, {"Preso no voo - passando por cima (", "Stuck while flying - going over ("}, {"Preso no voo - desistindo desse caminho", "Stuck while flying - giving up this route"}, {" com fisica estranha (vel ", " with weird physics (speed "}, {" no ar) - afastando e esperando assentar", " in the air) - backing off until it settles"},
    {": sem tirar vida ha ", ": no damage for "}, {" s - trocando de posicao (", " s - changing position ("}, {": nada funciona - deixando pra depois", ": nothing works - leaving it for later"}, {"Auto farm: nenhum inimigo em ", "Auto farm: no enemy within "}, {" studs - esperando (", " studs - waiting ("}, {" mortos)", " killed)"},
    {"Auto farm: atacando do alto (", "Auto farm: attacking from above ("}, {" inimigos perto, ", " enemies near, "}, {"Auto farm ligado", "Auto farm on"}, {"inicio do Naoya gravado em ", "Naoya start recorded at "}, {"Indo ao marcador do boss ", "Going to the boss marker "}, {" studs) - pisar nele abre a cutscene", " studs) - stepping on it starts the cutscene"},
    {"Cutscene - indo pra arena com o boss", "Cutscene - going to the arena with the boss"}, {"Pisei no marcador de ", "Stepped on the marker of "}, {" e nada aconteceu", " and nothing happened"}, {"Nao chegou em ", "Did not reach "}, {" studs) - tentando de novo", " studs) - trying again"}, {"Subindo pra altura de viagem (Y ", "Climbing to travel height (Y "}, {"altura de viagem gravada: Y ", "travel height recorded: Y "}, {"AVISO: ", "WARNING: "}, {"Carregando energia pra cura: ", "Charging energy to heal: "},
    {"Carregando energia antes de voltar: ", "Charging energy before going back: "}, {"Energia baixa pra cura (", "Low energy to heal ("}, {", precisa ", ", needs "},
    {"Sem membro (", "Missing limb ("}, {") - armas travadas; curando pra recuperar (custa +40 de energia)", ") - weapons locked; healing to regrow it (+40 energy)"},
    {"CT Invertido nao esta na hotbar - tentando a tecla 6", "Reverse CT is not on the hotbar - trying key 6"},
    {"CT Invertido sem eficiencia (", "Reverse CT out of efficiency ("}, {"/30) - so recarrega fora de luta, cura vai ser fraca", "/30) - only refills out of combat, healing will be weak"},
    {"Braco nao voltou no tempo maximo - continuando assim", "Arm did not come back within the max time - continuing like this"}, {"Indo atras da maldicao (grau ", "Going after the curse (grade "}, {") em outra sala - ", ") in another room - "},
    {"Voltando pela entrada (rastro da missao)", "Going back through the entrance (mission trail)"}, {"Desafio por aproximacao: chegando perto de ", "Proximity challenge: walking up to "},
    {" sem prompt e sem NPC carregado perto do ponto gravado", " has no prompt and no NPC loaded near the recorded spot"}, {"Agora: contrato (missao em andamento - nada interrompe)", "Now: contract (mission in progress - nothing interrupts)"},
    {"Agora: boss - ", "Now: boss - "}, {"Agora: contrato (proximo boss: ", "Now: contract (next boss: "}, {" em ", " in "},
    {"Agora: contrato (nenhum boss disponivel)", "Now: contract (no boss available)"}, {"Perigo (vida ", "Danger (health "}, {"%) - subindo pra curar", "%) - flying up to heal"}, {"%) - fugindo pra longe", "%) - running far away"},
    {"Fugindo pro ponto mais longe das maldicoes (", "Fleeing to the spot farthest from the curses ("}, {" studs) - curando", " studs) - healing"},
    {"Veu no caminho - curando logo abaixo do teto", "Veil in the way - healing just below the ceiling"}, {"Descendo pra luta (vida ", "Going back down to fight (health "}, {"Vida baixa (", "Low health ("}, {"%) - recuando pra curar", "%) - retreating to heal"},
    {"Voltando pra luta (vida ", "Back to the fight (health "}, {"Farm: esperando maldicao nova (", "Farm: waiting for new curses ("}, {" maldicao(oes)", " curse(s)"},
    {"Matando maldicao: ", "Killing curses: "}, {" perto (atirando a ", " near (shooting from "}, {"Sem combate: ignorando as maldicoes", "No combat: ignoring curses"},
    {"Lado limpo (", "Side cleared ("}, {"Porta trancada mesmo: limpando maldicoes", "Door really locked: clearing curses"},
    {"Porta -> andando normal os ultimos metros", "Door -> walking the last meters"}, {"Porta -> ", "Door -> "}, {"Rota: porta para ", "Route: door to "},
    {"Travado - limpando e tentando a porta de novo", "Stuck - clearing and trying the door again"}, {"Caminho errado (veu) - voltando", "Wrong way (veil) - going back"},
    {"Regioes carregadas: ", "Regions loaded: "}, {"Esperando o carro estacionar...", "Waiting for the car to park..."}, {"Indo ate o carro", "Going to the car"},
    {"Aceitando ligacao (E + remotes)", "Accepting the call (E + remotes)"}, {"Jujutsu Tech: batendo ponto (Clock In)", "Jujutsu Tech: clocking in"},
    {"Ja esta com o ponto batido - esperando o Ijichi ligar", "Already clocked in - waiting for Ijichi's call"},
    {"Clock In apertado - esperando o Ijichi ligar", "Clock In pressed - waiting for Ijichi's call"},
    {"Clock In nao achado no celular", "Clock In not found on the phone"}, {"Ponto batido - esperando o Ijichi ligar", "Clocked in - waiting for Ijichi's call"},
    {"Pedindo contrato Kagemura", "Requesting a Kagemura contract"}, {"Pegando objeto: ", "Grabbing item: "}, {"Procurando objeto na area", "Searching the area for the item"},
    {"Loot: ", "Loot: "}, {"Voltando pela porta: ", "Going back through the door: "}, {"Esperando objetivo", "Waiting for the objective"},
    {"Voltando ao carro", "Going back to the car"}, {"Contrato concluido", "Contract done"}, {"Indo ao objeto", "Going to the item"},
    {"Indo a area de busca", "Going to the search area"}, {"Etapa detectada: ", "Detected stage: "}, {"ERRO: ", "ERROR: "}, {"Vida em ", "Health at "},
    {"Indo pelo caminho possivel (", "Taking the walkable path ("}, {"Parou a ", "Stopped "}, {" studs do ponto no alto - seguindo sem esperar", " studs from the high point - moving on"}, {" | na frente: ", " | ahead: "}, {" | pecas com colisao: ", " | colliding parts: "}, {"Sem caminho a pe - indo por cima", "No walking path - going over the top"}, {"Sem caminho a pe - mudando de posicao", "No walking path - repositioning"},
    {"Indo ajoelhar no santuario: ", "Going to kneel at shrine: "}, {"Ajoelhando no santuario", "Kneeling at the shrine"},
    {"Nao achei o santuario perto de voce", "No shrine found near you"}, {"Travel: indo pro santuario ", "Travel: going to shrine "},
    {"Chegou no santuario ", "Reached shrine "}, {"Saindo pela porta: ", "Leaving through the door: "}, {"Saiu da arena", "Left the arena"},
    {"Dentro da sala de ", "Inside the room of "}, {"Desafio do boss aparecendo - aceitando (Y)", "Boss challenge popup - accepting (Y)"},
    {"Poco: grau SG selecionado", "Pit: grade SG selected"}, {"Saindo da boca da caverna antes de voar", "Leaving the cave mouth before flying"},
    {"Nao achei o portao de nevoa pra sair", "Couldn't find the mist gate to leave"}, {"Saindo da sala pelo portao de nevoa (", "Leaving the room through the mist gate ("},
    {"Desafio: chegando andando - ", "Challenge: walking in - "}, {"Desafio: apertando ", "Challenge: pressing "},
    {"Entrou por uma porta - lembrando o caminho de volta", "Went through a door - remembering the way back"},
    {"Vida ok - voltando pro boss", "Health ok - back to the boss"}, {"Coletando: ", "Collecting: "}, {"Drop coletado!", "Drop collected!"}, {"Alvo: ", "Target: "},
    {"Nao consegui entrar na sala de ", "Couldn't enter the room of "}, {"Iniciando o desafio de ", "Starting the challenge of "},
    {"Nao consegui iniciar o desafio de ", "Couldn't start the challenge of "}, {"Desafio de ", "Challenge of "},
    {"Algo na frente do tiro - mudando de posicao", "Something blocks the shot - repositioning"}, {"Subindo pro ponto de tiro (", "Climbing to the shooting spot ("},
    {"Indo ate ", "Going to "}, {"Segurando skill 2 (", "Holding skill 2 ("}, {"Mamute exorcizado! Procurando o drop...", "Mammoth exorcised! Looking for the drop..."},
    {"Nao consegui ler o mapa de regioes", "Couldn't read the region map"}, {"Busca no mapa terminou: ", "Map search finished: "},
    {"Pegando o cache: ", "Grabbing the cache: "}, {"Morto - esperando renascer", "Dead - waiting to respawn"},
    {"Teleportando - o hub recarrega sozinho no outro servidor", "Teleporting - the hub reloads by itself on the other server"},
    {"Onda concluida - pulando a espera", "Wave cleared - skipping the wait"},
    {"Poco: saindo com as recompensas - esperando o jogo levar de volta", "Pit: leaving with the rewards - waiting for the game to take you back"},
    {"Poco: o jogo nao levou de volta - teleportando pro servidor principal", "Pit: the game didn't take you back - teleporting to the main server"},
    {"Poco: onda ", "Pit: wave "},
    {"Raid parada ha muito tempo - voltando pro servidor principal", "Raid idle for too long - going back to the main server"},
    {"Poco: nao consegui confirmar o grau SG - entrando com o que esta marcado", "Pit: couldn't confirm grade SG - entering with the selected one"},
    {"ENTRAR: executor sem getconnections e o hub esta na frente do botao - minimize o hub", "ENTER: executor lacks getconnections and the hub covers the button - minimize the hub"},
    {"ENTRAR por dentro nao pegou - tentando segurar com o mouse", "Internal ENTER didn't work - trying to hold with the mouse"},
    {"ENTRAR aceito - teleportando pro servidor da raid", "ENTER accepted - teleporting to the raid server"},
    {"Circulo da raid nao achado: va ate ele e use Raid > Gravar circulo aqui", "Raid circle not found: go to it and use Raid > Record circle here"},
    {"Indo ao circulo da ", "Going to the circle of "}, {"No circulo - esperando o painel da raid", "In the circle - waiting for the raid panel"},
    {"Painel nao abriu - saindo e pisando no circulo de novo (", "Panel didn't open - stepping out and back into the circle ("},
    {"Painel da raid nao abriu no circulo (", "Raid panel didn't open in the circle ("},
    {"Luta de boss em andamento - terminando antes de sair", "Boss fight in progress - finishing before leaving"},
    {"Sala do Hanami: saindo pelo portao antes de ir pro proximo", "Hanami's room: leaving through the gate before the next one"},
    {"Voltando pro lugar do ", "Going back to the spot of "}, {"Indo esperar Mamute: ", "Going to wait for Mammoth: "}, {"Indo ao desafio: ", "Going to challenge: "},
    {"A outra conta terminou a luta com ", "The other account finished the fight with "}, {"Na arena de ", "Waiting in the arena of "},
    {"Esperando: ", "Waiting: "}, {"Renasceu - voltando", "Respawned - going back"},
    {"Aval conseguido! Agora bata ponto (Contrato > Jobs do Jujutsu Tech) pra fazer a avaliacao", "Vouch obtained! Now clock in (Contract > Jujutsu Tech jobs) for the assessment"},
    {"Grade atual desconhecida ou ja e a maxima", "Current grade unknown or already the highest"}, {"Aval: indo falar com ", "Vouch: going to talk to "},
    {"Conversa com ", "Talking to "}, {"Missao: coletando ", "Mission: collecting "}, {"Missao: terminando a conversa aberta", "Mission: finishing the open dialog"},
    {"Missao: indo pegar a oferta '", "Mission: going to take offer '"}, {"Missao: indo pegar a missao de ", "Mission: going to take the quest from "},
    {"Missao: nao achei ", "Mission: couldn't find "}, {"Missao: nenhuma ativa e ninguem com missao carregado perto (", "Mission: none active and no quest giver loaded nearby ("},
    {"Missao '", "Mission '"}, {"Missao ", "Mission "},
    {"Aviso: o executor nao tem queue_on_teleport - no servidor da raid rode o hub na mao", "Warning: the executor has no queue_on_teleport - run the hub by hand on the raid server"},
    {"circulo gravado em ", "circle recorded at "}, {"circulo (", "circle ("}, {"ponto no ar gravado em ", "air spot recorded at "}, {"raid escolhida: ", "raid picked: "},
    {"voce esta no servidor da raid (PlaceId ", "you are on the raid server (PlaceId "}, {"erro: ", "error: "},
    {"altura do Jogo: ", "Jogo height: "}, {"ponto de regenerar do Jogo gravado em ", "Jogo heal spot recorded at "}, {"portao do ", "gate of "},
    {"destravado (", "unstuck ("}, {"sem andar? Ajustes > Destravar personagem", "can't walk? Settings > Unstick character"}, {"salvo: progresso_", "saved: progresso_"},
}
local function L(s)
    if S.lang == "pt" or type(s) ~= "string" or s == "" then return s end
    local e = LANG.en[s]
    if e then return e end
    for _, p in ipairs(LANG.prefix) do
        if s:sub(1, #p[1]) == p[1] then
            -- tambem traduz um segundo pedaco conhecido no meio (ex.: "Matando maldicao: 3 perto (atirando a 14 studs)")
            local rest = s:sub(#p[1] + 1)
            for _, q in ipairs(LANG.prefix) do
                local c1 = q[1]:sub(1, 1)
                local a = (c1 == " " or c1 == ")" or c1 == "%") and rest:find(q[1], 1, true)
                if a then rest = rest:sub(1, a - 1) .. q[2] .. rest:sub(a + #q[1]) end
            end
            return p[2] .. rest
        end
    end
    return s
end
-- tudo que foi escrito com texto traduzivel: troca de idioma ao vivo
local i18n = {}
local function i18nReg(o, src, up)
    if type(src) == "string" and src ~= "" then i18n[#i18n+1] = {o = o, src = src, up = up, shown = o.Text} end
end
local function applyLang()
    local keep = {}
    for _, it in ipairs(i18n) do if it.o.Parent then keep[#keep+1] = it end end
    i18n = keep
    for _, it in ipairs(i18n) do
        -- so troca se o texto ainda e o original (labels de status ao vivo mudam sozinhos)
        if it.o.Parent and it.o.Text == it.shown then
            local s = L(it.src)
            it.o.Text = it.up and string.upper(s) or s
            it.shown = it.o.Text
        end
    end
end

-- paleta
local C = {
    bg      = Color3.fromRGB(15, 15, 19),
    side    = Color3.fromRGB(19, 19, 24),
    surface = Color3.fromRGB(23, 23, 29),
    raise   = Color3.fromRGB(30, 30, 38),
    line    = Color3.fromRGB(38, 38, 48),
    text    = Color3.fromRGB(232, 232, 238),
    muted   = Color3.fromRGB(138, 138, 152),
    faint   = Color3.fromRGB(90, 90, 104),
    accent  = Color3.fromRGB(124, 108, 255),
    good    = Color3.fromRGB(88, 204, 140),
    off     = Color3.fromRGB(52, 52, 64),
    danger  = Color3.fromRGB(232, 92, 104),
}
local F = {reg = Enum.Font.Gotham, mid = Enum.Font.GothamMedium, bold = Enum.Font.GothamBold}

local function new(cls, props, kids)
    local o = Instance.new(cls)
    for k, v in pairs(props or {}) do o[k] = v end
    for _, c in ipairs(kids or {}) do c.Parent = o end
    return o
end
local function round(r) return new("UICorner", {CornerRadius = UDim.new(0, r)}) end
local function outline(c) return new("UIStroke", {Color = c or C.line, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border}) end
local function tw(o, t, p) TS:Create(o, TweenInfo.new(t, Enum.EasingStyle.Quart, Enum.EasingDirection.Out), p):Play() end
local function label(parent, text, size, color, font, props)
    local up = props and props._up
    if up then props._up = nil end
    local shown = L(text)
    if up and type(shown) == "string" then shown = string.upper(shown) end
    local l = new("TextLabel", {BackgroundTransparency = 1, Text = shown, TextSize = size, TextColor3 = color,
        Font = font or F.reg, TextXAlignment = Enum.TextXAlignment.Left, Parent = parent})
    for k, v in pairs(props or {}) do l[k] = v end
    i18nReg(l, text, up)
    return l
end

-- conexoes no UserInputService feitas pela interface: desligadas no KHUB_KILL (antes sobravam a cada reexecucao)
local uiConns = {}

---------------- JANELA ----------------
-- celular: sem teclado e com toque (ou forcado pela versao mobile)
local MOBILE = env.KHUB_MOBILE == true or (UIS.TouchEnabled and not UIS.KeyboardEnabled)
local W, H = 640, 440
local gui = new("ScreenGui", {Name = "KageHub", ResetOnSpawn = false, DisplayOrder = 999, ZIndexBehavior = Enum.ZIndexBehavior.Sibling})
pcall(function() gui.Parent = (gethui and gethui()) or game:GetService("CoreGui") end)
if not gui.Parent then gui.Parent = pl:WaitForChild("PlayerGui") end

local main = new("Frame", {Size = UDim2.fromOffset(W, H), Position = UDim2.new(0.5, -W / 2, 0.5, -H / 2),
    BackgroundColor3 = C.bg, BorderSizePixel = 0, ClipsDescendants = true, Parent = gui}, {round(10), outline()})

-- topo
local top = new("Frame", {Size = UDim2.new(1, 0, 0, 46), BackgroundTransparency = 1, Parent = main})
new("Frame", {Size = UDim2.new(1, 0, 0, 1), Position = UDim2.new(0, 0, 1, -1), BackgroundColor3 = C.line, BorderSizePixel = 0, Parent = top})
label(top, "KAGE", 15, C.text, F.bold, {Size = UDim2.fromOffset(60, 46), Position = UDim2.fromOffset(18, 0)})
label(top, "hub", 15, C.accent, F.bold, {Size = UDim2.fromOffset(40, 46), Position = UDim2.fromOffset(62, 0)})

-- indicadores dos farms no topo
local pills = {}
local function pill(key, text, x)
    local f = new("Frame", {Size = UDim2.fromOffset(104, 24), Position = UDim2.new(1, x, 0.5, -12), BackgroundColor3 = C.surface,
        BorderSizePixel = 0, Parent = top}, {round(12), outline()})
    local dot = new("Frame", {Size = UDim2.fromOffset(7, 7), Position = UDim2.new(0, 11, 0.5, -3), BackgroundColor3 = C.off,
        BorderSizePixel = 0, Parent = f}, {round(4)})
    label(f, text, 12, C.muted, F.mid, {Size = UDim2.new(1, -26, 1, 0), Position = UDim2.fromOffset(24, 0)})
    pills[key] = dot
end
pill("raid", "Raid", -400)
pill("contract", "Contrato", -290)
pill("boss", "Boss", -180)

local function iconBtn(text, x, hoverCol)
    local b = new("TextButton", {Size = UDim2.fromOffset(28, 28), Position = UDim2.new(1, x, 0.5, -14), BackgroundColor3 = C.bg,
        BackgroundTransparency = 1, Text = text, TextColor3 = C.muted, Font = F.mid, TextSize = 14, AutoButtonColor = false, Parent = top}, {round(6)})
    b.MouseEnter:Connect(function() tw(b, 0.12, {BackgroundTransparency = 0, BackgroundColor3 = C.raise, TextColor3 = hoverCol or C.text}) end)
    b.MouseLeave:Connect(function() tw(b, 0.12, {BackgroundTransparency = 1, TextColor3 = C.muted}) end)
    return b
end
local minB   = iconBtn("—", -68)
local closeB = iconBtn("✕", -38, C.danger)

-- no celular a janela encolhe pra caber na tela
local uiScale = new("UIScale", {Scale = 1, Parent = main})
local function fitScreen()
    local vp = workspace.CurrentCamera.ViewportSize
    local sc = math.min(1, (vp.X - 24) / W, (vp.Y - 70) / H)
    if not MOBILE then sc = math.min(1, sc) end
    uiScale.Scale = math.max(0.45, sc)
    main.Position = UDim2.new(0.5, -W / 2, 0.5, -H / 2 + (MOBILE and 10 or 0))
end
fitScreen()
local fitConn = workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(fitScreen)

do -- arrastar pela barra de cima
    local dragging, start, startPos
    top.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging, start, startPos = true, i.Position, main.Position
            i.Changed:Connect(function() if i.UserInputState == Enum.UserInputState.End then dragging = false end end)
        end
    end)
    uiConns[#uiConns+1] = UIS.InputChanged:Connect(function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
            local d = i.Position - start
            main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end)
end

-- lateral
local side = new("Frame", {Size = UDim2.new(0, 158, 1, -46), Position = UDim2.fromOffset(0, 46), BackgroundColor3 = C.side,
    BorderSizePixel = 0, Parent = main})
new("Frame", {Size = UDim2.new(0, 1, 1, 0), Position = UDim2.new(1, -1, 0, 0), BackgroundColor3 = C.line, BorderSizePixel = 0, Parent = side})
local tabList = new("ScrollingFrame", {Size = UDim2.new(1, -20, 1, -44), Position = UDim2.fromOffset(10, 12), BackgroundTransparency = 1, BorderSizePixel = 0,
    ScrollBarThickness = 2, ScrollBarImageColor3 = C.line, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Parent = side},
    {new("UIListLayout", {Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder})})
local footer = label(side, MOBILE and "Toque no K para esconder" or "RShift esconde", 11, C.faint, F.reg, {Size = UDim2.new(1, -20, 0, 20), Position = UDim2.new(0, 14, 1, -28)})

local body = new("Frame", {Size = UDim2.new(1, -158, 1, -46), Position = UDim2.fromOffset(158, 46), BackgroundTransparency = 1, Parent = main})

local pages, tabs, order = {}, {}, 0
local function selectTab(name)
    for n, p in pairs(pages) do p.Visible = (n == name) end
    for n, t in pairs(tabs) do
        local on = (n == name)
        tw(t.btn, 0.15, {BackgroundTransparency = on and 0 or 1})
        tw(t.txt, 0.15, {TextColor3 = on and C.text or C.muted})
        tw(t.bar, 0.15, {BackgroundTransparency = on and 0 or 1})
    end
end
local function sideHeading(text)
    order = order + 1
    label(tabList, text, 10, C.faint, F.bold, {_up = true, Size = UDim2.new(1, 0, 0, 26), LayoutOrder = order,
        TextYAlignment = Enum.TextYAlignment.Bottom, Position = UDim2.fromOffset(8, 0)})
end
local function page(name, title, subtitle)
    order = order + 1
    local b = new("TextButton", {Size = UDim2.new(1, 0, 0, 32), BackgroundColor3 = C.raise, BackgroundTransparency = 1, Text = "",
        AutoButtonColor = false, LayoutOrder = order, Parent = tabList}, {round(6)})
    local bar = new("Frame", {Size = UDim2.new(0, 2, 0, 14), Position = UDim2.new(0, 0, 0.5, -7), BackgroundColor3 = C.accent,
        BackgroundTransparency = 1, BorderSizePixel = 0, Parent = b}, {round(1)})
    local txt = label(b, name, 13, C.muted, F.mid, {Size = UDim2.new(1, -20, 1, 0), Position = UDim2.fromOffset(14, 0)})
    b.MouseEnter:Connect(function() if not pages[name].Visible then tw(txt, 0.12, {TextColor3 = C.text}) end end)
    b.MouseLeave:Connect(function() if not pages[name].Visible then tw(txt, 0.12, {TextColor3 = C.muted}) end end)

    local p = new("ScrollingFrame", {Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, BorderSizePixel = 0,
        ScrollBarThickness = 2, ScrollBarImageColor3 = C.line, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        Visible = false, Parent = body},
        {new("UIListLayout", {Padding = UDim.new(0, 14), SortOrder = Enum.SortOrder.LayoutOrder}),
         new("UIPadding", {PaddingTop = UDim.new(0, 18), PaddingLeft = UDim.new(0, 20), PaddingRight = UDim.new(0, 20), PaddingBottom = UDim.new(0, 20)})})
    local head = new("Frame", {Size = UDim2.new(1, 0, 0, subtitle and 42 or 24), BackgroundTransparency = 1, LayoutOrder = 0, Parent = p})
    label(head, title or name, 18, C.text, F.bold, {Size = UDim2.new(1, 0, 0, 22)})
    if subtitle then label(head, subtitle, 12, C.muted, F.reg, {Size = UDim2.new(1, 0, 0, 16), Position = UDim2.fromOffset(0, 24)}) end
    pages[name] = p
    tabs[name] = {btn = b, txt = txt, bar = bar}
    b.MouseButton1Click:Connect(function() selectTab(name) end)
    p:SetAttribute("n", 0)
    return p
end

---------------- COMPONENTES ----------------
-- grupo: um bloco com titulo e linhas separadas por divisorias
local function group(p, title)
    local n = p:GetAttribute("n") + 1
    p:SetAttribute("n", n)
    local wrap = new("Frame", {Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1,
        LayoutOrder = n, Parent = p}, {new("UIListLayout", {Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder})})
    if title then label(wrap, title, 10, C.faint, F.bold, {_up = true, Size = UDim2.new(1, 0, 0, 12), LayoutOrder = 0}) end
    local box = new("Frame", {Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = C.surface,
        BorderSizePixel = 0, LayoutOrder = 1, Parent = wrap}, {round(8), outline(),
        new("UIListLayout", {SortOrder = Enum.SortOrder.LayoutOrder})})
    box:SetAttribute("rows", 0)
    return box
end
local function row(box, h)
    local n = box:GetAttribute("rows") + 1
    box:SetAttribute("rows", n)
    local r = new("Frame", {Size = UDim2.new(1, 0, 0, h), BackgroundTransparency = 1, LayoutOrder = n, Parent = box})
    if n > 1 then
        new("Frame", {Size = UDim2.new(1, -28, 0, 1), Position = UDim2.fromOffset(14, 0), BackgroundColor3 = C.line, BorderSizePixel = 0, Parent = r})
    end
    return r
end
local function texts(r, title, desc, rightPad)
    label(r, title, 13, C.text, F.mid, {Size = UDim2.new(1, -(rightPad or 80), 0, desc and 16 or r.Size.Y.Offset),
        Position = UDim2.fromOffset(14, desc and 10 or 0)})
    if desc then
        label(r, desc, 11, C.muted, F.reg, {Size = UDim2.new(1, -(rightPad or 80), 0, 14), Position = UDim2.fromOffset(14, 28),
            TextTruncate = Enum.TextTruncate.AtEnd})
    end
end

local function toggle(box, title, desc, get, set)
    local r = row(box, desc and 52 or 40)
    texts(r, title, desc)
    local sw = new("TextButton", {Size = UDim2.fromOffset(34, 18), Position = UDim2.new(1, -48, 0.5, -9), BackgroundColor3 = C.off,
        Text = "", AutoButtonColor = false, Parent = r}, {round(9)})
    local knob = new("Frame", {Size = UDim2.fromOffset(14, 14), Position = UDim2.fromOffset(2, 2), BackgroundColor3 = C.text,
        BorderSizePixel = 0, Parent = sw}, {round(7)})
    local o = {}
    function o.Set(v, silent)
        tw(sw, 0.16, {BackgroundColor3 = v and C.accent or C.off})
        tw(knob, 0.16, {Position = v and UDim2.fromOffset(18, 2) or UDim2.fromOffset(2, 2)})
        if not silent then set(v) end
    end
    local click = new("TextButton", {Size = UDim2.new(1, 0, 1, 0), BackgroundTransparency = 1, Text = "", Parent = r})
    click.MouseButton1Click:Connect(function() o.Set(not get()) end)
    sw.MouseButton1Click:Connect(function() o.Set(not get()) end)
    o.Set(get(), true)
    return o
end

local function slider(box, title, min, max, step, unit, get, set)
    local r = row(box, 56)
    label(r, title, 13, C.text, F.mid, {Size = UDim2.new(1, -90, 0, 16), Position = UDim2.fromOffset(14, 10)})
    local val = label(r, "", 12, C.muted, F.mid, {Size = UDim2.fromOffset(70, 16), Position = UDim2.new(1, -84, 0, 10),
        TextXAlignment = Enum.TextXAlignment.Right})
    local track = new("Frame", {Size = UDim2.new(1, -28, 0, 4), Position = UDim2.fromOffset(14, 38), BackgroundColor3 = C.off,
        BorderSizePixel = 0, Parent = r}, {round(2)})
    local fill = new("Frame", {Size = UDim2.new(0, 0, 1, 0), BackgroundColor3 = C.accent, BorderSizePixel = 0, Parent = track}, {round(2)})
    local knob = new("Frame", {Size = UDim2.fromOffset(12, 12), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 0, 0.5, 0),
        BackgroundColor3 = C.text, BorderSizePixel = 0, Parent = track}, {round(6)})
    local function show(v)
        local a = math.clamp((v - min) / (max - min), 0, 1)
        fill.Size = UDim2.new(a, 0, 1, 0); knob.Position = UDim2.new(a, 0, 0.5, 0)
        val.Text = (step < 1 and string.format("%.1f", v) or tostring(math.floor(v + 0.5))) .. (unit or "")
    end
    local dragging = false
    local function upd(x)
        local a = math.clamp((x - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1)
        local v = math.floor((min + a * (max - min)) / step + 0.5) * step
        show(v); set(v)
    end
    local hit = new("TextButton", {Size = UDim2.new(1, -16, 0, 20), Position = UDim2.fromOffset(8, 30), BackgroundTransparency = 1, Text = "", Parent = r})
    hit.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            dragging = true upd(i.Position.X)
            local sc = r:FindFirstAncestorOfClass("ScrollingFrame")
            if sc then sc.ScrollingEnabled = false end
        end
    end)
    uiConns[#uiConns+1] = UIS.InputEnded:Connect(function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) then
            dragging = false save()
            local sc = r:FindFirstAncestorOfClass("ScrollingFrame")
            if sc then sc.ScrollingEnabled = true end
        end
    end)
    uiConns[#uiConns+1] = UIS.InputChanged:Connect(function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then upd(i.Position.X) end
    end)
    show(get())
end

local function segmented(box, title, opts, get, set)
    local r = row(box, 44)
    texts(r, title, nil, 230)
    local holder = new("Frame", {Size = UDim2.fromOffset(210, 26), Position = UDim2.new(1, -224, 0.5, -13), BackgroundColor3 = C.bg,
        BorderSizePixel = 0, Parent = r}, {round(6), outline(),
        new("UIListLayout", {FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 2)}),
        new("UIPadding", {PaddingLeft = UDim.new(0, 2), PaddingRight = UDim.new(0, 2), PaddingTop = UDim.new(0, 2), PaddingBottom = UDim.new(0, 2)})})
    local bs = {}
    local function paint()
        for _, o in ipairs(opts) do
            local on = get() == o[1]
            tw(bs[o[1]], 0.12, {BackgroundTransparency = on and 0 or 1, TextColor3 = on and C.text or C.muted})
        end
    end
    for _, o in ipairs(opts) do
        local b = new("TextButton", {Size = UDim2.new(1 / #opts, -2, 1, 0), BackgroundColor3 = C.raise, BackgroundTransparency = 1,
            Text = L(o[2]), TextColor3 = C.muted, Font = F.mid, TextSize = 12, AutoButtonColor = false, Parent = holder}, {round(4)})
        i18nReg(b, o[2])
        bs[o[1]] = b
        b.MouseButton1Click:Connect(function() set(o[1]) paint() save() end)
    end
    paint()
end

local function action(box, title, desc, btnText, cb, danger)
    local r = row(box, desc and 52 or 44)
    texts(r, title, desc, 130)
    local b = new("TextButton", {Size = UDim2.fromOffset(96, 28), Position = UDim2.new(1, -110, 0.5, -14),
        BackgroundColor3 = danger and C.danger or C.raise, Text = L(btnText), TextColor3 = C.text, Font = F.mid, TextSize = 12,
        AutoButtonColor = false, Parent = r}, {round(6), outline(danger and C.danger or C.line)})
    i18nReg(b, btnText)
    b.MouseEnter:Connect(function() tw(b, 0.12, {BackgroundColor3 = danger and Color3.fromRGB(245, 112, 124) or C.line}) end)
    b.MouseLeave:Connect(function() tw(b, 0.12, {BackgroundColor3 = danger and C.danger or C.raise}) end)
    b.MouseButton1Click:Connect(cb)
    return b
end

-- dica: titulo + texto que quebra linha (altura automatica)
local function info(box, title, text)
    local r = row(box, 0)
    r.AutomaticSize = Enum.AutomaticSize.Y
    label(r, title, 13, C.text, F.mid, {Size = UDim2.new(1, -28, 0, 16), Position = UDim2.fromOffset(14, 10)})
    label(r, text, 11, C.muted, F.reg, {Size = UDim2.new(1, -28, 0, 0), Position = UDim2.fromOffset(14, 30),
        AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true})
    new("UIPadding", {PaddingBottom = UDim.new(0, 10), Parent = r})
end

-- linha de status ao vivo (bolinha + texto)
local function liveRow(box)
    local r = row(box, 34)
    local dot = new("Frame", {Size = UDim2.fromOffset(6, 6), Position = UDim2.new(0, 16, 0.5, -3), BackgroundColor3 = C.off,
        BorderSizePixel = 0, Parent = r}, {round(3)})
    local l = label(r, "parado", 12, C.muted, F.reg, {Size = UDim2.new(1, -44, 1, 0), Position = UDim2.fromOffset(30, 0),
        TextTruncate = Enum.TextTruncate.AtEnd})
    return {label = l, dot = dot}
end

-- avisos (canto inferior direito)
local toastBox = new("Frame", {Size = UDim2.new(0, 250, 1, -24), Position = UDim2.new(1, -262, 0, 12), BackgroundTransparency = 1, Parent = gui},
    {new("UIListLayout", {Padding = UDim.new(0, 6), VerticalAlignment = MOBILE and Enum.VerticalAlignment.Top or Enum.VerticalAlignment.Bottom, SortOrder = Enum.SortOrder.LayoutOrder})})
local function notify(title, text)
    local n = new("Frame", {Size = UDim2.new(1, 0, 0, 46), BackgroundColor3 = C.surface, BackgroundTransparency = 1, Parent = toastBox},
        {round(8), outline()})
    local a = label(n, title, 12, C.text, F.bold, {Size = UDim2.new(1, -24, 0, 16), Position = UDim2.fromOffset(12, 7), TextTransparency = 1})
    local b = label(n, text, 11, C.muted, F.reg, {Size = UDim2.new(1, -24, 0, 14), Position = UDim2.fromOffset(12, 24),
        TextTruncate = Enum.TextTruncate.AtEnd, TextTransparency = 1})
    tw(n, 0.2, {BackgroundTransparency = 0}); tw(a, 0.2, {TextTransparency = 0}); tw(b, 0.2, {TextTransparency = 0})
    task.delay(3, function()
        tw(n, 0.25, {BackgroundTransparency = 1}); tw(a, 0.25, {TextTransparency = 1}); tw(b, 0.25, {TextTransparency = 1})
        task.wait(0.3) n:Destroy()
    end)
end

---------------- LIGACAO COM OS FARMS ----------------
local live = {}
local API = {}
API.save = save
-- o que a outra conta gravar chega aqui sem reabrir o hub
task.spawn(function()
    while gui.Parent do task.wait(15) save("pull") end
end)
API.notify = function(a, b) notify(a, b) end

---------------- MOUSE ----------------
-- Com o hub aberto o mouse fica solto (como no ESC) e o hub desenha o proprio cursor.
-- Enquanto voce mexe no hub, o farm nao usa o mouse (continua usando teclas e skills);
-- e os cliques do farm nunca caem em cima da janela.
local GuiSv = game:GetService("GuiService")
local cursorGui = new("ScreenGui", {Name = "KageCursor", ResetOnSpawn = false, IgnoreGuiInset = true, DisplayOrder = 1000})
cursorGui.Parent = gui.Parent
local cursor = new("Frame", {Size = UDim2.fromOffset(18, 18), AnchorPoint = Vector2.new(0.5, 0.5), BackgroundTransparency = 1,
    Visible = false, Parent = cursorGui})
local ring = new("Frame", {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = cursor},
    {round(9), new("UIStroke", {Color = C.text, Thickness = 1.5, Transparency = 0.15})})
local dot = new("Frame", {Size = UDim2.fromOffset(4, 4), Position = UDim2.new(0.5, -2, 0.5, -2), BackgroundColor3 = C.text,
    BorderSizePixel = 0, Parent = cursor}, {round(2)})
-- botao "modal": enquanto visivel o Roblox solta o mouse do centro da tela
local freeMouse = new("TextButton", {Size = UDim2.fromOffset(0, 0), BackgroundTransparency = 1, Text = "", Modal = true, Parent = main})

local mouseState = {botX = -1, botY = -1, botT = 0, userT = 0, hold = 0, iconWas = nil}
local function inset() local i = GuiSv:GetGuiInset() return i.Y end
-- ponto de tela (viewport) esta em cima da janela?
local function overHub(x, y, pad)
    if not (gui.Enabled and main.Visible) then return false end
    pad = pad or 0
    local gy = y - inset()
    local a, b = main.AbsolutePosition, main.AbsoluteSize
    return x >= a.X - pad and x <= a.X + b.X + pad and gy >= a.Y - pad and gy <= a.Y + b.Y + pad
end
local function userBusy() return os.clock() < mouseState.hold end
-- chamado pelos farms antes de cada clique/mira. flexible = pode clicar em outro lugar (M1)
function API.clickAt(x, y, flexible)
    if userBusy() then return nil end
    if overHub(x, y, 12) then
        if not flexible then return nil end
        local v = workspace.CurrentCamera.ViewportSize
        local found
        for _, f in ipairs({{0.2, 0.5}, {0.8, 0.5}, {0.5, 0.8}, {0.5, 0.25}, {0.1, 0.9}, {0.9, 0.9}}) do
            local cx, cy = v.X * f[1], v.Y * f[2]
            if not overHub(cx, cy, 12) then found = {cx, cy} break end
        end
        if not found then return nil end
        x, y = found[1], found[2]
    end
    mouseState.botX, mouseState.botY, mouseState.botT = x, y, os.clock()
    return x, y
end
-- separa o seu mouse do mouse do farm
local function fromBot(m)
    if os.clock() - mouseState.botT > 0.3 then return false end
    local dx = math.abs(m.X - mouseState.botX)
    local dy = math.min(math.abs(m.Y - mouseState.botY), math.abs(m.Y - inset() - mouseState.botY))
    return dx < 4 and dy < 4
end
local function touchAt(i)
    local m = i.Position
    if overHub(m.X, m.Y + inset(), 30) then mouseState.hold = os.clock() + 2.5 end
end
local mouseConn = UIS.InputChanged:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.Touch then touchAt(i) return end
    if i.UserInputType ~= Enum.UserInputType.MouseMovement then return end
    local m = UIS:GetMouseLocation()
    if fromBot(m) then return end
    mouseState.userT = os.clock()
    if overHub(m.X, m.Y, 30) then mouseState.hold = os.clock() + 2 end
end)
local mouseClick = UIS.InputBegan:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.Touch then touchAt(i) return end
    if i.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
    local m = UIS:GetMouseLocation()
    if fromBot(m) then return end
    if overHub(m.X, m.Y, 30) then mouseState.hold = os.clock() + 2.5 end
end)
local cursorConn = RunSv.RenderStepped:Connect(function()
    local open = gui.Enabled and main.Visible and not MOBILE
    freeMouse.Visible = open
    if open then
        -- o jogo pode prender o mouse no centro a cada frame: solta de novo
        if UIS.MouseBehavior ~= Enum.MouseBehavior.Default then UIS.MouseBehavior = Enum.MouseBehavior.Default end
        if mouseState.iconWas == nil then mouseState.iconWas = UIS.MouseIconEnabled end
        UIS.MouseIconEnabled = false
        local m = UIS:GetMouseLocation()
        cursor.Visible = true
        cursor.Position = UDim2.fromOffset(m.X, m.Y)
        local over = overHub(m.X, m.Y)
        local busy = userBusy()
        ring.UIStroke.Color = over and C.accent or C.text
        dot.BackgroundColor3 = over and C.accent or C.text
        cursor.Size = busy and UDim2.fromOffset(16, 16) or UDim2.fromOffset(18, 18)
    elseif cursor.Visible then
        cursor.Visible = false
        if mouseState.iconWas ~= nil then UIS.MouseIconEnabled = mouseState.iconWas mouseState.iconWas = nil end
    end
end)
local statusLog, lastLogged, logDirty = {}, {}, false
local logShape, logT = {}, {}
-- o hub recarrega sozinho a cada servidor (raid) e reescrevia o log do zero: a noite inteira se perdia.
-- Agora comeca com as ultimas 400 linhas do log anterior.
pcall(function()
    local f = "GameDump_" .. game.PlaceId .. "/hub_log_" .. pl.Name .. ".txt"
    if readfile and isfile and isfile(f) then
        local old = {}
        for ln in tostring(readfile(f)):gmatch("[^\n]+") do old[#old+1] = ln end
        for i = math.max(1, #old - 1499), #old do statusLog[#statusLog+1] = old[i] end
        statusLog[#statusLog+1] = "---- hub recarregado " .. os.date("%d/%m %H:%M:%S") .. " ----"
    end
end)
-- historico permanente (nunca apaga): uma linha por evento importante (raid entrou/saiu, inimigos mortos)
function API.history(line)
    pcall(function()
        if not (writefile and appendfile) then return end
        local f = "GameDump_" .. game.PlaceId .. "/historico_" .. pl.Name .. ".txt"
        local s = os.date("%d/%m %H:%M:%S") .. " " .. line .. "\n"
        if isfile and isfile(f) then appendfile(f, s) else writefile(f, s) end
    end)
end
-- alcance da SUA arma de fogo (Titan.WeaponStats.Baked[classe].Range: Bow 140, DualPistols 78, Glock 72); corpo a corpo = nil
function API.gunRange()
    local ok, r = pcall(function()
        local ws = require(game:GetService("ReplicatedStorage").Titan.WeaponStats)
        local b = ws.Baked and ws.Baked[pl:GetAttribute("WeaponChoice")]
        return b and b.Ranged and b.Range
    end)
    return (ok and type(r) == "number" and r > 0) and r or nil
end
---------------- ATAQUE PESADO (R): regra unica de todos os farms ----------------
-- Cada uso vira uma linha em pesado_<conta>.txt com a vida do alvo antes/depois. Duracao e recarga do pesado nao foram
-- medidas (nao estao nos modulos do jogo): b_heavy_cd e so o intervalo do hub.
local HV = {n = 0, last = 0, quiet = 0, file = "GameDump_" .. game.PlaceId .. "/pesado_" .. pl.Name .. ".txt"}
pcall(function()
    if isfile(HV.file) then
        local old = readfile(HV.file)
        if #old > 600000 then writefile(HV.file, (old:sub(-300000):gsub("^[^\n]*\n", ""))) end
    end
end)
function HV.log(farm, line)
    pcall(function()
        local s = string.format("%s [%s] %s\n", os.date("%d/%m %H:%M:%S"), farm, line)
        if isfile(HV.file) then appendfile(HV.file, s) else writefile(HV.file, s) end
    end)
end
function HV.anims()
    local out = {}
    pcall(function()
        for _, t in ipairs(pl.Character:FindFirstChildOfClass("Humanoid"):FindFirstChildOfClass("Animator"):GetPlayingAnimationTracks()) do
            out[tostring(t.Animation.AnimationId):match("%d+") or "?"] = true
        end
    end)
    return out
end
-- acompanha o alvo por 1,5 s. Inclui os tiros que voltam 0,4 s depois do R e o dano de outras contas no mesmo alvo
function HV.watch(o, hp0, before, played)
    local t0, hp, drops, new, seen = os.clock(), hp0, {}, {}, {}
    while os.clock() - t0 < 1.5 do
        task.wait(0.05)
        local t, now = os.clock() - t0, o.h.Health
        if now < hp - 0.01 then drops[#drops+1] = string.format("-%.1f em %.2fs", hp - now, t) end
        hp = now
        if t < 0.45 then
            for id in pairs(HV.anims()) do if not before[id] and not seen[id] then seen[id] = true new[#new+1] = id end end
        end
        if hp <= 0 then break end
    end
    HV.base = {h = o.h, hp = hp, t = os.clock()}
    HV.log(o.farm, string.format("%s | vida %.1f -> %.1f de %.1f | %s | %s | anim nova: %s", o.nm, hp0, hp, o.h.MaxHealth,
        #drops > 0 and table.concat(drops, ", ") or "sem dano", played, #new > 0 and table.concat(new, ",") or "nenhuma"))
end
-- o = {farm, nm, h = Humanoid do alvo, ready() = alcance e tiro livre, aim(press) = mira no alvo (false: mouse em uso)}
-- true = o pesado esta usando a vez: quem chamou nao atira nem usa skill. Nao segura o loop (so os 0,08 s da tecla).
function API.heavy(o)
    if S.b_heavy == false then return false end
    local now = os.clock()
    if now < HV.quiet then o.aim(false) return true end
    HV.n = HV.n + 1
    if HV.n <= (S.b_heavy_after or 4) or now - HV.last <= (S.b_heavy_cd or 3) or o.h.Health <= 0 then HV.due = nil return false end
    if not HV.due or now - (HV.asked or 0) > 1 then HV.due, HV.hold = now, nil end
    HV.asked = now
    local function late(why)
        if now - HV.due > 5 and now - (HV.lateT or 0) > 10 then HV.lateT = now HV.log(o.farm, o.nm .. " | R adiado: " .. why) end
        return false
    end
    if not o.ready() then HV.hold = nil return late("alvo longe ou tiro bloqueado") end
    local c = pl.Character
    if c and c:GetAttribute("busy") then
        -- atirando sem parar, a marca pode nunca cair: depois de 1 s para de atirar ate 0,6 s pra ela baixar
        if now - HV.due < 1 then return false end
        HV.hold = HV.hold or now
        if now - HV.hold < 0.6 then o.aim(false) return true end
        HV.n, HV.last, HV.due, HV.hold = 0, now, nil, nil
        HV.log(o.farm, o.nm .. " | R nao saiu: personagem ocupado (busy)")
        return false
    end
    if o.aim(true) == false then return late("mouse em uso no hub") end
    if o.h.Health <= 0 then return false end
    local hp0, before = o.h.Health, HV.anims()
    local b, played = HV.base, "sem medida do tiro"
    if b and b.h == o.h and os.clock() - b.t > 0.5 then
        played = string.format("so tiro antes: -%.1f em %.1fs", math.max(b.hp - hp0, 0), os.clock() - b.t)
    end
    HV.base = nil
    task.spawn(HV.watch, o, hp0, before, played)
    local V = game:GetService("VirtualInputManager")
    pcall(function() V:SendKeyEvent(true, Enum.KeyCode.R, false, game) end)
    task.wait(0.08)
    pcall(function() V:SendKeyEvent(false, Enum.KeyCode.R, false, game) end)
    HV.n, HV.last, HV.due, HV.hold, HV.quiet = 0, now, nil, nil, os.clock() + 0.35
    return true
end
function API.status(mod, s)
    if live[mod] then live[mod].label.Text = L(s) end
    -- so os numeros mudaram: 1 linha a cada 2 s (antes 10 min de luta apagavam o log inteiro)
    local shape = tostring(s):gsub("[%d%-%+]+", "#")
    if lastLogged[mod] ~= s and not (logShape[mod] == shape and os.clock() - logT[mod] < 2) then
        lastLogged[mod], logShape[mod], logT[mod] = s, shape, os.clock()
        local me = pl.Character and pl.Character:FindFirstChild("HumanoidRootPart")
        statusLog[#statusLog+1] = string.format("%s [%s] %s  @ %s", os.date("%H:%M:%S"), mod, s,
            me and string.format("%.0f,%.0f,%.0f", me.Position.X, me.Position.Y, me.Position.Z) or "?")
        if #statusLog > 2500 then table.remove(statusLog, 1) end
        logDirty = true
    end
end
local logAlive = true
task.spawn(function()
    while logAlive do
        task.wait(3)
        if logDirty and writefile then
            logDirty = false
            -- um log por conta (com varias contas abertas, uma sobrescrevia o log da outra)
            pcall(writefile, "GameDump_" .. game.PlaceId .. "/hub_log_" .. pl.Name .. ".txt", table.concat(statusLog, "\n"))
        end
    end
end)

local function broken(name, err)
    warn("[KageHub] " .. name .. ": " .. tostring(err))
    return {setRunning = function() notify(name, "Erro ao carregar") end, kill = function() end,
        scan = function() end, saveHere = function() return {} end, busy = function() return false end, setArea = function() notify("Auto farm", "Erro ao carregar") end, available = function() return false end, nextReady = function() end, bankParked = function() return false end, saveRaidRing = function() end, saveRaidAir = function() end, raidInfo = function() end,
        matCfg = function() return {sel = {}, prio = {}, goal = {}} end, matList = function() return {} end, matInfo = function() return {} end, matClear = function() end, bankCfg = function() return {sel = {}} end, bankList = function() return {} end, bankNeed = function() return false end, bankWake = function() end,
        bankRecord = function() end, bankDump = function() return false end, bankRoute = function() return "-" end, bankInfo = function() return {pending = 0, chests = 0, stored = 0} end, matDump = function() return false end}
end
local okC, Contract = pcall(ContractModule, API, S)
if not okC then Contract = broken("Contrato", Contract) end
local okB, Boss = pcall(BossModule, API, S)
if not okB then Boss = broken("Boss", Boss) end

local state = {contract = false, boss = false, raid = false, auto = false, area = false, mat = false}
-- MODO AUTOMATICO (boss + contrato): quem manda e o loop do AUTO mais abaixo; aqui so liga/desliga
local AUTO = {cur = nil, offCount = 0}
-- liga/desliga um farm no modulo certo (raid roda dentro do modulo de boss, que tem voo/luta/skills)
local function runFarm(n, v)
    if n == "auto" then
        AUTO.cur, AUTO.offCount = nil, 0
        if not v then Contract.setRunning(false) Boss.setRunning(false, "boss") end
    elseif n == "contract" then Contract.setRunning(v)
    elseif n == "area" then Contract.setArea(v)
    elseif n == "raid" then Boss.setRunning(v, "raid")
    elseif n == "mat" then Boss.setRunning(v, "mat")
    else Boss.setRunning(v, "boss") end
end
local FARM_NAME = {contract = "Contrato", boss = "Boss", raid = "Raid", auto = "Automatico", area = "Auto farm", mat = "Materiais"}
local function anyFarm() return state.contract or state.boss or state.raid or state.auto or state.area or state.mat end
local toggles = {}
local manFly = {on = false}
local manFlyStop
local function paintFarm(name, v)
    if toggles[name] then toggles[name].Set(v, true) end
    if live[name] then tw(live[name].dot, 0.2, {BackgroundColor3 = v and C.good or C.off}) end
    if pills[name] then tw(pills[name], 0.2, {BackgroundColor3 = v and C.good or C.off}) end
end
local function setFarm(name, v)
    if v and manFly.on and manFlyStop then manFlyStop() end
    if v then
        for n, on in pairs(state) do
            if n ~= name and on then
                state[n] = false
                runFarm(n, false)
                paintFarm(n, false)
            end
        end
    end
    state[name] = v
    runFarm(name, v)
    paintFarm(name, v)
    notify(FARM_NAME[name] or name, v and "ligado" or "desligado")
    -- farm de raid fica salvo: o hub recarregado no servidor da raid (e na volta) religa sozinho
    if (S.raid_on == true) ~= state.raid then S.raid_on = state.raid save() end
end
-- loop do modo automatico: um modulo por vez, nunca os dois juntos
--  1) contrato em andamento (carro/missao)      -> so contrato, nada interrompe
--  2) boss marcado disponivel (o mais perto)    -> so boss; fica no boss ate 3 checagens seguidas sem nada
--  3) nada de boss                              -> contrato (pede/espera a ligacao); volta pro boss assim que um ficar disponivel
task.spawn(function()
    local function use(which, why)
        if AUTO.cur ~= which then
            if which == "boss" then Contract.setRunning(false) Boss.setRunning(true, "boss")
            else Boss.setRunning(false, "boss") Contract.setRunning(true) end
            AUTO.cur = which
        end
        if live.auto then live.auto.label.Text = L(why) end
    end
    while gui.Parent do
        task.wait(1)
        if state.auto then
            local okB, bossNow, bossWhy = pcall(Boss.available)
            bossNow = okB and bossNow
            if AUTO.cur == "boss" and pl:GetAttribute("InBossFight") then
                AUTO.offCount = 0
                use("boss", "Agora: boss - " .. tostring(bossWhy or ""))
            elseif pcall(Contract.busy) and Contract.busy() then
                AUTO.offCount = 0
                use("contract", "Agora: contrato (missao em andamento - nada interrompe)")
            elseif bossNow then
                AUTO.offCount = 0
                use("boss", "Agora: boss - " .. tostring(bossWhy or ""))
            elseif AUTO.cur == "boss" and AUTO.offCount < 2 then
                AUTO.offCount = AUTO.offCount + 1     -- 3 checagens sem boss antes de trocar (evita ficar pulando)
            else
                local id, secs = Boss.nextReady()
                use("contract", "Agora: contrato" .. (id and string.format(" (proximo boss: %s em %d:%02d)", id, math.floor(secs / 60), math.floor(secs % 60)) or " (nenhum boss disponivel)"))
            end
        end
    end
end)
-- COFRE com contrato ou auto farm ligado sozinho (boss, raid e automatico fazem a ida dentro do proprio ciclo):
-- entre uma atividade e outra pausa o farm, vai ate o bau, guarda e devolve o farm
local bankNow = 0   -- botao "Guardar tudo agora": ate quando vale o pedido (com os farms desligados)
task.spawn(function()
    while gui.Parent do
        task.wait(0.5)
        local n = state.contract and "contract" or state.area and "area" or state.mat and "mat" or nil
        local okN, need = pcall(Boss.bankNeed)
        -- farms desligados: vai sozinho assim que a peca aparece. So espera a missao que voce mesmo comecou e o menu aberto
        local free = okN and need and not anyFarm()
        if free and os.clock() >= bankNow then
            local okB, busy = pcall(Contract.busy)
            free = okB and not busy and pl:GetAttribute("InMenu") ~= true
            if free then notify("Cofre", "peca nova na mochila - indo guardar no bau") end
        end
        -- contrato ou auto farm ligado com o personagem ainda parado no bau: sai da caverna antes
        local c = n ~= "mat" and n or state.auto and AUTO.cur == "contract" and "contract" or nil
        if c and not (okN and need) and Boss.bankParked() then
            local okB, busy = true, false
            if c == "contract" then okB, busy = pcall(Contract.busy) end
            if okB and not busy then
                runFarm(c, false)
                Boss.bankStart(false)
                local t0 = os.clock()
                while gui.Parent and (state[c] or state.auto and AUTO.cur == "contract") and not Boss.bankDone() and os.clock() - t0 < 60 do task.wait(0.3) end
                Boss.bankStop()
                if gui.Parent and (state[c] or state.auto and AUTO.cur == "contract") then runFarm(c, true) end
            end
        elseif free then
            bankNow = 0
            if manFly.on and manFlyStop then manFlyStop() end
            manFly.bank = true
            Boss.bankStart(true)
            local t0 = os.clock()
            while gui.Parent and not anyFarm() and not Boss.bankDone() and os.clock() - t0 < 300 do task.wait(0.3) end
            Boss.bankStop()
            manFly.bank = false
        elseif n and okN and need then
            local okB, busy = true, false   -- area e materiais: para na hora
            if n == "contract" then okB, busy = pcall(Contract.busy) end
            if okB and not busy then
                runFarm(n, false)
                Boss.bankStart(false)
                local t0 = os.clock()
                while gui.Parent and state[n] and not Boss.bankDone() and os.clock() - t0 < 300 do task.wait(0.3) end
                Boss.bankStop()   -- nao mexe se voce ja ligou outro farm
                if gui.Parent and state[n] then runFarm(n, true) end
            end
        end
    end
end)
-- contrato: com peca esperando, nao pede o proximo antes da ida ao bau (no maximo 20 s, se a ida nao sair)
do
    local since
    function API.bankHold()
        local ok, need = pcall(Boss.bankNeed)
        if not (ok and need) then since = nil return false end
        since = since or os.clock()
        return os.clock() - since < 20
    end
end
local function closeHub()
    S.raid_on = false
    env.KHUB_KILL()
end

---------------- PAGINAS ----------------
sideHeading("Farm")

-- Inicio
local pHome = page("Inicio", "Inicio", "Liga e acompanha os farms")
do
    local g = group(pHome, "Contrato")
    toggles.contract = toggle(g, "Farm de contrato", "Kagemura: ligacao, carro, objeto, loot e volta",
        function() return state.contract end, function(v) setFarm("contract", v) end)
    live.contract = liveRow(g)
    local g2 = group(pHome, "Boss")
    toggles.boss = toggle(g2, "Farm de boss", "Desafios, Mamutes, drops e defesa",
        function() return state.boss end, function(v) setFarm("boss", v) end)
    live.boss = liveRow(g2)
    local gA = group(pHome, "Automatico")
    toggles.auto = toggle(gA, "Boss + contrato (automatico)", "Mata os bosses marcados (o mais perto primeiro) e faz contrato enquanto eles renascem. Contrato comecado nunca e interrompido.",
        function() return state.auto end, function(v) setFarm("auto", v) end)
    live.auto = liveRow(gA)
    local gF = group(pHome, "Auto farm")
    toggles.area = toggle(gF, "Auto farm (voando)", "Sobe numa boa distancia e mata tudo que estiver perto, um por vez. Vida baixa: foge e cura.",
        function() return state.area end, function(v) setFarm("area", v) end)
    live.area = liveRow(gF)
    toggle(gF, "So maldicoes", "Desligado ataca qualquer NPC perto (inclusive gente da cidade)",
        function() return S.a_curse ~= false end, function(v) S.a_curse = v save() end)
    slider(gF, "Altura acima do inimigo", 8, 60, 1, " studs", function() return S.a_h or 25 end, function(v) S.a_h = v end)
    slider(gF, "Distancia do inimigo", 6, 50, 1, " studs", function() return S.a_dist or 18 end, function(v) S.a_dist = v end)
    slider(gF, "Raio de busca", 50, 400, 10, " studs", function() return S.a_rad or 150 end, function(v) S.a_rad = v end)
    local g3 = group(pHome, "Raid")
    toggles.raid = toggle(g3, "Farm de raid", "Raid escolhida na pagina Raid: circulo, ENTRAR, outro servidor e as ondas  (L)",
        function() return state.raid end, function(v) setFarm("raid", v) end)
    live.raid = liveRow(g3)
    local g4 = group(pHome, "Dicas")
    info(g4, "Use arma de fogo", "Recomendado equipar arma de fogo (pistola) pra farmar: o contrato mata as maldicoes atirando de longe e boss/raid atiram do alto. Arma corpo a corpo nao alcanca dessa distancia.")
    info(g4, "Raid em outro servidor", "A raid roda em outro servidor: o executor precisa de queue_on_teleport (auto execute) pro hub recarregar sozinho la. Grave o circulo e o ponto no ar na pagina Raid.")
    info(g4, "Hanami e Jogo", "Antes do farm de boss grave os portoes de nevoa (Bosses > Desafios). No Jogo grave tambem a altura (teto baixo) e o ponto de regenerar.")
    info(g4, "Varias contas", "Pontos e configuracoes valem pra todas as contas (KageHub_config.json). O log e de cada conta: GameDump_<jogo>/hub_log_<conta>.txt.")
    info(g4, "Personagem travado", "Se o boneco ficar preso no ar ou sem andar: Ajustes > Destravar personagem.")
    info(g4, "Teclas", "P contrato, O boss, L raid, G voo manual, RShift esconde o hub.")
end

-- Raid
local pR = page("Raid", "Raid", "Sala de Tons (15 ondas + Ogi) ou Poco Disciplinar (sem fim)")
do
    local g0 = group(pR, "Qual raid")
    segmented(g0, "Raid", {{"ton", "Sala de Tons"}, {"pit", "Poco Disciplinar"}},
        function() return S.r_which or "ton" end, function(v) S.r_which = v save() notify("Raid", "raid escolhida: " .. (v == "pit" and "Poco Disciplinar" or "Sala de Tons")) end)
    local g = group(pR, "Entrada")
    action(g, "Gravar circulo aqui", "Fique dentro do circulo da raid escolhida (vermelho = Tons, azul = Poco)", "Gravar", function()
        local ok, p = pcall(Boss.saveRaidRing)
        if ok and p then
            save()
            notify("Raid", string.format("circulo gravado em %.0f, %.0f, %.0f", p.X, p.Y, p.Z))
        else
            notify("Raid", "sem personagem")
        end
    end)
    action(g, "Conferir", "Mostra onde o farm acha o circulo", "Conferir", function()
        local ok, ring, src, inside, other = pcall(Boss.raidInfo)
        if not ok then notify("Raid", "erro: " .. tostring(ring)) return end
        if other then notify("Raid", "voce esta no servidor da raid (PlaceId " .. tostring(game.PlaceId) .. ")")
        elseif inside then notify("Raid", "voce esta dentro da raid")
        elseif ring then notify("Raid", string.format("circulo (%s): %.0f, %.0f, %.0f", src, ring.X, ring.Y, ring.Z))
        else notify("Raid", "circulo nao achado - grave o ponto") end
    end)
    action(g, "Apagar ponto", "Volta a procurar o circulo pelo letreiro", "Apagar", function()
        if S.fixed then S.fixed[S.r_which == "pit" and "raid_pit" or "raid_ton"] = nil end
        save()
        notify("Raid", "ponto apagado")
    end)
    local g2 = group(pR, "Dentro da raid")
    action(g2, "Gravar ponto no ar", "Dentro da raid, voe (G) ate o lugar e grave: o farm fica parado ali atirando", "Gravar", function()
        local ok, p = pcall(Boss.saveRaidAir)
        if ok and p then
            S.r_camp = true
            save()
            notify("Raid", string.format("ponto no ar gravado em %.0f, %.0f, %.0f", p.X, p.Y, p.Z))
        else
            notify("Raid", "sem personagem")
        end
    end)
    toggle(g0, "Poco: sempre grau SG", "Antes do ENTRAR seleciona o ultimo grau (Grau Especial)",
        function() return S.r_sg ~= false end, function(v) S.r_sg = v save() end)
    toggle(g2, "Pular a espera entre ondas", "Aperta PULAR A ESPERA na tela de onda concluida. No Poco, na onda 10, sai com as recompensas",
        function() return S.r_skip ~= false end, function(v) S.r_skip = v save() end)
    toggle(g2, "Ficar no ponto gravado", "O ponto e o centro: se mexe em volta dele so ate a distancia abaixo. Desligado: rodeia cada inimigo livre",
        function() return S.r_camp ~= false end, function(v) S.r_camp = v save() end)
    slider(g2, "Distancia maxima do ponto", 5, 100, 1, " studs", function() return S.r_leash or 25 end, function(v) S.r_leash = v end)
    action(g2, "Apagar ponto no ar", nil, "Apagar", function()
        local kk = S.r_which == "pit" and "raid_air_pit" or "raid_air"
        if S.fixed then S.fixed[kk] = nil end
        S._deleted = S._deleted or {} S._deleted[kk] = true
        save()
        notify("Raid", "ponto no ar apagado")
    end)
    slider(g2, "Aviso sem inimigos", 30, 300, 10, " s", function() return S.r_idle or 120 end, function(v) S.r_idle = v end)
    toggle(g2, "Voltar se a raid travar", "Sem inimigos por (aviso + 60 s) no servidor da raid: teleporta pro principal",
        function() return S.r_autoleave ~= false end, function(v) S.r_autoleave = v save() end)
end

-- Contrato
local pC = page("Contrato", "Contrato", "Como o personagem se move na missao")
do
    local g = group(pC, "Movimento")
    segmented(g, "Modo", {{"hybrid", "Misto"}, {"walk", "Andar"}, {"fly", "Voar"}},
        function() return S.c_move end, function(v) S.c_move = v end)
    slider(g, "Velocidade do voo", 30, 120, 5, "", function() return S.c_speed end, function(v) S.c_speed = v end)
    local g2 = group(pC, "Combate")
    toggle(g2, "Sem combate", "Nao para pra matar maldicoes, so pega o objetivo",
        function() return S.c_nofight == true end, function(v) S.c_nofight = v save() end)
    toggle(g2, "Farmar as maldicoes da missao", "Mata todas antes de pegar o item e as novas que aparecerem no caminho",
        function() return S.c_kill ~= false end, function(v) S.c_kill = v save() end)
    toggle(g2, "Continuar farmando depois do item", "So volta pro carro quando parar de aparecer maldicao (ou o timer do carro acabar)",
        function() return S.c_farm ~= false end, function(v) S.c_farm = v save() end)
    slider(g2, "Sair depois de sem maldicao por", 5, 60, 5, " s", function() return S.c_linger or 20 end, function(v) S.c_linger = v end)
    slider(g2, "Raio pra procurar maldicao", 50, 400, 10, " studs", function() return S.c_kill_r or 200 end, function(v) S.c_kill_r = v end)
    local gF = group(pC, "Combate inteligente")
    slider(gF, "Grau especial a partir de", 4, 6, 1, "", function() return S.c_sg or 6 end, function(v) S.c_sg = v end)
    info(gF, "Graus do jogo (atributo CurseGrade)", "1 = Grau 4, 2 = Grau 3, 3 = Grau 2, 4 = Semi-Grau 1, 5 = Grau 1, 6 = Grau Especial. Sempre fica nas costas da maldicao atirando; no grau especial fica mais longe e mudando de lugar.")
    slider(gF, "Distancia da normal (nas costas)", 6, 30, 1, " studs", function() return S.c_gun or 12 end, function(v) S.c_gun = v end)
    slider(gF, "Distancia do grau especial", 12, 60, 2, " studs", function() return S.c_far or 28 end, function(v) S.c_far = v end)
    local gH = group(pC, "Seguranca")
    slider(gH, "Recuar com vida abaixo de", 15, 70, 5, "%", function() return S.c_low or 35 end, function(v) S.c_low = v end)
    slider(gH, "Voltar com vida acima de", 50, 100, 5, "%", function() return S.c_safe or 100 end, function(v) S.c_safe = v end)
    slider(gH, "Fugir de novo se a maldicao chegar a", 15, 80, 5, " studs", function() return S.c_flee or 30 end, function(v) S.c_flee = v end)
    slider(gH, "Altura da fuga (area aberta)", 30, 250, 10, " studs", function() return S.c_up or 120 end, function(v) S.c_up = v end)
    slider(gH, "Tempo maximo la em cima", 30, 300, 10, " s", function() return S.c_heal_t or 120 end, function(v) S.c_heal_t = v end)
    toggle(g2, "Jobs do Jujutsu Tech (subir grade)", "Bate ponto no celular e faz os jobs do Ijichi em vez dos contratos do Kagemura",
        function() return S.c_source == "jujutsu" end, function(v) S.c_source = v and "jujutsu" or "kagemura" save() end)
    local gG = group(pC, "Subir grade")
    action(gG, "Pedir aval (vouch)", "Com a barra de grade cheia: acha um feiticeiro de grade acima e conversa (teclas 1, 2...)", "Pedir", function()
        for n, on in pairs(state) do if on then setFarm(n, false) end end
        Boss.setRunning(true, "vouch")
        notify("Grade", "pedindo aval - acompanhe na linha do Boss")
    end)
    action(gG, "Auto missao (historia)", "Segue as missoes do QuestBook: pega com os NPCs, coleta, mata, vai e entrega", "Iniciar", function()
        for n, on in pairs(state) do if on then setFarm(n, false) end end
        Boss.setRunning(true, "quest")
        notify("Missao", "auto missao ligada - acompanhe na linha do Boss")
    end)
    action(gG, "Parar aval / missao", nil, "Parar", function()
        Boss.setRunning(false, "boss")
        notify("Grade", "parado")
    end)
    toggle(g2, "Procurar carro no mapa todo", "So se o carro do contrato nao for achado. Lento e pode pegar carro errado",
        function() return S.c_carscan == true end, function(v) S.c_carscan = v save() end)
end

-- Materiais
do
    local pMat = page("Materiais", "Materiais", "Acha, vai ate la e coleta os materiais do mapa")
    local cfg, items = Boss.matCfg(), Boss.matList()
    local g = group(pMat, "Coleta")
    toggles.mat = toggle(g, "Coletar materiais", "Corta, quebra ou colhe conforme o material. Desliga os outros farms",
        function() return state.mat end, function(v) setFarm("mat", v) end)
    live.mat = liveRow(g)
    toggle(g, "Coletar todos", "Ignora a selecao abaixo e coleta os sete",
        function() return cfg.all == true end, function(v) cfg.all = v save() end)
    local gS = group(pMat, "Selecionar materiais")
    for _, m in ipairs(items) do
        toggle(gS, m.pt, nil, function() return cfg.sel[m.id] == true end, function(v) cfg.sel[m.id] = v save() end)
    end
    local gP = group(pMat, "Prioridade dos materiais")
    info(gP, "Ordem dos materiais", "1 = coleta primeiro. Mesmo numero: vai no mais perto. O que ja esta carregado perto vem antes de viajar pra outra regiao.")
    for _, m in ipairs(items) do
        slider(gP, m.pt, 1, 9, 1, "", function() return cfg.prio[m.id] or 5 end, function(v) cfg.prio[m.id] = v end)
    end
    local gT = group(pMat, "Quantidade desejada")
    info(gT, "Meta de cada material", "Conta o que foi coletado desde o ultimo zerar, nao o que ja estava no inventario. 0 = sem limite.")
    for _, m in ipairs(items) do
        slider(gT, m.pt, 0, 500, 5, "", function() return cfg.goal[m.id] or 0 end, function(v) cfg.goal[m.id] = v end)
    end
    local gC = group(pMat, "Estado da coleta")
    local head = label(row(gC, 34), "", 12, C.text, F.mid, {Size = UDim2.new(1, -28, 1, 0), Position = UDim2.fromOffset(14, 0), TextTruncate = Enum.TextTruncate.AtEnd})
    local lines = {}
    for _, m in ipairs(items) do
        local r = row(gC, 28)
        label(r, m.pt, 12, C.muted, F.mid, {Size = UDim2.new(0.45, -14, 1, 0), Position = UDim2.fromOffset(14, 0)})
        lines[m.id] = label(r, "", 12, C.muted, F.reg, {Size = UDim2.new(0.55, -14, 1, 0), Position = UDim2.new(0.45, 0, 0, 0), TextXAlignment = Enum.TextXAlignment.Right})
    end
    action(gC, "Zerar contagem", nil, "Zerar", function() Boss.matClear() notify("Materiais", "contagem zerada") end)
    action(gC, "Gravar diagnostico", "Prompts, tags e pacotes vistos perto de voce -> materiais_<conta>.txt", "Gravar", function()
        local ok, done = pcall(Boss.matDump)
        notify("Materiais", ok and done and ("salvo: materiais_" .. pl.Name .. ".txt") or "nao consegui salvar")
    end)
    task.spawn(function()
        while gui.Parent do
            if pMat.Visible and main.Visible then
                local pt = S.lang == "pt"
                local ok, inf, cur, st = pcall(Boss.matInfo)
                if ok then
                    head.Text = state.mat and ((cur and cur .. " - " or "") .. tostring(st or "")) or (pt and "parado" or "stopped")
                    for id, l in pairs(lines) do
                        local x = inf[id]
                        if x then
                            -- "~" = parte da contagem nao foi confirmada pelo inventario/aviso (1 por recurso que sumiu)
                            l.Text = string.format("%s%d%s%s", x.sure < x.got and "~" or "", x.got, x.goal > 0 and " / " .. x.goal or "",
                                state.mat and string.format(pt and "  (%d perto)" or "  (%d nearby)", x.near) or "")
                            l.TextColor3 = x.on and C.text or C.faint
                        end
                    end
                end
            end
            task.wait(1)
        end
    end)
end

-- Cofre
do
    local pV = page("Cofre", "Cofre", "Guarda no cofre as pecas que so cabem uma na mochila")
    local function cfg() return Boss.bankCfg() end
    local items = Boss.bankList()
    local g = group(pV, "Armazenamento automatico")
    toggle(g, "Guardar equipamentos no cofre", "Vigia a mochila e guarda as pecas marcadas. Nunca guarda o que esta equipado",
        function() return cfg().on == true end, function(v) cfg().on = v save() Boss.bankWake() end)
    live.bank = liveRow(g)
    toggle(g, "Ir ate o bau quando precisar", "Vai sozinho assim que a peca aparece, mesmo com os farms desligados. Farm de boss: antes de cada boss, se tiver peca dele. Contrato: no fim dele",
        function() return cfg().go ~= false end, function(v) cfg().go = v save() end)
    action(g, "Guardar tudo agora", "Tambem o que ja esta na mochila. Com os farms desligados vai ate o bau e fica la", "Guardar", function()
        if not cfg().on then notify("Cofre", "ligue Guardar equipamentos no cofre primeiro") return end
        Boss.bankWake()
        local ok, x = pcall(Boss.bankInfo)
        if ok and x.pending == 0 then notify("Cofre", "nenhuma peca marcada na mochila") return end
        bankNow = os.clock() + 60
        notify("Cofre", "guardando as pecas da mochila")
    end)
    action(g, "Gravar caminho ate o bau", "Fora da caverna clique pra comecar, ande ate o bau e clique de novo do lado dele", "Iniciar / Parar", function()
        local ok, txt = pcall(Boss.bankRoute)
        notify("Cofre", ok and tostring(txt) or "nao consegui gravar")
    end)
    local gI = group(pV, "Situacao")
    local lines = {}
    for _, k in ipairs({"bag", "remote", "used", "chest", "stored"}) do
        lines[k] = label(row(gI, 28), "", 12, C.muted, F.reg, {Size = UDim2.new(1, -28, 1, 0), Position = UDim2.fromOffset(14, 0), TextTruncate = Enum.TextTruncate.AtEnd})
    end
    action(gI, "Gravar bau aqui", "Fique ao lado do bau Armazenamento (ate 30 studs)", "Gravar", function()
        local ok, p, txt = pcall(Boss.bankRecord)
        notify("Cofre", ok and p and ("bau gravado: " .. tostring(txt)) or "nenhum bau perto de voce")
    end)
    action(gI, "Tentar de novo agora", "Zera as esperas de cofre cheio e de falha", "Tentar", function() Boss.bankWake() notify("Cofre", "esperas zeradas") end)
    action(gI, "Gravar diagnostico", "Mochila, baus e respostas do cofre -> cofre_<conta>.txt", "Gravar", function()
        local ok, done = pcall(Boss.bankDump)
        notify("Cofre", ok and done and ("salvo: cofre_" .. pl.Name .. ".txt") or "nao consegui salvar")
    end)
    local paint = {}
    local function pick(f)
        for _, it in ipairs(items) do
            cfg().sel[it.id] = f(it)
            paint[it.id].Set(f(it), true)
        end
        save()
    end
    local gQ = group(pV, "Selecao rapida")
    action(gQ, "So pecas de boss", "Camisas, calcas e acessorios de boss (sem armas)", "Marcar", function() pick(function(it) return it.boss and it.kind ~= "Weapon" end) end)
    action(gQ, "Todas as roupas e acessorios", "Armas continuam desmarcadas", "Marcar", function() pick(function(it) return it.kind ~= "Weapon" end) end)
    action(gQ, "Nenhuma", nil, "Limpar", function() pick(function() return false end) end)
    if #items == 0 then info(gQ, "Lista vazia", "Nao consegui ler Titan.Items neste servidor. Reabra o hub depois que o jogo carregar.") end
    for _, k in ipairs({{"Shirt", "Camisas e capas"}, {"Pants", "Calcas"}, {"Accessory", "Acessorios e colares"}, {"Weapon", "Armas"}}) do
        local gK
        for _, it in ipairs(items) do
            if it.kind == k[1] then
                gK = gK or group(pV, k[2])
                paint[it.id] = toggle(gK, it.name, nil, function() return cfg().sel[it.id] == true end, function(v) cfg().sel[it.id] = v save() end)
            end
        end
    end
    task.spawn(function()
        while gui.Parent do
            if pV.Visible and main.Visible then
                local pt = S.lang == "pt"
                local ok, x = pcall(Boss.bankInfo)
                if ok then
                    lines.bag.Text = x.read and string.format(pt and "Mochila lida: %d peca(s) pra guardar" or "Bag read: %d piece(s) to store", x.pending)
                        or (pt and "Mochila ainda nao lida" or "Bag not read yet")
                    lines.remote.Text = (pt and "Cofre de longe: " or "Remote bank: ")
                        .. (x.remote == true and (pt and "funciona" or "works") or x.remote == false and (pt and "nao funciona, vai ate o bau" or "doesn't work, travels to the chest")
                            or (pt and "ainda nao testado" or "not tested yet"))
                    lines.used.Text = x.used and string.format(pt and "Espacos usados no cofre: %d / %s" or "Bank spaces used: %d / %s", x.used, tostring(x.spaces))
                        or (pt and "Espacos do cofre: aparece depois do primeiro pedido" or "Bank spaces: shown after the first request")
                    lines.chest.Text = (pt and "Baus conhecidos: " or "Known chests: ") .. x.chests
                        .. (x.rec and string.format(pt and " - GRAVANDO caminho (%d pontos)" or " - RECORDING route (%d points)", x.rec)
                            or string.format(pt and " - com caminho gravado: %d" or " - with a recorded route: %d", x.routes))
                    lines.stored.Text = (pt and "Guardados nesta sessao: " or "Stored this session: ") .. x.stored
                end
            end
            task.wait(1)
        end
    end)
end

-- Bosses
local pB = page("Bosses", "Bosses", "Escolha quem farmar")
do
    local g = group(pB, "Alvos")
    S.bosses = S.bosses or {}
    S.bosses.ogi = false
    for _, b in ipairs({
        {"mammoth", "Maldicao Mamute", "As quatro areas, ver aba Mamute"},
        {"toji", "Toji Fushiguro", "Charm de arma"},
        {"yuta", "Yuta Okkotsu", nil},
        {"maki", "Maki Zen'in", nil},
        {"meimei", "Mei Mei", nil},
        {"hanami", "Hanami", "Entra e sai pelo portao de nevoa"},
        {"jogo", "Jogo", nil},
        {"naoya", "Naoya Zen'in", nil},
        {"choso", "Choso", nil},
        {"mission", "Boss de missao", "Maldicao mais forte das missoes"},
    }) do
        toggle(g, b[2], b[3], function() return S.bosses[b[1]] ~= false end, function(v) S.bosses[b[1]] = v save() end)
    end
    -- prioridade: 1 = vai primeiro. Mesmo numero = o mais perto primeiro.
    local gP = group(pB, "Prioridade")
    S.b_prio = S.b_prio or {toji = 1, naoya = 2}
    info(gP, "Ordem dos bosses", "1 = mata primeiro. Bosses com o mesmo numero: vai no mais perto. So vale pros bosses marcados e disponiveis.")
    for _, b in ipairs({{"toji", "Toji Fushiguro"}, {"naoya", "Naoya Zen'in"}, {"yuta", "Yuta Okkotsu"}, {"maki", "Maki Zen'in"},
        {"meimei", "Mei Mei"}, {"hanami", "Hanami"}, {"jogo", "Jogo"}, {"choso", "Choso"}}) do
        slider(gP, b[2], 1, 9, 1, "", function() return S.b_prio[b[1]] or 5 end, function(v) S.b_prio[b[1]] = v end)
    end
    local g2 = group(pB, "Desafios")
    slider(g2, "Tempo para renascer", 1, 30, 1, " min", function() return S.b_respawn or 5 end, function(v) S.b_respawn = v end)
    toggle(g2, "Coletar o drop", "Remnant e selo depois da luta",
        function() return S.b_loot ~= false end, function(v) S.b_loot = v save() end)
    action(g2, "Gravar boss proximo", "Fique perto do prompt Challenge", "Gravar", function()
        local ok, found = pcall(Boss.saveHere)
        notify("Boss", (ok and found and #found > 0) and (table.concat(found, ", ") .. " gravado") or "nenhum prompt Challenge perto")
    end)
    action(g2, "Procurar no mapa", "Varre as regioes atras dos desafios", "Procurar", function()
        Boss.scan() notify("Boss", "procurando no mapa")
    end)
    -- portao de cada boss gravado por voce: o prompt "Pass through the mist" mais perto + onde voce esta (lado de fora)
    local function recordGate(id, label)
        local c = game.Players.LocalPlayer.Character
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if not r then notify("Boss", "sem personagem") return end
        local best
        for _, o in ipairs(workspace:GetDescendants()) do
            if o:IsA("ProximityPrompt") and (o:GetAttribute("MistGatePrompt") or tostring(o.ActionText):lower():find("through the mist", 1, true)) then
                local par = o.Parent
                local p = par and (par:IsA("BasePart") and par.Position or par:IsA("Attachment") and par.WorldPosition)
                if p and (p - r.Position).Magnitude < 30 and (not best or (p - r.Position).Magnitude < (best - r.Position).Magnitude) then best = p end
            end
        end
        local g, me = best or r.Position, r.Position
        local function f(x) return math.floor(x * 10) / 10 end
        S.fixed = S.fixed or {}
        S.fixed["gate_" .. id] = {f(g.X), f(g.Y), f(g.Z), f(me.X), f(me.Y), f(me.Z)}
        save()
        notify("Boss", string.format("portao do %s gravado (%s) em %.0f, %.0f, %.0f", label, best and "achei o prompt" or "sem prompt perto - usei sua posicao", g.X, g.Y, g.Z))
    end
    action(g2, "Gravar portao do Hanami", "Fique do lado de FORA, na frente do portao de nevoa do Hanami", "Gravar", function() recordGate("hanami", "Hanami") end)
    action(g2, "Gravar portao do Jogo", "Fique do lado de FORA, na frente do portao de nevoa da caverna do Jogo", "Gravar", function() recordGate("jogo", "Jogo") end)
    action(g2, "Gravar inicio do Naoya", "Fique em cima do circulo azul (marcador Naoya Zenin BOSS) e grave: ele vai sempre nesse ponto pra iniciar", "Gravar", function()
        local c = game.Players.LocalPlayer.Character
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if not r then notify("Boss", "sem personagem") return end
        local p = r.Position
        S.fixed = S.fixed or {}
        S.fixed.start_naoya = {math.floor(p.X * 10) / 10, math.floor(p.Y * 10) / 10, math.floor(p.Z * 10) / 10}
        save()
        notify("Boss", string.format("inicio do Naoya gravado em %.0f, %.0f, %.0f", p.X, p.Y, p.Z))
    end)
    action(g2, "Gravar altura de viagem", "Voe (G) na altura acima das montanhas e grave: pra ir a outro boss/santuario ele sempre sobe ate essa altura, atravessa e desce reto", "Gravar", function()
        local c = game.Players.LocalPlayer.Character
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if not r then notify("Boss", "sem personagem") return end
        S.b_cruise_y = math.floor(r.Position.Y)
        if S._deleted then S._deleted.b_cruise_y = nil end
        save()
        notify("Boss", string.format("altura de viagem gravada: Y %d", S.b_cruise_y))
    end)
    action(g2, "Apagar altura de viagem", "Volta pro jeito automatico (sobe so o necessario)", "Apagar", function()
        S.b_cruise_y = nil
        S._deleted = S._deleted or {} S._deleted.b_cruise_y = true
        save()
        notify("Boss", "altura de viagem apagada")
    end)
    action(g2, "Gravar altura do Jogo", "Na arena do Jogo, voe (G) na altura boa (abaixo do teto) e grave", "Gravar", function()
        local c = game.Players.LocalPlayer.Character
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if not r then notify("Boss", "sem personagem") return end
        local rp = RaycastParams.new()
        rp.FilterType = Enum.RaycastFilterType.Exclude
        rp.FilterDescendantsInstances = {c}
        local hit = workspace:Raycast(r.Position, Vector3.new(0, -200, 0), rp)
        if not hit then notify("Boss", "nao achei o chao embaixo de voce") return end
        S.b_jogo_h = math.floor((r.Position.Y - hit.Position.Y) * 10) / 10
        save()
        notify("Boss", string.format("altura do Jogo: %.1f acima do chao", S.b_jogo_h))
    end)
    action(g2, "Gravar ponto de regenerar (Jogo)", "Na arena do Jogo, va (G) num canto seguro e grave: com vida baixa o farm vai pra la em vez de subir", "Gravar", function()
        local c = game.Players.LocalPlayer.Character
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if not r then notify("Boss", "sem personagem") return end
        S.fixed = S.fixed or {}
        S.fixed.jogo_heal = {r.Position.X, r.Position.Y, r.Position.Z}
        save()
        notify("Boss", string.format("ponto de regenerar do Jogo gravado em %.0f, %.0f, %.0f", r.Position.X, r.Position.Y, r.Position.Z))
    end)
    action(g2, "Apagar ponto de regenerar (Jogo)", nil, "Apagar", function()
        if S.fixed then S.fixed.jogo_heal = nil end
        save()
        notify("Boss", "ponto de regenerar apagado (volta a subir pra curar)")
    end)
    segmented(g2, "Toji: metodo de luta", {{"auto", "Auto"}, {"chao", "Chao"}, {"longe", "Longe"}, {"lateral", "Lado"}, {"alto", "Alto"}, {"bloqueio", "Bloq"}},
        function() return S.b_toji_method or "auto" end, function(v) S.b_toji_method = v save() end)
    action(g2, "Toji: resultados dos metodos", "Auto testa os 5 metodos (2 lutas cada) e depois usa o de melhor nota. Os danos que voce toma vao pra toji_ataques_<conta>.txt", "Ver", function()
        local ok, lines = pcall(Boss.tojiReport)
        if ok and lines then
            for _, ln in ipairs(lines) do notify("Toji", ln) end
            pcall(writefile, "GameDump_" .. game.PlaceId .. "/toji_metodos.txt", table.concat(lines, "\n"))
        end
    end)
    action(g2, "Toji: zerar resultados", nil, "Zerar", function()
        pcall(Boss.tojiReset)
        save()
        notify("Toji", "resultados zerados - o Auto testa tudo de novo")
    end, true)
    toggle(g2, "Toji no chao (recuando)", "Fica baixo e longe do Toji, recuando atirando quando ele avanca. Desligado: circula no alto",
        function() return S.b_toji_ground ~= false end, function(v) S.b_toji_ground = v save() end)
    toggle(g2, "Prender o boss (posse de rede)", "Todos os bosses: quando a fisica do boss fica com o seu cliente (isnetworkowner), prende ele parado. Quando e do servidor, nao faz nada",
        function() return S.b_pin ~= false and S.b_toji_freeze ~= false end, function(v) S.b_pin = v S.b_toji_freeze = v save() end)
    toggle(g2, "Tiro livre acima do terreno (outros bosses)", "Maki, Yuta e os outros de area aberta: flutua acima do relevo, so para onde nada tapa o tiro e recua quando ele avanca. Ponto fixo gravado so vale se o boss estiver perto dele com tiro livre",
        function() return S.b_smart_spot ~= false end, function(v) S.b_smart_spot = v save() end)
    slider(g2, "Distancia do boss (tiro livre)", 15, 60, 1, " studs", function() return S.b_kite_dist or 30 end, function(v) S.b_kite_dist = v save() end)
    slider(g2, "Altura acima do terreno (tiro livre)", 2, 25, 1, " studs", function() return S.b_kite_h or 8 end, function(v) S.b_kite_h = v save() end)
    slider(g2, "Jogo: raio em volta do ponto gravado", 4, 15, 1, " studs", function() return S.b_jogo_pr or 15 end, function(v) S.b_jogo_pr = v save() end)
    slider(g2, "Jogo: distancia do circulo", 8, 40, 1, " studs", function() return S.b_jogo_r or 18 end, function(v) S.b_jogo_r = v save() end)
    slider(g2, "Jogo: velocidade andando", 10, 90, 5, " studs/s", function() return S.b_jogo_spd or 45 end, function(v) S.b_jogo_spd = v save() end)
    action(g2, "Apagar portoes gravados", nil, "Apagar", function()
        if S.fixed then S.fixed.gate_hanami = nil S.fixed.gate_jogo = nil end
        S.gates = nil
        save()
        notify("Boss", "portoes apagados")
    end)
end

-- Mamute
local pM = page("Mamute", "Mamute", "18% a cada 30 s para quem esta dentro da area")
do
    local g = group(pM, "Caca")
    toggle(g, "Esperar nas areas", nil, function() return S.b_mammoth_hunt ~= false end, function(v) S.b_mammoth_hunt = v save() end)
    toggle(g, "Somente Mamute", "Ignora os desafios", function() return S.b_mammoth_only == true end, function(v) S.b_mammoth_only = v save() end)
    slider(g, "Tempo em cada area", 2, 20, 1, " min", function() return S.b_mam_wait or 6 end, function(v) S.b_mam_wait = v end)
    slider(g, "Altura sem ponto fixo", 25, 90, 5, "", function() return S.b_mam_h or 45 end, function(v) S.b_mam_h = v end)
    local g2 = group(pM, "Areas")
    S.b_mplaces = S.b_mplaces or {}
    for _, mp in ipairs({
        {"school", "Abandoned High School", "Centopeia"},
        {"hospital", "Old Hospital", "Aranha"},
        {"cedar", "Cedar Deep", "Louva-a-deus, volta em 30 min"},
        {"lake", "Frozen Lake", "Serpente"},
    }) do
        toggle(g2, mp[2], mp[3], function() return S.b_mplaces[mp[1]] ~= false end, function(v) S.b_mplaces[mp[1]] = v save() end)
    end
end

sideHeading("Luta")

-- Combate
local pK = page("Combate", "Combate", "Arma, ataques e energia")
do
    local g = group(pK, "Arma de fogo")
    toggle(g, "Atirar do alto", "Liga sozinho com pistola",
        function()
            if S.b_ranged ~= nil then return S.b_ranged end
            local w = tostring((pl.Character and pl.Character:GetAttribute("Weapon")) or ""):lower()
            return (w:find("pistol") or w:find("gun") or w:find("rifle") or w:find("bow")) and true or false
        end, function(v) S.b_ranged = v save() end)
    slider(g, "Altura", 8, 80, 1, "", function() return S.b_gun_h or 12 end, function(v) S.b_gun_h = v end)
    slider(g, "Distancia", 8, 60, 1, "", function() return S.b_gun_dist or 22 end, function(v) S.b_gun_dist = v end)
    slider(g, "Folga minima do corpo do boss", 4, 30, 1, " studs", function() return S.b_min_gap or 10 end, function(v) S.b_min_gap = v end)
    toggle(g, "Sem colisao na luta", "Seu corpo nao encosta no boss (evita arremessar o boss / ele sair voando)",
        function() return S.b_fight_noclip ~= false end, function(v) S.b_fight_noclip = v save() end)
    local g2 = group(pK, "Ataques")
    toggle(g2, "Pesado (R)", "Em todos os farms com combate, depois do combo de M1", function() return S.b_heavy ~= false end, function(v) S.b_heavy = v save() end)
    slider(g2, "M1 antes do pesado", 1, 10, 1, "", function() return S.b_heavy_after or 4 end, function(v) S.b_heavy_after = v end)
    slider(g2, "Intervalo do pesado", 1, 10, 0.5, " s", function() return S.b_heavy_cd or 3 end, function(v) S.b_heavy_cd = v end)
    toggle(g2, "Skills 1 a 4", "Somente as prontas", function() return S.b_skills end, function(v) S.b_skills = v save() end)
    toggle(g2, "Dominio (5)", nil, function() return S.b_domain end, function(v) S.b_domain = v save() end)
    slider(g2, "Segurar skills", 0, 2, 0.1, " s", function() return S.b_hold or 0.3 end, function(v) S.b_hold = v end)
    slider(g2, "Segurar skill 2", 0.5, 4, 0.1, " s", function() return S.b_hold2 or 1.5 end, function(v) S.b_hold2 = v end)
    local g3 = group(pK, "Energia e Sukuna")
    slider(g3, "Carregar energia abaixo de", 5, 60, 5, "%", function() return S.b_ce_low or 25 end, function(v) S.b_ce_low = v end)
    toggle(g3, "Transformar (7)", "Le o slot e transforma com a vida baixa",
        function()
            if S.b_sukuna == nil then return tostring(pl:GetAttribute("Special") or ""):lower():find("sukuna") ~= nil end
            return S.b_sukuna
        end, function(v) S.b_sukuna = v save() end)
    slider(g3, "Vida para transformar", 5, 40, 1, "%", function() return S.b_suk_hp or 19 end, function(v) S.b_suk_hp = v end)
end

-- Sobrevivencia
local pV = page("Sobreviver", "Sobreviver", "Fuga, cura e defesa")
do
    local g = group(pV, "Fuga")
    slider(g, "Fugir abaixo de", 10, 70, 5, "%", function() return S.b_low end, function(v) S.b_low = v end)
    slider(g, "Voltar acima de", 50, 100, 5, "%", function() return S.b_safe end, function(v) S.b_safe = v end)
    slider(g, "Altura da fuga", 60, 300, 10, "", function() return S.b_height end, function(v) S.b_height = v end)
    toggle(g, "Curar com CT Invertido", nil, function() return S.b_heal end, function(v) S.b_heal = v save() end)
    local g2 = group(pV, "Defesa")
    toggle(g2, "Matar maldicoes por perto", "Fora da luta de boss", function() return S.b_defend ~= false end, function(v) S.b_defend = v save() end)
    slider(g2, "Distancia", 15, 100, 5, "", function() return S.b_defend_r or 45 end, function(v) S.b_defend_r = v end)
    toggle(g2, "Maldicoes antes do Toji", "Na luta e durante a cura", function() return S.b_curse_first ~= false end, function(v) S.b_curse_first = v save() end)
    slider(g2, "Raio na luta do Toji", 50, 300, 10, "", function() return S.b_curse_r or 150 end, function(v) S.b_curse_r = v end)
end

-- Pontos (voo manual + pontos fixos)
local pP = page("Pontos", "Pontos", "Voe ate o lugar, pare e grave")
local flyToggle, manFlyStart
do
    function manFlyStop()
        manFly.on = false
        if manFly.bv then manFly.bv:Destroy() manFly.bv = nil end
        if manFly.bg then manFly.bg:Destroy() manFly.bg = nil end
        if flyToggle then flyToggle.Set(false, true) end
    end
    function manFlyStart()
        local r = pl.Character and pl.Character:FindFirstChild("HumanoidRootPart")
        if not r then return end
        if anyFarm() then notify("Voo", "desligue os farms primeiro") if flyToggle then flyToggle.Set(false, true) end return end
        manFlyStop()   -- nunca dois voos ao mesmo tempo: o antigo ficava preso no corpo
        manFly.on = true
        manFly.bv = new("BodyVelocity", {Name = "KageManV", MaxForce = Vector3.new(1e9, 1e9, 1e9), Velocity = Vector3.zero, Parent = r})
        manFly.bg = new("BodyGyro", {Name = "KageManG", MaxTorque = Vector3.new(1e9, 1e9, 1e9), P = 9e4, CFrame = r.CFrame, Parent = r})
        if flyToggle then flyToggle.Set(true, true) end
    end
    local g = group(pP, "Voo")
    flyToggle = toggle(g, "Voar", MOBILE and "Analogico anda, botoes subir e descer" or "WASD, Espaco sobe, Ctrl desce  (G)",
        function() return manFly.on end, function(v) if v then manFlyStart() else manFlyStop() end end)
    slider(g, "Velocidade", 20, 150, 5, "", function() return S.manspeed or 60 end, function(v) S.manspeed = v end)

    local g2 = group(pP, "Pontos de luta")
    S.fixed = S.fixed or {}
    local paints = {}
    task.spawn(function() while gui.Parent do task.wait(5) for _, f in ipairs(paints) do pcall(f) end end end)
    for _, pt in ipairs({
        {"mam_school", "Centopeia"}, {"mam_hospital", "Aranha"}, {"mam_cedar", "Louva-a-deus"}, {"mam_lake", "Serpente"},
        {"toji", "Toji"}, {"yuta", "Yuta"}, {"maki", "Maki"}, {"meimei", "Mei Mei"},
        {"hanami", "Hanami"}, {"jogo", "Jogo"}, {"naoya", "Naoya"}, {"choso", "Choso"},
    }) do
        local r = row(g2, 44)
        label(r, pt[2], 13, C.text, F.mid, {Size = UDim2.fromOffset(110, 44), Position = UDim2.fromOffset(14, 0)})
        local coord = label(r, "", 11, C.faint, F.reg, {Size = UDim2.new(1, -310, 1, 0), Position = UDim2.fromOffset(124, 0)})
        local function paint()
            local f = S.fixed[pt[1]]
            coord.Text = f and string.format("%.0f  %.0f  %.0f", f[1], f[2], f[3]) or "automatico"
            coord.TextColor3 = f and C.muted or C.faint
        end
        paints[#paints+1] = paint
        paint()
        local function small(txt, x, cb)
            local b = new("TextButton", {Size = UDim2.fromOffset(64, 26), Position = UDim2.new(1, x, 0.5, -13), BackgroundColor3 = C.raise,
                Text = txt, TextColor3 = C.text, Font = F.mid, TextSize = 12, AutoButtonColor = false, Parent = r}, {round(6), outline()})
            b.MouseEnter:Connect(function() tw(b, 0.12, {BackgroundColor3 = C.line}) end)
            b.MouseLeave:Connect(function() tw(b, 0.12, {BackgroundColor3 = C.raise}) end)
            b.MouseButton1Click:Connect(cb)
        end
        small("Gravar", -148, function()
            local hrp = pl.Character and pl.Character:FindFirstChild("HumanoidRootPart")
            if not hrp then return end
            S.fixed[pt[1]] = {hrp.Position.X, hrp.Position.Y, hrp.Position.Z}
            save() paint() notify("Ponto", pt[2] .. " gravado")
        end)
        small("Limpar", -78, function()
            S.fixed[pt[1]] = nil
            save() paint() notify("Ponto", pt[2] .. " no automatico")
        end)
    end
end
local flyPad = new("Frame", {Size = UDim2.fromOffset(64, 140), Position = UDim2.new(1, -84, 1, -260), BackgroundTransparency = 1,
    Visible = false, Parent = gui}, {new("UIListLayout", {Padding = UDim.new(0, 12)})})
local flyUp, flyDown = false, false
local function padBtn(txt, setv)
    local b = new("TextButton", {Size = UDim2.fromOffset(64, 64), BackgroundColor3 = C.surface, BackgroundTransparency = 0.15,
        Text = txt, TextColor3 = C.text, Font = F.bold, TextSize = 22, AutoButtonColor = false, Parent = flyPad}, {round(32), outline()})
    b.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then setv(true) tw(b, 0.1, {BackgroundColor3 = C.accent}) end
    end)
    b.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then setv(false) tw(b, 0.1, {BackgroundColor3 = C.surface}) end
    end)
end
padBtn("▲", function(v) flyUp = v end)
padBtn("▼", function(v) flyDown = v end)
local manFlyConn = RunSv.RenderStepped:Connect(function()
    flyPad.Visible = MOBILE and manFly.on
    if not manFly.on then flyUp, flyDown = false, false end
    if not (manFly.on and manFly.bv and manFly.bv.Parent) then return end
    local cam = workspace.CurrentCamera
    local d = Vector3.zero
    if UIS:IsKeyDown(Enum.KeyCode.W) then d = d + cam.CFrame.LookVector end
    if UIS:IsKeyDown(Enum.KeyCode.S) then d = d - cam.CFrame.LookVector end
    if UIS:IsKeyDown(Enum.KeyCode.A) then d = d - cam.CFrame.RightVector end
    if UIS:IsKeyDown(Enum.KeyCode.D) then d = d + cam.CFrame.RightVector end
    if UIS:IsKeyDown(Enum.KeyCode.Space) then d = d + Vector3.new(0, 1, 0) end
    if UIS:IsKeyDown(Enum.KeyCode.LeftControl) then d = d - Vector3.new(0, 1, 0) end
    -- analogico do celular (direcao ja vem pronta do jogo)
    local hum = pl.Character and pl.Character:FindFirstChildOfClass("Humanoid")
    if hum and hum.MoveDirection.Magnitude > 0.05 and d.Magnitude == 0 then d = hum.MoveDirection end
    if flyUp then d = d + Vector3.new(0, 1, 0) end
    if flyDown then d = d - Vector3.new(0, 1, 0) end
    manFly.bv.Velocity = d.Magnitude > 0 and d.Unit * (S.manspeed or 60) or Vector3.zero
    manFly.bg.CFrame = CFrame.new(Vector3.zero, cam.CFrame.LookVector)
end)

sideHeading("Geral")

-- Ajustes
local pS = page("Ajustes", "Ajustes", nil)
do
    local gL = group(pS, "Idioma")
    segmented(gL, "Texto do hub", {{"en", "English"}, {"pt", "Portugues"}},
        function() return S.lang == "pt" and "pt" or "en" end,
        function(v) S.lang = v applyLang() notify(v == "pt" and "Idioma" or "Language", v == "pt" and "Portugues (pt-BR)" or "English") end)
    local g = group(pS, "Viagem")
    toggle(g, "Usar santuarios", "Ajoelha no mais perto e viaja", function() return S.b_shrine ~= false end, function(v) S.b_shrine = v save() end)
    slider(g, "Velocidade na luta", 30, 120, 5, "", function() return S.b_speed end, function(v) S.b_speed = v end)
    slider(g, "Velocidade de viagem", 60, 300, 10, "", function() return S.b_travel or 150 end, function(v) S.b_travel = v end)
    local g2 = group(pS, "Protecao")
    action(g2, "Destravar personagem", "Personagem preso/sem andar: tira o voo do hub (inclusive de hub antigo), volta colisao e velocidade", "Destravar", function()
        for n, on in pairs(state) do if on then setFarm(n, false) end end
        local n = manFly.walk.unstick()
        notify("Ajustes", "destravado (" .. n .. " pecas de voo removidas)")
    end)
    toggle(g2, "Anti AFK", nil, function() return S.antiafk ~= false end, function(v) S.antiafk = v save() end)
    toggle(g2, "Anti stun", nil, function() return S.antistun end, function(v) S.antistun = v save() end)
    toggle(g2, "Equipar arma sozinho (Z)", nil, function() return S.autoweapon ~= false end, function(v) S.autoweapon = v save() end)
    local gD = group(pS, "Diagnostico")
    action(gD, "Salvar progresso da conta", "Grade, nivel, rank, missoes e guia -> progresso_<conta>.json", "Salvar", function()
        local out = {user = pl.Name, place = game.PlaceId, attributes = {}}
        for k, v in pairs(pl:GetAttributes()) do
            local t = typeof(v)
            out.attributes[k] = (t == "string" or t == "number" or t == "boolean") and v or tostring(v)
        end
        local okW, err = pcall(function()
            if makefolder and not (isfolder and isfolder("GameDump_" .. game.PlaceId)) then makefolder("GameDump_" .. game.PlaceId) end
            writefile("GameDump_" .. game.PlaceId .. "/progresso_" .. pl.Name .. ".json", Http:JSONEncode(out))
        end)
        notify("Diagnostico", okW and ("salvo: progresso_" .. pl.Name .. ".json") or ("erro: " .. tostring(err)))
    end)
    action(gD, "Gravar conversas com NPC", "Grava o que o jogo manda no KaisenTalk (pra automatizar o aval de grade)", "Ligar", function()
        if env.KHUB_TALKLOG then notify("Diagnostico", "gravador ja esta ligado") return end
        if not (hookmetamethod and getnamecallmethod) then notify("Diagnostico", "executor sem hookmetamethod") return end
        local remote = game:GetService("ReplicatedStorage").Titan.Remotes:FindFirstChild("KaisenTalk")
        if not remote then notify("Diagnostico", "KaisenTalk nao existe neste servidor") return end
        local path = "GameDump_" .. game.PlaceId .. "/kaisentalk.txt"
        local lines = {}
        local function ser(v, d)
            d = d or 0
            if type(v) ~= "table" then return typeof(v) == "string" and ('"' .. v .. '"') or tostring(v) end
            if d > 3 then return "{...}" end
            local parts = {}
            for k, x in pairs(v) do parts[#parts+1] = tostring(k) .. "=" .. ser(x, d + 1) end
            return "{" .. table.concat(parts, ", ") .. "}"
        end
        local old
        old = hookmetamethod(game, "__namecall", function(self, ...)
            if self == remote and getnamecallmethod() == "InvokeServer" then
                local args = {...}
                task.spawn(function()
                    lines[#lines+1] = os.date("%H:%M:%S") .. " KaisenTalk:InvokeServer" .. ser(args)
                    pcall(writefile, path, table.concat(lines, "\n"))
                end)
            end
            return old(self, ...)
        end)
        env.KHUB_TALKLOG = true
        notify("Diagnostico", "gravando em kaisentalk.txt - converse com o NPC e peca o aval")
    end)
    local g3 = group(pS, nil)
    action(g3, "Fechar o hub", "Desliga tudo", "Fechar", function() closeHub() end, true)
end

selectTab("Inicio")

---------------- ANTI AFK ----------------
local afkConns = {}
local afkDisabled = {}
pcall(function()
    if getconnections then
        for _, c in ipairs(getconnections(pl.Idled)) do
            pcall(function()
                if S.antiafk ~= false then c:Disable() afkDisabled[#afkDisabled+1] = c end
            end)
        end
    end
end)
pcall(function()
    local VU = game:GetService("VirtualUser")
    afkConns[#afkConns+1] = pl.Idled:Connect(function()
        if S.antiafk == false then return end
        pcall(function() VU:CaptureController() VU:ClickButton2(Vector2.new()) end)
    end)
end)
local afkAlive = true
task.spawn(function()
    while afkAlive do
        task.wait(110)
        if S.antiafk ~= false then
            pcall(function()
                local VU = game:GetService("VirtualUser")
                VU:CaptureController() VU:ClickButton2(Vector2.new())
            end)
        end
    end
end)

---------------- ARMA SEMPRE EQUIPADA (Z) ----------------
-- HasWeapon = true no personagem quando a arma esta em maos
local VIMh = game:GetService("VirtualInputManager")
local weaponAlive = true
task.spawn(function()
    local lastPress = 0
    while weaponAlive do
        task.wait(0.5)
        if S.autoweapon ~= false and anyFarm() and not API.holster then
            local c = pl.Character
            local h = c and c:FindFirstChildOfClass("Humanoid")
            if c and h and h.Health > 0 and c:GetAttribute("HasWeapon") ~= true and os.clock() - lastPress > 2.5 then
                lastPress = os.clock()
                pcall(function()
                    VIMh:SendKeyEvent(true, Enum.KeyCode.Z, false, game)
                    task.wait(0.05)
                    VIMh:SendKeyEvent(false, Enum.KeyCode.Z, false, game)
                end)
            end
        end
    end
end)

---------------- TECLAS / FECHAR ----------------
local hidden = false
-- botao K flutuante (arrastavel): abre e fecha o hub, sempre na tela no celular
local kBtn = new("TextButton", {Size = UDim2.fromOffset(46, 46), Position = UDim2.new(0, 16, 0.5, -23), BackgroundColor3 = C.bg,
    Text = "K", TextColor3 = C.text, Font = F.bold, TextSize = 18, AutoButtonColor = false, Visible = MOBILE, Parent = gui},
    {round(23), new("UIStroke", {Color = C.accent, Thickness = 1.5})})
local kDot = new("Frame", {Size = UDim2.fromOffset(9, 9), Position = UDim2.new(1, -10, 0, 1), BackgroundColor3 = C.off,
    BorderSizePixel = 0, Parent = kBtn}, {round(5), new("UIStroke", {Color = C.bg, Thickness = 2})})
local function setHidden(v)
    hidden = v
    main.Visible = not v
    tw(kBtn, 0.15, {BackgroundColor3 = v and C.bg or C.raise})
end
local kDragConns = {}
do
    local down, start, startPos, moved
    kDragConns[#kDragConns+1] = kBtn.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1 then
            down, start, startPos, moved = true, i.Position, kBtn.Position, false
        end
    end)
    kDragConns[#kDragConns+1] = UIS.InputChanged:Connect(function(i)
        if down and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseMovement) then
            local d = i.Position - start
            if d.Magnitude > 8 then moved = true end
            if moved then kBtn.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y) end
        end
    end)
    kDragConns[#kDragConns+1] = kBtn.InputEnded:Connect(function(i)
        if down and (i.UserInputType == Enum.UserInputType.Touch or i.UserInputType == Enum.UserInputType.MouseButton1) then
            down = false
            if not moved then setHidden(not hidden) end
        end
    end)
end
-- bolinha do K: verde com algum farm ligado
task.spawn(function()
    while gui.Parent do
        kDot.BackgroundColor3 = anyFarm() and C.good or C.off
        task.wait(0.5)
    end
end)
minB.MouseButton1Click:Connect(function() setHidden(true) notify("Kage hub", MOBILE and "toque no K para abrir" or "RShift para mostrar") end)
-- ANDAR TRAVADO: mede por que o teclado nao anda e desfaz o que o hub pode ter deixado
do
    local WK = {since = nil, pos = nil, said = -1e9, fixT = -1e9}
    manFly.walk = WK
    local MOVE_KEYS = {Enum.KeyCode.W, Enum.KeyCode.A, Enum.KeyCode.S, Enum.KeyCode.D}
    -- so teclas que o proprio hub aperta
    local HUB_KEYS = {"E", "F", "C", "Q", "R", "Z", "X", "LeftShift", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight"}
    function WK.isMover(o)
        return o:IsA("BodyMover") or o:IsA("LinearVelocity") or o:IsA("AngularVelocity") or o:IsA("AlignPosition")
            or o:IsA("AlignOrientation") or o:IsA("VectorForce")
    end
    function WK.read()
        local c = pl.Character
        local h = c and c:FindFirstChildOfClass("Humanoid")
        local r = c and c:FindFirstChild("HumanoidRootPart")
        if not (h and r) or h.Health <= 0 then return nil end
        local d = {h = h, r = r, md = h.MoveDirection.Magnitude, ws = h.WalkSpeed, ps = h.PlatformStand, sit = h.Sit, movers = {}, anch = 0}
        d.state = tostring(h:GetState()):match("[^%.]+$")
        for _, o in ipairs(c:GetDescendants()) do
            if WK.isMover(o) then d.movers[#d.movers+1] = o
            elseif o:IsA("BasePart") and o.Anchored then d.anch = d.anch + 1 end
        end
        d.typing = UIS:GetFocusedTextBox() ~= nil
        pcall(function() d.sel = game:GetService("GuiService").SelectedObject end)
        d.menu = pl:GetAttribute("InMenu") == true or pl:GetAttribute("MenuOpen") == true or pl:GetAttribute("InventoryOpen") == true
        return d
    end
    -- "corpo" = algo segura o personagem; "teclado" = o comando de andar nem chega no personagem; nil = normal (parede, digitando)
    function WK.kind(d)
        if d.typing then return nil end
        if d.anch > 0 or d.ps or d.sit or d.ws < 5 then return "corpo" end
        if d.md < 0.05 then return "teclado" end
        for _, o in ipairs(d.movers) do
            if o.Name:sub(1, 4) == "Kage" then return "corpo" end
        end
        return nil
    end
    function WK.text(d)
        local mv, at = {}, {}
        for _, o in ipairs(d.movers) do mv[#mv+1] = o.ClassName .. ":" .. o.Name end
        for _, src in ipairs({pl, pl.Character}) do
            for k, v in pairs(src:GetAttributes()) do
                if type(v) == "boolean" and v and not k:find("^Opt_") then at[#at+1] = k end
            end
        end
        table.sort(at)
        return string.format("andar=%.2f vel=%.1f estado=%s platform=%s sentado=%s ancoradas=%d movers=[%s] menu=%s selecao=%s freed=%s attr=[%s]",
            d.md, d.ws, tostring(d.state), tostring(d.ps), tostring(d.sit), d.anch, table.concat(mv, ","), tostring(d.menu),
            d.sel and d.sel.Name or "-", tostring(pl:GetAttribute("InputFreed")), table.concat(at, ","):sub(1, 300))
    end
    function WK.unstick()
        local d0 = WK.read()
        API.status("walk", "Destravar: antes " .. (d0 and WK.text(d0) or "sem personagem"))
        manFlyStop()
        local VIMw = game:GetService("VirtualInputManager")
        for _, k in ipairs(HUB_KEYS) do pcall(function() VIMw:SendKeyEvent(false, Enum.KeyCode[k], false, game) end) end
        pcall(function() local tb = UIS:GetFocusedTextBox() if tb then tb:ReleaseFocus() end end)
        pcall(function() game:GetService("GuiService").SelectedObject = nil end)
        pcall(function() game:GetService("ReplicatedStorage").Titan.Remotes.Shrine:FireServer("leave") end)
        local n = 0
        if d0 then
            for _, o in ipairs(d0.movers) do pcall(function() o:Destroy() end) n = n + 1 end
            for _, p in ipairs(pl.Character:GetDescendants()) do
                if p:IsA("BasePart") and p.Anchored then p.Anchored = false end
            end
            for _, nm in ipairs({"HumanoidRootPart", "Torso", "UpperTorso", "LowerTorso", "Head"}) do
                local p = pl.Character:FindFirstChild(nm)
                if p and p:IsA("BasePart") then p.CanCollide = true end
            end
            local h = d0.h
            h.PlatformStand = false
            h.Sit = false
            if h.WalkSpeed < 10 then h.WalkSpeed = 16 end
            h:ChangeState(Enum.HumanoidStateType.GettingUp)
        end
        WK.fixT, WK.since = os.clock(), nil
        return n
    end
    -- ultimo recurso, so depois do botao e so se a tecla continuar sem chegar: religa o controle padrao do Roblox
    function WK.controls()
        local ok, err = pcall(function()
            local PM = pl:WaitForChild("PlayerScripts", 2):FindFirstChild("PlayerModule")
            if not PM then error("sem PlayerModule", 0) end
            local id = getthreadidentity and getthreadidentity()
            if id and setthreadidentity then setthreadidentity(2) end
            local okR, e = pcall(function() require(PM):GetControls():Enable() end)
            if id and setthreadidentity then setthreadidentity(id) end
            if not okR then error(e, 0) end
        end)
        API.status("walk", ok and "Controle de andar religado" or ("Controle de andar nao religou: " .. tostring(err):sub(1, 120)))
    end
    function WK.step(now)
        local down = false
        for _, k in ipairs(MOVE_KEYS) do if UIS:IsKeyDown(k) then down = true break end end
        local d = down and not anyFarm() and not manFly.on and not manFly.bank and WK.read()
        if not d then WK.since = nil return end
        local p = d.r.Position
        if not WK.since or (p - WK.pos).Magnitude > 1.5 then WK.since, WK.pos = now, p return end
        if now - WK.since < 1.5 then return end
        local kind = WK.kind(d)
        if not kind then return end
        if kind == "teclado" and not d.menu and now - WK.fixT < 60 then
            WK.fixT = -1e9
            WK.controls()
            WK.since = nil
            return
        end
        if now - WK.said < 60 then return end
        WK.said = now
        API.status("walk", (kind == "corpo" and "Sem andar: corpo preso - " or "Sem andar: teclado bloqueado - ") .. WK.text(d))
        if not d.menu then notify("Ajustes", "sem andar? Ajustes > Destravar personagem") end
    end
    task.spawn(function()
        while gui.Parent do
            pcall(WK.step, os.clock())
            task.wait(0.25)
        end
    end)
end

local keyConn = UIS.InputBegan:Connect(function(i, g)
    if g then return end
    if i.KeyCode == Enum.KeyCode.G then
        if manFly.on then manFlyStop() else manFlyStart() end
    elseif i.KeyCode == Enum.KeyCode.RightShift then setHidden(not hidden)
    elseif i.KeyCode == Enum.KeyCode.P then setFarm("contract", not state.contract)
    elseif i.KeyCode == Enum.KeyCode.O then setFarm("boss", not state.boss)
    elseif i.KeyCode == Enum.KeyCode.L then setFarm("raid", not state.raid) end
end)

env.KHUB_KILL = function()
    pcall(manFlyStop)
    pcall(function() manFlyConn:Disconnect() end)
    weaponAlive, afkAlive, logAlive = false, false, false
    for _, c in ipairs(afkConns) do pcall(function() c:Disconnect() end) end
    for _, c in ipairs(afkDisabled) do pcall(function() c:Enable() end) end
    for _, c in ipairs(kDragConns) do pcall(function() c:Disconnect() end) end
    for _, c in ipairs(uiConns) do pcall(function() c:Disconnect() end) end
    pcall(function() Contract.kill() end)
    pcall(function() Boss.kill() end)
    pcall(function() keyConn:Disconnect() end)
    for _, c in ipairs({mouseConn, mouseClick, cursorConn, fitConn}) do pcall(function() c:Disconnect() end) end
    if mouseState.iconWas ~= nil then pcall(function() UIS.MouseIconEnabled = mouseState.iconWas end) end
    save()
    pcall(function() cursorGui:Destroy() end)
    pcall(function() gui:Destroy() end)
end
closeB.MouseButton1Click:Connect(function() closeHub() end)

-- entrada
local finalScale = uiScale.Scale
uiScale.Scale = finalScale * 0.92
main.BackgroundTransparency = 0.4
tw(uiScale, 0.3, {Scale = finalScale})
tw(main, 0.3, {BackgroundTransparency = 0})
notify("Kage hub", "pronto")

-- farm de raid estava ligado (ex.: o hub foi recarregado no servidor da raid ou na volta): religa sozinho
if S.raid_on == true then
    task.delay(3, function()
        if gui.Parent and not state.raid then
            notify("Raid", "continuando o farm de raid neste servidor")
            setFarm("raid", true)
        end
    end)
end
