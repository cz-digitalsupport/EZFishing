local ADDON_NAME, ns = ...
local L = ns.L

---------------------------------------------------------------------------
-- Session-Statistik: kurze Chat-Zusammenfassung nach dem Angeln.
-- Eine Angelrunde beginnt mit dem ersten Wurf. Zusammengefasst wird, sobald die
-- Angel abgelegt ist, spätestens nach einer längeren Pause (Retail braucht keine
-- Angel). Wer vor dem Ende dieser Pause weiterangelt, setzt die Runde fort.
---------------------------------------------------------------------------

local IDLE_TIME = 180      -- so lange ohne Angeln: Runde beendet
local MAX_GAP = 60         -- längere Lücken zählen nicht als Angelzeit
local MIN_RATE_TIME = 120  -- "pro Stunde" erst ab dieser Angelzeit anzeigen
local MAX_NEW_LINKS = 5    -- weitere neue Fänge werden als "+N" zusammengefasst
local QUALITY_POOR = 0     -- grauer Beifang zählt nicht mit
local MAINHAND_SLOT = INVSLOT_MAINHAND or 16

local session              -- laufende Angelrunde
local idleToken = 0
local poleEquipped = false -- beim Auswerfen war eine Angel angelegt

local function HasPole()
    return ns.IsFishingPole(GetInventoryItemID("player", MAINHAND_SLOT))
end

local function PrintSummary()
    -- Nur melden, wenn seit der letzten Zusammenfassung etwas dazukam
    if not session or session.catches == session.reported then return end
    session.reported = session.catches
    if not EZFishingDB.showSessionSummary then return end

    local minutes = math.max(1, math.floor(session.time / 60 + 0.5))
    local text = L.SESSION_SUMMARY:format(session.catches, minutes)
    if session.time >= MIN_RATE_TIME then
        local rate = math.floor(session.catches * 3600 / session.time + 0.5)
        text = text .. " · " .. L.SESSION_RATE:format(rate)
    end
    ns.Print(text)

    local count = #session.newLinks
    if count > 0 then
        local list = table.concat(session.newLinks, ", ", 1, math.min(count, MAX_NEW_LINKS))
        if count > MAX_NEW_LINKS then
            list = list .. " +" .. (count - MAX_NEW_LINKS)
        end
        ns.Print(L.SESSION_NEW:format(list))
    end
end

-- Angelzeit fortschreiben und die Pausen-Uhr neu starten
local function Touch()
    local now = GetTime()
    if not session then
        session = { catches = 0, reported = 0, time = 0, last = now, newLinks = {} }
    end
    local gap = now - session.last
    if gap <= MAX_GAP then
        session.time = session.time + gap
    end
    session.last = now

    idleToken = idleToken + 1
    local token = idleToken
    C_Timer.After(IDLE_TIME, function()
        if token ~= idleToken then return end
        PrintSummary()
        session = nil
    end)
end

-- Aus Core.lua: Angel ausgeworfen bzw. eingeholt oder abgelaufen
function ns.OnFishingActivity()
    Touch()
    -- Nur setzen, nie löschen: Wird die Angel mitten im Wurf abgelegt, kommt der
    -- Kanal-Stopp eventuell vor PLAYER_EQUIPMENT_CHANGED
    if HasPole() then poleEquipped = true end
end

-- Aus dem Fangbuch: ein Fang; isNew = dieser Charakter fing das Item zum ersten Mal
function ns.OnFishCaught(link, quantity, quality, isNew)
    if quality == QUALITY_POOR then return end
    Touch()
    session.catches = session.catches + quantity
    if isNew then
        table.insert(session.newLinks, link)
    end
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
eventFrame:SetScript("OnEvent", function(_, _, slot)
    if slot ~= MAINHAND_SLOT or not poleEquipped or HasPole() then return end
    poleEquipped = false
    -- Bei einem Angriff getauscht: nicht mitten im Kampf melden. Geht es danach nicht
    -- weiter, kommt die Zusammenfassung am Ende der Pause.
    if InCombatLockdown() or UnitAffectingCombat("player") then return end
    PrintSummary()
end)
