local ADDON_NAME, ns = ...
local L = ns.L

---------------------------------------------------------------------------
-- Hinweis auf neue Versionen: Addons haben keinen Internetzugriff. Spieler
-- mit EZFishing tauschen ihre Version daher unsichtbar über Addon-Nachrichten
-- (Gilde, Gruppe, Schlachtzug) aus. Meldet jemand eine neuere Version, öffnet
-- sich einmal pro Sitzung ein Fenster mit dem Link zur Projektseite.
---------------------------------------------------------------------------

local PREFIX = "EZFishing"
local PROJECT_URL = "https://www.curseforge.com/wow/addons/ezfishing"
local LOGIN_DELAY = 15     -- Sekunden nach dem Login bis zur ersten Meldung
local GROUP_THROTTLE = 30  -- Gruppe höchstens so oft melden (Sekunden)
local REPLY_THROTTLE = 60  -- einem Spieler mit älterer Version höchstens so oft antworten

local getMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
local MY_VERSION = getMetadata and getMetadata(ADDON_NAME, "Version") or "0"

local shownThisSession = false
local pendingPopup -- im Kampf gemeldete Version, wird danach angezeigt
local lastGroupSend = 0
local lastReply = {}
local popup

---------------------------------------------------------------------------
-- Versionen vergleichen ("1.10.0" ist neuer als "1.9.3")
---------------------------------------------------------------------------
local function ParseVersion(text)
    if type(text) ~= "string" or not text:match("^%d+[%d%.]*$") then return nil end
    local parts = {}
    for number in text:gmatch("%d+") do
        table.insert(parts, tonumber(number))
    end
    return parts
end

-- true, wenn a neuer ist als b
local function IsNewer(a, b)
    local pa, pb = ParseVersion(a), ParseVersion(b)
    if not (pa and pb) then return false end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x > y end
    end
    return false
end

---------------------------------------------------------------------------
-- Fenster
---------------------------------------------------------------------------
local function CreatePopup()
    local f = CreateFrame("Frame", "EZFishingUpdateFrame", UIParent, "BackdropTemplate")
    f:SetSize(420, 190)
    f:SetPoint("CENTER", 0, 120)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    f:Hide()
    -- Mit Esc schließen
    table.insert(UISpecialFrames, f:GetName())

    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -6, -6)

    local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -22)
    title:SetText("|cff5ac8faEZ|r|cffffffffFishing|r – " .. L.UPDATE_TITLE)

    f.text = f:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    f.text:SetPoint("TOPLEFT", 26, -52)
    f.text:SetPoint("TOPRIGHT", -26, -52)
    f.text:SetJustifyH("CENTER")

    -- Link zum Markieren und Kopieren; Änderungen werden sofort zurückgesetzt
    local edit = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    edit:SetSize(340, 22)
    edit:SetPoint("TOP", f.text, "BOTTOM", 0, -12)
    edit:SetAutoFocus(false)
    edit:SetText(PROJECT_URL)
    edit:SetCursorPosition(0)
    edit:SetScript("OnTextChanged", function(self, userInput)
        if userInput then
            self:SetText(PROJECT_URL)
            self:HighlightText()
        end
    end)
    edit:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
    edit:SetScript("OnMouseUp", function(self) self:HighlightText() end)
    edit:SetScript("OnEscapePressed", function() f:Hide() end)
    -- Strg+C kopiert der Client selbst; danach bestätigen und schließen
    edit:SetScript("OnKeyDown", function(_, key)
        if key == "C" and IsControlKeyDown() then
            C_Timer.After(0.1, function()
                ns.Print(L.UPDATE_COPIED)
                f:Hide()
            end)
        end
    end)
    f.edit = edit

    f.hint = f:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
    f.hint:SetPoint("TOP", edit, "BOTTOM", 0, -6)
    f.hint:SetText(L.UPDATE_COPY_HINT)
    f.hint:Hide()

    local closeButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    closeButton:SetSize(130, 24)
    closeButton:SetPoint("BOTTOMRIGHT", f, "BOTTOM", -6, 20)
    closeButton:SetText(L.UPDATE_CLOSE)
    closeButton:SetScript("OnClick", function() f:Hide() end)

    -- Addons dürfen nicht in die Zwischenablage schreiben: Button "Link markieren",
    -- kopiert wird mit Strg+C
    local copyButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    copyButton:SetSize(130, 24)
    copyButton:SetPoint("BOTTOMLEFT", f, "BOTTOM", 6, 20)
    copyButton:SetText(L.UPDATE_COPY)
    copyButton:SetScript("OnClick", function()
        edit:SetText(PROJECT_URL)
        edit:SetFocus()
        edit:HighlightText()
        f.hint:Show()
    end)

    f:SetScript("OnHide", function()
        edit:ClearFocus()
        f.hint:Hide()
    end)
    return f
