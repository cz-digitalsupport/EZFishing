local ADDON_NAME, ns = ...
local L = ns.L

---------------------------------------------------------------------------
-- Fangbuch (alle Clients): Jeder Angelfang wird pro Charakter und Gebiet gezählt.
-- Fisch-Tooltips (Classic-Clients wie WoW Forever): Der Item-Tooltip eines
-- Fisches zeigt, in welchen Gebieten er beißt (aus Zones.lua), wie oft
-- er gefangen wurde und wo am häufigsten.
---------------------------------------------------------------------------

local MAX_ZONES = 5 -- weitere Gebiete werden als "+N weitere" zusammengefasst

local COLOR_RED = "|cffff4040"
local COLOR_YELLOW = "|cffffd100"
local COLOR_GREEN = "|cff40ff40"
local COLOR_GRAY = "|cff999999"
local TITLE_COLOR = { 0.35, 0.78, 0.98 }

local sessionCatches = {} -- [itemID] = Anzahl in dieser Sitzung
local lootRecorded = false -- ein Beutefenster nur einmal zählen

---------------------------------------------------------------------------
-- Gespeicherte Fänge (pro Charakter)
---------------------------------------------------------------------------
local function GetCatchTable(create)
    local key = ns.GetCharKey()
    if create then
        EZFishingDB.catches = EZFishingDB.catches or {}
        EZFishingDB.catches[key] = EZFishingDB.catches[key] or {}
    end
    return EZFishingDB.catches and EZFishingDB.catches[key]
end

-- Liefert Gesamtzahl, Sitzungszahl und den Eintrag mit Gebietszählern
function ns.GetCatchCount(itemID)
    local catches = GetCatchTable()
    local entry = catches and catches[itemID]
    return entry and entry.n or 0, sessionCatches[itemID] or 0, entry
end

-- Höhlen, Gebäude und Unterkarten auf das umgebende Gebiet zurückführen
local function GetPlayerZoneMapID()
    if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
    local mapID = C_Map.GetBestMapForUnit("player")
    local zoneType = Enum and Enum.UIMapType and Enum.UIMapType.Zone or 3
    local guard = 0
    while mapID and guard < 10 do
        if ns.FISHING_ZONES[mapID] then return mapID end
        local info = C_Map.GetMapInfo(mapID)
        if not info then break end
        if info.mapType == zoneType then return mapID end
        mapID = info.parentMapID
        guard = guard + 1
    end
    return mapID
end

local function RecordFishingLoot()
    if lootRecorded then return end
    if not (IsFishingLoot and IsFishingLoot()) then return end
    if not (GetNumLootItems and GetLootSlotLink and GetLootSlotInfo) then return end
    lootRecorded = true
    local zoneID = GetPlayerZoneMapID()
    local catches = GetCatchTable(true)
    for index = 1, GetNumLootItems() do
        local link = GetLootSlotLink(index)
        local itemID = link and tonumber(link:match("item:(%d+)"))
        if itemID then
            local _, _, quantity, _, quality = GetLootSlotInfo(index)
            quantity = (quantity and quantity > 0) and quantity or 1
            local isNew = catches[itemID] == nil
            local entry = catches[itemID] or { n = 0 }
            catches[itemID] = entry
            entry.n = entry.n + quantity
            if zoneID then
                entry.zones = entry.zones or {}
                entry.zones[zoneID] = (entry.zones[zoneID] or 0) + quantity
            end
            sessionCatches[itemID] = (sessionCatches[itemID] or 0) + quantity
            ns.OnFishCaught(link, quantity, quality, isNew)
        end
    end
    if ns.UpdateMapInfo and not ns.IS_RETAIL then
        ns.UpdateMapInfo()
    end
end

---------------------------------------------------------------------------
-- Wo beißt welcher Fisch? Index aus den Gebietsdaten (einmalig aufgebaut)
---------------------------------------------------------------------------
local biteIndex

local function GetBiteZones(itemID)
    if not biteIndex then
        biteIndex = {}
        for mapID, zone in pairs(ns.FISHING_ZONES) do
            for _, fish in ipairs(zone.fish or {}) do
                biteIndex[fish.id] = biteIndex[fish.id] or {}
                table.insert(biteIndex[fish.id], { mapID = mapID, zone = zone, fish = fish })
            end
        end
        -- Einfachste Gebiete zuerst
        for _, list in pairs(biteIndex) do
            table.sort(list, function(a, b)
                local minA, minB = a.fish.minSkill or a.zone.min or 0, b.fish.minSkill or b.zone.min or 0
                if minA ~= minB then return minA < minB end
                return a.mapID < b.mapID
            end)
        end
    end
    return biteIndex[itemID]
end

local function GetZoneName(mapID)
    local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(mapID)
    return info and info.name or ("Map " .. mapID)
end

-- Grün: kein Fisch entkommt, gelb: angelbar, rot: Fertigkeit reicht noch nicht
local function ZoneColor(spot, skill)
    if not skill then return "|cffffffff" end
    local min = spot.fish.minSkill or spot.zone.min or 0
    if skill < min then return COLOR_RED end
    if spot.zone.noEscape and skill < spot.zone.noEscape then return COLOR_YELLOW end
    return COLOR_GREEN
end

---------------------------------------------------------------------------
-- Tooltip
---------------------------------------------------------------------------
local addedTo = {} -- [tooltip] = true, bis der Tooltip geleert wird

local function AddFishInfo(tooltip, itemID)
    if not (EZFishingDB and EZFishingDB.showFishTooltips) then return end
    -- Manche Clients melden dasselbe Item mehrfach: nur einmal ergänzen
    if addedTo[tooltip] then return end
    local spots = GetBiteZones(itemID)
    local total, session, entry = ns.GetCatchCount(itemID)
    -- Nur Fische aus den Gebietsdaten und Dinge, die schon geangelt wurden
    if not spots and total == 0 then return end

    addedTo[tooltip] = true
    tooltip:AddLine(" ")
    tooltip:AddLine("EZFishing", TITLE_COLOR[1], TITLE_COLOR[2], TITLE_COLOR[3])

    if spots then
        local rank, modifier = ns.GetFishingSkill and ns.GetFishingSkill()
        local skill = rank and (rank + (modifier or 0))
        tooltip:AddLine(L.TT_BITES_IN, 1, 0.82, 0)
        for index, spot in ipairs(spots) do
            if index > MAX_ZONES then
                tooltip:AddLine("  " .. COLOR_GRAY .. L.TT_MORE_ZONES:format(#spots - MAX_ZONES) .. "|r")
                break
            end
            local text = "  " .. ZoneColor(spot, skill) .. GetZoneName(spot.mapID) .. "|r"
            local note = ns.FormatFishNote and ns.FormatFishNote(spot.fish.note)
            if note then
                text = text .. " " .. COLOR_GRAY .. "(" .. note .. ")|r"
            end
            if spot.fish.minSkill then
                text = text .. " " .. COLOR_GRAY .. L.MAP_FISH_FROM:format(spot.fish.minSkill) .. "|r"
            end
            tooltip:AddLine(text, 1, 1, 1)
        end
    end

    if total > 0 then
        tooltip:AddLine(L.TT_CAUGHT:format(total, session), 1, 1, 1)
        -- Gebiet mit den meisten eigenen Fängen
        local bestZone, bestCount
        for mapID, count in pairs(entry and entry.zones or {}) do
            if not bestCount or count > bestCount then
                bestZone, bestCount = mapID, count
            end
        end
        if bestZone then
            tooltip:AddLine(L.TT_BEST_ZONE:format(GetZoneName(bestZone), bestCount), 1, 1, 1)
        end
    else
        tooltip:AddLine(L.TT_NOT_CAUGHT, 0.6, 0.6, 0.6)
    end
    tooltip:Show()
end

local function GetTooltipItemID(tooltip)
    if not tooltip.GetItem then return nil end
    local _, link = tooltip:GetItem()
    return link and tonumber(link:match("item:(%d+)"))
end

local function HookTooltips()
    for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
        if tooltip and tooltip.HookScript then
            tooltip:HookScript("OnTooltipCleared", function(self) addedTo[self] = nil end)
        end
    end
    if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall
        and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
            if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
            local itemID = (data and data.id) or GetTooltipItemID(tooltip)
            if itemID then AddFishInfo(tooltip, itemID) end
        end)
        return
    end
    -- Ältere Clients: klassischer Tooltip-Hook
    for _, tooltip in ipairs({ GameTooltip, ItemRefTooltip }) do
        if tooltip and tooltip.HookScript then
            tooltip:HookScript("OnTooltipSetItem", function(self)
                local itemID = GetTooltipItemID(self)
                if itemID then AddFishInfo(self, itemID) end
            end)
        end
    end
end

---------------------------------------------------------------------------
-- Start
---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
eventFrame:SetScript("OnEvent", function(_, event)
    if event == "LOOT_CLOSED" then
        lootRecorded = false
    else
        RecordFishingLoot()
    end
end)

function ns.InitFishTooltip()
    eventFrame:RegisterEvent("LOOT_READY")
    eventFrame:RegisterEvent("LOOT_OPENED")
    eventFrame:RegisterEvent("LOOT_CLOSED")
    -- Die Gebietsdaten der Tooltips gelten nur für die Classic-Welt
    if not ns.IS_RETAIL then
        HookTooltips()
    end
end