end

function ns.ShowUpdatePopup(newVersion)
    if InCombatLockdown() then
        pendingPopup = newVersion
        return
    end
    pendingPopup = nil
    popup = popup or CreatePopup()
    popup.text:SetText(L.UPDATE_TEXT:format(newVersion, MY_VERSION))
    popup.edit:SetText(PROJECT_URL)
    popup:Show()
end

---------------------------------------------------------------------------
-- Versionen austauschen
---------------------------------------------------------------------------
local function Send(channel, target)
    if not (C_ChatInfo and C_ChatInfo.SendAddonMessage) then return end
    C_ChatInfo.SendAddonMessage(PREFIX, "V:" .. MY_VERSION, channel, target)
end

local function SendToGroup()
    local now = GetTime()
    if now - lastGroupSend < GROUP_THROTTLE then return end
    lastGroupSend = now
    if IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then
        Send("INSTANCE_CHAT")
    elseif IsInRaid() then
        Send("RAID")
    elseif IsInGroup() then
        Send("PARTY")
    end
end

local function NoteVersion(version)
    if not IsNewer(version, MY_VERSION) then return end
    -- Die höchste gesehene Version merken (zeigt das Fenster auch beim nächsten Login)
    if not EZFishingDB.newestVersion or IsNewer(version, EZFishingDB.newestVersion) then
        EZFishingDB.newestVersion = version
    end
    if not shownThisSession then
        shownThisSession = true
        ns.ShowUpdatePopup(EZFishingDB.newestVersion)
    end
end

local function OnAddonMessage(prefix, message, channel, sender)
    if prefix ~= PREFIX or type(message) ~= "string" then return end
    local version = message:match("^V:(.+)$")
    if not ParseVersion(version) then return end
    local name = sender and Ambiguate(sender, "none")
    if name == UnitName("player") then return end
    if IsNewer(version, MY_VERSION) then
        NoteVersion(version)
    elseif IsNewer(MY_VERSION, version) and sender then
        -- Der andere hat eine ältere Version: ihm unsere direkt mitteilen
        local now = GetTime()
        if now - (lastReply[sender] or 0) >= REPLY_THROTTLE then
            lastReply[sender] = now
            Send("WHISPER", sender)
        end
    end
end

---------------------------------------------------------------------------
-- Start
---------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
eventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "CHAT_MSG_ADDON" then
        OnAddonMessage(...)
    elseif event == "GROUP_ROSTER_UPDATE" then
        SendToGroup()
    elseif event == "PLAYER_REGEN_ENABLED" then
        if pendingPopup then ns.ShowUpdatePopup(pendingPopup) end
    elseif event == "PLAYER_LOGIN" then
        -- Schon früher eine neuere Version gesehen und noch nicht aktualisiert?
        if EZFishingDB.newestVersion then
            if IsNewer(EZFishingDB.newestVersion, MY_VERSION) then
                C_Timer.After(LOGIN_DELAY, function() NoteVersion(EZFishingDB.newestVersion) end)
            else
                EZFishingDB.newestVersion = nil
            end
        end
        C_Timer.After(LOGIN_DELAY, function()
            if IsInGuild() then Send("GUILD") end
            SendToGroup()
        end)
    end
end)

if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
    eventFrame:RegisterEvent("CHAT_MSG_ADDON")
    eventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
    eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
    eventFrame:RegisterEvent("PLAYER_LOGIN")
end

function ns.GetAddonVersion()
    return MY_VERSION
end
