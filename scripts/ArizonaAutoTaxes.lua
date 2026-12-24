script_name('Arizona Auto Taxes')
script_author('ModioZodio')
script_version('1.1')
script_properties('work-in-pause')
require 'lib.moonloader'
local sampev = require 'lib.samp.events'
local imgui = require 'mimgui'
local new = imgui.new
local inicfg = require 'inicfg'
local encoding = require 'encoding'
local ffi = require 'ffi'
encoding.default = 'CP1251'
local u8 = encoding.UTF8
-- КОДИРОВКА: переводит игровые строки CP1251 в UTF-8 для русского текста mimgui.
local function uiText(s) return u8:encode(s, 'CP1251') end

-- Private symbol aliases avoid collisions with other scripts / FFI libraries.
-- Spawn recovery may press Enter once after 150 seconds; no mouse/window activation.
ffi.cdef[[
void __stdcall AAT_keybd_event(unsigned char, unsigned char, unsigned long, uintptr_t) __asm__("keybd_event");
void* __stdcall AAT_GetForegroundWindow(void) __asm__("GetForegroundWindow");
unsigned long __stdcall AAT_GetWindowThreadProcessId(void*, unsigned long*) __asm__("GetWindowThreadProcessId");
unsigned long __stdcall AAT_GetCurrentProcessId(void) __asm__("GetCurrentProcessId");
int __stdcall AAT_IsIconic(void*) __asm__("IsIconic");
unsigned long long __stdcall AAT_GetTickCount64(void) __asm__("GetTickCount64");
]]
local user32, kernel32 = ffi.load('user32'), ffi.load('kernel32')
local processId = tonumber(kernel32.AAT_GetCurrentProcessId())
-- ВРЕМЯ: системные миллисекунды для задержек и таймаутов без блокирующих ожиданий.
local function now() return tonumber(kernel32.AAT_GetTickCount64()) end

-- НАСТРОЙКИ: значения первого запуска. Существующие настройки загружаются из INI ниже.
local defaults = {settings = {enabled = true, autoPayOnConnect = false,
    closeBanners = true, spawnLabels = '', spawnName = '',
    autoSelectSpawn = true, debugMode = false, cefDebug = false, bankCefPayload = 'launchedApp|24',
    periodicAutoPay = false, periodicHours = 6, periodicLastAttemptEpoch = 0,
    menuPosXNorm = -1, menuPosYNorm = -1, menuWidth = 470, menuHeight = 650},
    history = {lastPayment = '-', lastResult = '-'}}
local cfg = inicfg.load(defaults, 'ArizonaAutoTaxes') or defaults
cfg.settings = cfg.settings or defaults.settings
cfg.history = cfg.history or defaults.history
for k, v in pairs(defaults.settings) do
    if type(cfg.settings[k]) ~= type(v) then cfg.settings[k] = v end
end
for k, v in pairs(defaults.history) do
    if type(cfg.history[k]) ~= 'string' then cfg.history[k] = v end
end
-- ЗАДЕРЖКА ПОСЛЕ ВХОДА: секунды устойчивой готовности игрока после спавна.
-- Меняется в меню /tax; сохраняется в INI как autoPayDelaySeconds=15.
-- Ручная кнопка оплаты этой задержки не ждёт. Допустимо от 5 до 300 секунд.
local delaySeconds = tonumber(cfg.settings.autoPayDelaySeconds)
if not delaySeconds or delaySeconds ~= delaySeconds then delaySeconds = 15 end
cfg.settings.autoPayDelaySeconds = math.floor(math.max(5, math.min(300, delaySeconds)))
local periodicHoursValue = tonumber(cfg.settings.periodicHours)
if not periodicHoursValue or periodicHoursValue ~= periodicHoursValue then periodicHoursValue = 6 end
cfg.settings.periodicHours = math.floor(math.max(1, math.min(24, periodicHoursValue)))
cfg.settings.periodicLastAttemptEpoch = math.floor(math.max(0, tonumber(cfg.settings.periodicLastAttemptEpoch) or 0))
cfg.settings.menuPosXNorm = tonumber(cfg.settings.menuPosXNorm) or -1
cfg.settings.menuPosYNorm = tonumber(cfg.settings.menuPosYNorm) or -1
cfg.settings.menuWidth = math.max(380, math.min(900, tonumber(cfg.settings.menuWidth) or 470))
cfg.settings.menuHeight = math.max(420, math.min(1000, tonumber(cfg.settings.menuHeight) or 650))
cfg.settings.spawnDelaySeconds=nil
cfg.settings.spawnMode=nil -- retire the manual protocol override from existing INI files
-- Use the known bank app on a fresh install; keep a valid learned override.
if not cfg.settings.bankCefPayload:match('^launchedApp|%d+$') then
    cfg.settings.bankCefPayload='launchedApp|24'
end
cfg.settings.idleMinutes=nil -- discard retired setting when saving an older INI
local cefSpawnPoints = {}
local ext = {bannerQueue = {}, bannerLast = {}, cefMenu = nil, sending = false}
local spawnOptions = {'\207\238\241\235\229\228\237\229\229 \236\229\241\242\238 \226\251\245\238\228\224', '\194\238\234\231\224\235', '\206\242\229\235\252'}
cfg.settings.spawnChoice = tonumber(cfg.settings.spawnChoice) or 0
if cfg.settings.spawnChoice ~= 1 and cfg.settings.spawnChoice ~= 2 then cfg.settings.spawnChoice = 0 end
local autoSpawn = new.bool(cfg.settings.autoSelectSpawn)
local spawnMenu, spawnSelected, spawnSettleUntil = nil, false, 0
local firstSpawnAt, sessionPaid = nil, false
local spawnEnterUsed, spawnEnterReleaseAt = false, nil
-- Контроль зависшего меню: максимум обычная попытка и одна повторная после 120 секунд.
local spawnAttempt, spawnWatchdogUsed = nil, false
local spawnAutoSending, autoCancelledByActivity = false, false
local SPAWN_WATCHDOG_MS, SPAWN_ACK_MS = 120000, 8000
-- ГОРЯЧАЯ КЛАВИША: F2 по умолчанию, код сохраняется в INI.
local allowedKeys = {}
for key = 48, 90 do if key <= 57 or key >= 65 then allowedKeys[#allowedKeys+1] = key end end
for key = 112, 123 do allowedKeys[#allowedKeys+1] = key end
for _, key in ipairs({33,34,35,36,45,46,96,97,98,99,100,101,102,103,104,105}) do allowedKeys[#allowedKeys+1] = key end
local keyNames = {[33]='PageUp',[34]='PageDown',[35]='End',[36]='Home',[45]='Insert',[46]='Delete'}
local function hotkeyName(key)
    if key >= 112 and key <= 123 then return 'F' .. (key-111) end
    if key >= 96 and key <= 105 then return 'Num' .. (key-96) end
    return keyNames[key] or string.char(key)
end
local validHotkey = false
cfg.settings.paymentHotkey = tonumber(cfg.settings.paymentHotkey) or 113
for _, key in ipairs(allowedKeys) do if cfg.settings.paymentHotkey == key then validHotkey = true end end
if not validHotkey then cfg.settings.paymentHotkey = 113 end
local captureHotkey, fastPayment = false, false
local main_window_state = new.bool(false)
local menuNeedsLayout, menuGeometryDirty, menuSaveRequested = true, false, false
local lastMenuScreenW, lastMenuScreenH = 0, 0
local escapeConsumeUntil, escapeKeyBlocked = 0, false
local enabled = new.bool(cfg.settings.enabled)
local autoPay = new.bool(cfg.settings.autoPayOnConnect)
local autoPayDelay = new.int(cfg.settings.autoPayDelaySeconds)
local periodicAutoPay = new.bool(cfg.settings.periodicAutoPay)
local periodicHours = new.int(cfg.settings.periodicHours)
local paymentRunning, currentState, phoneOpenedByScript = false, 'IDLE', false
local status, tone = '\206\230\232\228\224\237\232\229', 'idle'
local deadline, due, startedAt = 0, 0, 0
local pendingDialog, resultSignal, paymentSent = nil, nil, false
local phoneCefConfirmed = false
local learningBank, bankLearnCandidate = false, nil
local cefDebug = new.bool(cfg.settings.cefDebug)
local CEF_PACKET_ID, CEF_SEND_SUBID = 220, 18
local PHONE_OPEN_EVENT = 'onActiveViewChanged|Phone'
local cefLogPath = getWorkingDirectory() .. '\\ArizonaAutoTaxes.log'
local menuPauseStart = nil
local inputPauseStart = nil
local resumeAt = 0
local backgroundSince = nil
local safetyHoldUntil = 0
local periodicRetryAt = 0
local currentPaymentSource = nil
local connectedBefore, sessionUsed, readySince = false, false, nil
local manualRequested, cancelRequested, sessionReset = false, nil, false
-- ЗАЩИТА АВТООПЛАТЫ: первые 10 секунд после первого спавна в подключении.
-- W/A/S/D или открытие чата отменяют только автоматическую попытку этой сессии; F2 остаётся доступен.
local autoActivityGuardUntil, autoActivityGuardActive = 0, false

-- ЧАТ: выводит важные события с префиксом [AutoTaxes].
local function chat(s)
    if isSampAvailable() then sampAddChatMessage('[AutoTaxes] {FFFFFF}' .. s, 0x68B8FF) end
end
-- ОТЛАДКА: общий debug идёт в moonloader.log; CEF Debug дополнительно пишет отдельный файл.
local function appendLog(line)
    local f = io.open(cefLogPath, 'a')
    if f then
        f:write(('[%s] %s\n'):format(os.date('%H:%M:%S'), tostring(line)))
        f:close()
    end
end
local function debugLog(s)
    if cfg.settings.debugMode or cfg.settings.cefDebug then print('[AutoTaxes] ' .. s) end
    if cfg.settings.cefDebug then appendLog(s) end
end
local function cefLog(direction, subId, payload, size)
    if not cfg.settings.cefDebug then return end
    appendLog(('[CEF %s] packet=220 subId=%s size=%s payload=%s'):format(
        tostring(direction), tostring(subId), tostring(size), tostring(payload or '')))
end
-- ОТМЕНА АВТООПЛАТЫ ПО АКТИВНОСТИ: не меняет постоянную настройку autoPayOnConnect.
local function cancelAutoPayByActivity(message)
    autoCancelledByActivity = true
    autoActivityGuardActive, autoActivityGuardUntil = false, 0
    sessionUsed = true -- Запретить автозапуск до следующего подключения; ручной F2 всё ещё работает.
    readySince = nil
    status, tone = message, 'warning'
    chat(message)
    chat('\208\229\234\238\236\229\237\228\224\246\232\255: \237\224\230\236\232\242\229 ' .. hotkeyName(cfg.settings.paymentHotkey) .. ' \228\235\255 \225\251\241\242\240\238\233 \238\239\235\224\242\251 \237\224\235\238\227\238\226.')
    debugLog('auto payment cancelled by player activity during 10-second spawn guard')
end

-- АКТИВНОСТЬ ПОСЛЕ СПАВНА: чат или новое нажатие W/A/S/D отменяют автооплату этой сессии.
local function tickAutoActivityGuard(t)
    if not autoActivityGuardActive then return end
    if t >= autoActivityGuardUntil or not enabled[0] or not autoPay[0] or sessionUsed or paymentRunning then
        autoActivityGuardActive, autoActivityGuardUntil = false, 0
        return
    end
    if sampIsChatInputActive() then
        cancelAutoPayByActivity('\192\226\242\238\238\239\235\224\242\224 \238\242\236\229\237\229\237\224: \226\251 \238\242\234\240\251\235\232 \247\224\242 \226 \239\229\240\226\251\229 10 \241\229\234\243\237\228 \239\238\241\235\229 \241\239\224\226\237\224.')
        return
    end
    if wasKeyPressed(87) or wasKeyPressed(65) or wasKeyPressed(83) or wasKeyPressed(68) then
        cancelAutoPayByActivity('\192\226\242\238\238\239\235\224\242\224 \238\242\236\229\237\229\237\224: \226\251 \237\224\247\224\235\232 \228\226\232\230\229\237\232\229 \226 \239\229\240\226\251\229 10 \241\229\234\243\237\228 \239\238\241\235\229 \241\239\224\226\237\224.')
    end
end
-- СОХРАНЕНИЕ: записывает переключатели, CEF-настройки, задержку и историю в INI.
local function saveConfig()
    cfg.settings.autoSelectSpawn = autoSpawn[0]
    cfg.settings.enabled, cfg.settings.autoPayOnConnect = enabled[0], autoPay[0]
    cfg.settings.periodicAutoPay = periodicAutoPay[0]
    cfg.settings.periodicHours = math.max(1, math.min(24, periodicHours[0]))
    cfg.settings.cefDebug = cefDebug[0]
    local ok, result = pcall(inicfg.save, cfg, 'ArizonaAutoTaxes')
    if not ok or result == false then chat('\206\248\232\225\234\224 \241\238\245\240\224\237\229\237\232\255 ArizonaAutoTaxes.ini.') end
end
-- ПОДКЛЮЧЕНИЕ: проверяет сетевое состояние SA-MP; само по себе оно ещё не означает спавн.
local function connected()
    return isSampAvailable() and sampGetGamestate() == 3
end
-- ГОТОВНОСТЬ ИГРОКА: требует подключения, спавна и живого персонажа.
local function spawned()
    return connected() and sampIsLocalPlayerSpawned() and doesCharExist(PLAYER_PED)
        and not isCharDead(PLAYER_PED)
end
-- ОКНО GTA: проверяет, что активное окно принадлежит игре, а не другой программе.
local function gameWindow()
    local hwnd = user32.AAT_GetForegroundWindow()
    if hwnd == nil then return nil end
    local pid = ffi.new('unsigned long[1]')
    user32.AAT_GetWindowThreadProcessId(hwnd, pid)
    if tonumber(pid[0]) ~= processId then return nil end
    if user32.AAT_IsIconic(hwnd) ~= 0 then return nil end
    return hwnd
end
-- УПРАВЛЕНИЕ: запрещает действия при открытом чате, паузе или потере фокуса.
local function inputReady()
    return gameWindow() ~= nil and not isPauseMenuActive() and not sampIsChatInputActive()
end

-- БЕЗОПАСНАЯ ПАУЗА: при свёрнутой GTA/AFK не отправляем CEF и dialog response.
-- Таймауты текущей оплаты сдвигаются, поэтому после возврата не происходит мгновенного timeout.
local function shiftPaymentTimers(ms)
    if not paymentRunning or not ms or ms <= 0 then return end
    due, deadline, startedAt = due + ms, deadline + ms, startedAt + ms
    if pendingDialog then pendingDialog.at = pendingDialog.at + ms end
end
local function setSafetyHold(ms, reason)
    local t = now()
    local newUntil = t + math.max(0, ms or 0)
    local base = math.max(t, safetyHoldUntil)
    if newUntil > base then shiftPaymentTimers(newUntil - base) end
    safetyHoldUntil = math.max(safetyHoldUntil, newUntil)
    readySince = nil
    if reason then debugLog(('safety hold %dms: %s'):format(ms or 0, tostring(reason))) end
end
local function isAfkReturnMessage(s)
    s = tostring(s or '')
    return s:find('\239\240\238\241\242\238\255\235\232', 1, true) ~= nil
        and s:find('afk', 1, true) ~= nil
end
-- ESC ДЛЯ MIMGUI: закрывает только окно AutoTaxes и не передаёт Escape самой GTA.
-- Перехватываем и key-down, и key-up: иначе пауза GTA может открыться на второй фазе клавиши.
local WM_KEYDOWN, WM_KEYUP = 0x0100, 0x0101
local WM_SYSKEYDOWN, WM_SYSKEYUP = 0x0104, 0x0105
local VK_ESCAPE = 0x1B
addEventHandler('onWindowMessage', function(msg, wparam, lparam)
    if tonumber(wparam) ~= VK_ESCAPE then return end
    local t = now()
    if not main_window_state[0] and not escapeKeyBlocked and t >= escapeConsumeUntil then return end

    if msg == WM_KEYDOWN or msg == WM_SYSKEYDOWN then
        if not escapeKeyBlocked and captureHotkey then
            captureHotkey = false
        elseif not escapeKeyBlocked and main_window_state[0] then
            main_window_state[0] = false
            menuSaveRequested = true
        end
        escapeKeyBlocked = true
        escapeConsumeUntil = t + 2000
    end

    if msg == WM_KEYDOWN or msg == WM_KEYUP or msg == WM_SYSKEYDOWN or msg == WM_SYSKEYUP then
        consumeWindowMessage(true, false)
        if msg == WM_KEYUP or msg == WM_SYSKEYUP then
            escapeKeyBlocked = false
            escapeConsumeUntil = t + 100
        end
    end
end)
-- CEF BITSTREAM: читаем сырые байты без изменения read pointer.
local function getBitStreamData(bs)
    local okSize, size = pcall(raknetBitStreamGetNumberOfBytesUsed, bs)
    local okPtr, ptr = pcall(raknetBitStreamGetDataPtr, bs)
    if not okSize or not okPtr or not size or size <= 0 or not ptr or ptr == 0 then return nil, 0 end
    return ffi.cast('const unsigned char*', ptr), tonumber(size)
end
local function readU16LE(data, offset, size)
    if not data or offset + 1 >= size then return nil end
    return tonumber(data[offset]) + tonumber(data[offset + 1]) * 256
end
-- Arizona Packet 220 / subId 18: uint16 string length + payload + uint32 server_id.
local function parseArizonaSend(bs)
    local data, size = getBitStreamData(bs)
    if not data or size < 4 then return nil, nil, size end
    local first = tonumber(data[0])
    local subOffset = first == CEF_PACKET_ID and 1 or 0
    local lenOffset = subOffset + 1
    local payloadOffset = lenOffset + 2
    local subId = tonumber(data[subOffset])
    if subId ~= CEF_SEND_SUBID then return subId, nil, size end
    local length = readU16LE(data, lenOffset, size)
    -- ASS_CEF authSpawn uses uint32 length; bank/banner events use uint16.
    if length and payloadOffset+2+length<=size and tonumber(data[payloadOffset])==0
        and tonumber(data[payloadOffset+1])==0 and length>=10
        and ffi.string(data+payloadOffset+2,10)=='authSpawn|' then payloadOffset=payloadOffset+2 end
    if not length or length < 0 or payloadOffset + length > size then return subId, nil, size end
    return subId, length > 0 and ffi.string(data + payloadOffset, length) or '', size
end
local function printablePacketText(bs)
    local data, size = getBitStreamData(bs)
    if not data then return '' end
    local best, cur = '', {}
    for i = 0, math.min(size, 768) - 1 do
        local b = tonumber(data[i])
        if b >= 32 and b <= 126 then
            cur[#cur + 1] = string.char(b)
        else
            if #cur >= 4 then local t = table.concat(cur); if #t > #best then best = t end end
            cur = {}
        end
    end
    if #cur >= 4 then local t = table.concat(cur); if #t > #best then best = t end end
    return best
end
local function validBankCefPayload(payload)
    return type(payload) == 'string' and payload:match('^launchedApp|%d+$') ~= nil
end
-- ОТПРАВКА CEF: штатный RakNet bitstream, без мыши и координат.
local function sendArizonaCef(payload)
    if not validBankCefPayload(payload) and payload ~= 'rewardBanner.close'
        and payload ~= 'rewardsNewYear.exit' and payload ~= 'securityBanner.close' then
        return false, 'invalid CEF payload'
    end
    if #payload > 65535 then return false, 'CEF payload is too long' end
    local bs = raknetNewBitStream()
    if not bs then return false, 'raknetNewBitStream failed' end
    local ok, err = pcall(function()
        raknetBitStreamWriteInt8(bs, CEF_PACKET_ID)
        raknetBitStreamWriteInt8(bs, CEF_SEND_SUBID)
        raknetBitStreamWriteInt16(bs, #payload)
        raknetBitStreamWriteString(bs, payload)
        raknetBitStreamWriteInt32(bs, 0)
        raknetSendBitStream(bs)
    end)
    raknetDeleteBitStream(bs)
    if not ok then return false, tostring(err) end
    cefLog('EMIT', CEF_SEND_SUBID, payload, #payload + 8)
    return true
end

-- ПОИСК ТЕКСТА: нормализует кодировку, убирает цветовые теги и приводит русский текст к нижнему регистру.
local function normalize(s)
    s = tostring(s or '')
    -- SA-MP RPC strings are CP1251; accept actual UTF-8 Cyrillic as well.
    if s:find('[\208\209][\128-\191]') then
        local ok, converted = pcall(function() return u8:decode(s, 'CP1251') end)
        if ok then s = converted end
    end
    s = s:gsub('{%x%x%x%x%x%x%x%x}', ''):gsub('{%x%x%x%x%x%x}', '')
    s = s:lower():gsub('[\192-\223]', function(c) return string.char(c:byte() + 32) end)
    return s:gsub('\168', '\184'):gsub('\184', '\229'):gsub('\160', ' '):gsub('\r', '')
end
local function has(s, part) return s:find(part, 1, true) ~= nil end
-- НЕТ НАЛОГОВ: распознаёт сообщения об отсутствии неоплаченных налогов.
local function noTaxes(s)
    return has(s, '\243 \226\224\241 \237\229\242 \237\224\235\238\227\238\226') or has(s, '\237\229\242 \237\224\235\238\227\238\226 \228\235\255 \238\239\235\224\242\251')
        or has(s, '\226\241\229 \237\224\235\238\227\232 \238\239\235\224\247\229\237\251') or has(s, '\237\224\235\238\227\238\226 \228\235\255 \238\239\235\224\242\251 \237\229\242')
        or has(s, '\243 \226\224\241 \237\229\242 \237\229\238\239\235\224\247\229\237\237\251\245 \237\224\235\238\227\238\226')
        or has(s, '\243 \226\224\241 \238\242\241\243\242\241\242\226\243\254\242 \237\229\238\239\235\224\247\229\237\237\251\229 \237\224\235\238\227\232')
end
-- РЕЗУЛЬТАТ СЕРВЕРА: отличает успешную оплату, отсутствие налогов и отказ.
local function serverResult(s)
    if (paymentSent or has(s, '\237\224\235\238\227')) and has(s, '\237\229\228\238\241\242\224\242\238\247\237\238') and (has(s, '\228\229\237\229\227') or has(s, '\241\240\229\228\241\242\226')) then
        return {kind = 'error', text = '\205\229\228\238\241\242\224\242\238\247\237\238 \241\240\229\228\241\242\226 \228\235\255 \238\239\235\224\242\251'}
    end
    if has(s, '\237\229 \243\228\224\235\238\241\252 \238\239\235\224\242\232\242\252') or has(s, '\238\248\232\225\234\224 \238\239\235\224\242\251 \237\224\235\238\227') then
        return {kind = 'error', text = '\209\229\240\226\229\240 \238\242\234\235\238\237\232\235 \238\239\235\224\242\243 \237\224\235\238\227\238\226'}
    end
    if paymentSent and (has(s, '\226\251 \243\241\239\229\248\237\238 \238\239\235\224\242\232\235\232') or has(s, '\226\251 \238\239\235\224\242\232\235\232')
        or has(s, '\237\224\235\238\227\232 \243\241\239\229\248\237\238 \238\239\235\224\247\229\237\251') or has(s, '\237\224\235\238\227\232 \238\239\235\224\247\229\237\251'))
        and has(s, '\237\224\235\238\227') then
        return {kind = 'success', text = '\205\224\235\238\227\232 \238\239\235\224\247\229\237\251'}
    end
    if noTaxes(s) then return {kind = 'empty', text = '\205\224\235\238\227\238\226 \228\235\255 \238\239\235\224\242\251 \237\229\242'} end
end
-- СТРОКА НАЛОГОВ: находит пункт по тексту и вычисляет индекс списка с нуля.
-- Для TABLIST_HEADERS строка заголовка не считается пунктом списка.
local function taxItem(style, text)
    if style ~= 2 and style ~= 4 and style ~= 5 then return nil end
    local row = 0
    for line in (normalize(text) .. '\n'):gmatch('(.-)\n') do
        if has(line, '\238\239\235\224\242\224 \226\241\229\245 \237\224\235\238\227\238\226') then
            local index = row - (style == 5 and 1 or 0)
            if index >= 0 then return index end
        end
        row = row + 1
    end
end
-- ПОДТВЕРЖДЕНИЕ: проверяет заголовок/текст налогового диалога и кнопку «ОПЛАТИТЬ».
local function isConfirmation(style, title, b1, text)
    if style ~= 0 then return false end
    title, b1, text = normalize(title), normalize(b1), normalize(text)
    return has(b1, '\238\239\235\224\242\232\242\252') and (has(title, '\238\239\235\224\242\224 \226\241\229\245 \237\224\235\238\227\238\226')
        or (has(text, '\226\251 \245\238\242\232\242\229 \238\239\235\224\242\232\242\252') and has(text, '\237\224\235\238\227')))
end
-- СОСТОЯНИЯ: переключает этап оплаты, обновляет статус, срок действия и таймаут.
local function state(name, label, delay, timeout)
    currentState, status, tone = name, label, 'busy'
    due, deadline = now() + (delay or 0), now() + (timeout or 10000)
    debugLog('state=' .. name)
end
-- ЗАКРЫТИЕ ТЕЛЕФОНА: отправляет /phone один раз, только если скрипт ранее открывал телефон.
local function closePhone()
    if phoneOpenedByScript then
        phoneOpenedByScript = false -- Clear BEFORE sending; never retry a toggle.
        if connected() then sampSendChat('/phone') end
    end
end
-- ЗАВЕРШЕНИЕ: освобождает ввод, закрывает телефон, сохраняет результат и снимает флаг занятости.
local function finish(kind, message)
    if kind == 'success' or kind == 'empty' then
        sessionPaid = true
        if periodicAutoPay[0] then
            cfg.settings.periodicLastAttemptEpoch = os.time()
        end
    end
    menuPauseStart, inputPauseStart = nil, nil
    pendingDialog, bankLearnCandidate = nil, nil
    currentState = 'CLOSING_PHONE'
    local ok, err = pcall(closePhone)
    if not ok then debugLog('phone cleanup: ' .. tostring(err)) end
    paymentRunning, paymentSent, resultSignal = false, false, nil
    phoneCefConfirmed, learningBank = false, false
    currentPaymentSource = nil
    status = (kind == 'error' and '\206\248\232\225\234\224: ' or '') .. message
    tone = kind == 'error' and 'error' or (kind == 'success' or kind == 'empty') and 'success' or 'warning'
    cfg.history.lastResult = status
    if kind == 'success' then cfg.history.lastPayment = os.date('%d.%m.%Y %H:%M:%S') end
    debugLog('state=' .. (kind == 'error' and 'ERROR' or 'SUCCESS') .. ' result=' .. status)
    saveConfig()
    chat(status)
    currentState = 'IDLE'
end
-- ВЫБОР СПАВНА: ищет место по названию, независимо от номера строки и dialog ID.
local function isSpawnMenu(title, style)
    return (style == 2 or style == 4 or style == 5)
        and has(normalize(title), '\226\251\225\238\240 \236\229\241\242\224 \241\239\224\226\237\224')
end
-- Store labels only. A response always resolves against the current server menu.
function ext.setLabels(names, persist)
    local rows,seen,packed={},{},{}
    for _,name in ipairs(names) do
        local clean=name:gsub('{%x%x%x%x%x%x%x%x}',''):gsub('{%x%x%x%x%x%x}',''):match('^%s*(.-)%s*$')
        local key=normalize(clean)
        if key~='' and not seen[key] then
            seen[key]=true
            rows[#rows+1]={name=clean,key=key,label=uiText(clean)}
            packed[#packed+1]=(clean:gsub('.',function(c) return ('%02x'):format(c:byte()) end))
        end
    end
    if #rows==0 then return end
    ext.labels=rows
    local value='v1:'..table.concat(packed,',')
    if persist and cfg.settings.spawnLabels~=value then
        cfg.settings.spawnLabels=value
        ext.labelsDirty=true
    end
end
do
    local saved={}
    for hex in (cfg.settings.spawnLabels:match('^v1:(.+)$') or ''):gmatch('[%x]+') do
        saved[#saved+1]=(hex:gsub('%x%x',function(v)return string.char(tonumber(v,16)) end))
    end
    ext.setLabels(#saved>0 and saved or spawnOptions,false)
end
function ext.dialogRows(text,style)
    if ext.rows and ext.rowsText==text and ext.rowsStyle==style then return ext.rows end
    local rows,names={},{}
    local index=style==5 and -1 or 0
    for raw in (tostring(text or '')..'\n'):gmatch('(.-)\n') do
        if index>=0 then
            local input=raw:match('^[^\t]*'):gsub('{%x%x%x%x%x%x%x%x}',''):gsub('{%x%x%x%x%x%x}',''):match('^%s*(.-)%s*$')
            local name=input:gsub('^%[%d+%]%s*','')
            if name~='' then
                names[#names+1]=name
                rows[#rows+1]={index=index,input=input,key=normalize(name)}
            end
        end
        index=index+1
    end
    ext.rowsText,ext.rowsStyle,ext.rows=text,style,rows
    ext.setLabels(names,true)
    return rows
end
local function spawnItem(text,style)
    local wanted=normalize(cfg.settings.spawnName~='' and cfg.settings.spawnName or spawnOptions[cfg.settings.spawnChoice+1])
    for _,row in ipairs(ext.dialogRows(text,style)) do
        if row.key==wanted then return row.index,row.input end
    end
end
-- Обновление того же меню не должно заново запускать минутный таймер.
local function rememberSpawnMenu(id, text, style, t, nativeSeen)
    ext.dialogRows(text,style)
    if spawnMenu and spawnMenu.id == id then
        if spawnMenu.text ~= text or spawnMenu.style ~= style then
            spawnMenu.confirmAt = nil
        end
        spawnMenu.text, spawnMenu.style = text, style
    else
        spawnMenu = {id=id, text=text, style=style}
    end
    spawnMenu.nativeSeen = spawnMenu.nativeSeen or nativeSeen == true
    readySince = nil
end

-- Ответ отправлен и меню действительно закрылось: только теперь снимаем блокировку телефона.
local function completeSpawnSelection(t)
    local wasAutomatic = spawnAttempt and spawnAttempt.automatic
    spawnMenu, spawnAttempt = nil, nil
    spawnSelected, spawnSettleUntil, readySince = true, t+2000, nil
    if wasAutomatic and not autoCancelledByActivity and not sessionPaid then sessionUsed = false end
    status, tone = '\204\229\241\242\238 \241\239\224\226\237\224 \226\251\225\240\224\237\238; \238\230\232\228\224\254 \227\238\242\238\226\237\238\241\242\252 \232\227\240\238\234\224', 'busy'
    debugLog('spawn selection completed: response observed and dialog gone')
end

-- Проверяет ЖИВОЙ диалог, а не один флаг spawned. Никаких кликов, Enter и постоянных ID.
local function tickSpawn(t)
    if not connected() then return false end
    if spawnMenu and spawnMenu.suppressed and (not enabled[0] or not autoSpawn[0]
        or spawnItem(spawnMenu.text, spawnMenu.style) == nil) then
        sampShowDialog(spawnMenu.id, spawnMenu.title, spawnMenu.text,
            spawnMenu.button1, spawnMenu.button2, spawnMenu.style)
        spawnMenu.suppressed, spawnMenu.nativeSeen = false, true
    end
    local active = sampIsDialogActive()
    local nativeSpawn = active and isSpawnMenu(sampGetDialogCaption(), sampGetCurrentDialogType())
    local liveId = active and sampGetCurrentDialogId() or nil
    if nativeSpawn then
        rememberSpawnMenu(liveId, sampGetDialogText(), sampGetCurrentDialogType(), t, true)
    end
    -- Arizona может заменить нативное окно на CEF, сохранив стандартный RPC.
    -- Отсутствие native dialog тогда НЕ означает, что полученное меню исчезло.
    local liveSpawn = nativeSpawn or (not active and spawnMenu and not spawnMenu.nativeSeen)
    if liveSpawn and not nativeSpawn then liveId = spawnMenu.id end

    -- Нативное закрытие и исходящий RPC — разные факты. Не считаем попытку успешной заранее.
    if spawnAttempt then
        local a = spawnAttempt
        if liveSpawn and liveId ~= a.id then
            spawnAttempt = nil -- Новый диалог: старый ID больше не используем.
        elseif nativeSpawn and a.text and sampGetDialogText() ~= a.text then
            spawnAttempt = nil -- Строки изменились: старый индекс нельзя отправлять повторно.
        elseif active and not liveSpawn then
            spawnAttempt, spawnMenu = nil, nil -- Посторонний диалог не подтверждаем.
            return false
        else
            if not enabled[0] or not inputReady() or main_window_state[0] then return true end
            -- В отдельных сборках CloseCurrentDialogWithButton закрывает окно без исходящего RPC.
            -- Только если onSendDialogResponse его НЕ наблюдал, отправляем ровно один ответ вручную.
            if a.automatic and not a.responseSeen and not a.fallbackSent and t-a.sentAt >= 300 then
                a.fallbackSent = true
                spawnAutoSending = true
                local ok, err = pcall(sampSendDialogResponse, a.id, 1, a.item, a.input)
                spawnAutoSending = false
                debugLog(('spawn explicit response id=%d item=%d input=%s ok=%s'):format(a.id,a.item,a.input,tostring(ok)))
                if not ok then debugLog(tostring(err)) end
            end
            if a.responseSeen and not nativeSpawn and (a.nativeSeen or a.serverAcknowledged or a.suppressed or not a.automatic) then
                -- Несколько кадров без диалога защищают от немедленного переоткрытия сервером.
                a.goneAt = a.goneAt or t
                if t-a.goneAt >= 500 then completeSpawnSelection(t) end
                return true
            end
            if liveSpawn then a.goneAt = nil end
            if t-a.sentAt < SPAWN_ACK_MS then
                status, tone = '\207\240\238\226\229\240\255\254 \231\224\234\240\251\242\232\229 \236\229\237\254 \241\239\224\226\237\224...', 'busy'
                return true
            end
            spawnAttempt = nil
            if not liveSpawn then
                -- Диалог уже исчез: не отправляем ещё один ответ на устаревший ID.
                spawnMenu, readySince, spawnSettleUntil = nil, nil, t+2000
                debugLog('spawn dialog gone but response not confirmed; no blind retry')
                return true
            end
            status, tone = '\204\229\237\254 \241\239\224\226\237\224 \238\241\242\224\235\238\241\252 \238\242\234\240\251\242\251\236; \238\230\232\228\224\254 \234\238\237\242\240\238\235\252 120 \241\229\234\243\237\228', 'warning'
            debugLog('spawn selection not completed: live dialog still present')
        end
    end

    -- Удалённое/закрытое пользователем меню не должно оставаться вечной блокировкой.
    if not liveSpawn then
        if spawnMenu then spawnMenu, readySince, spawnSettleUntil = nil, nil, t+2000 end
        return t < spawnSettleUntil
    end
    readySince = nil
    if paymentRunning then finish('error', '\206\239\235\224\242\224 \239\240\232\238\241\242\224\237\238\226\235\229\237\224: \238\242\234\240\251\242\238 \236\229\237\254 \241\239\224\226\237\224') end
    local watchdog = firstSpawnAt and t-firstSpawnAt >= SPAWN_WATCHDOG_MS
        and not sessionPaid and not spawnWatchdogUsed
    if not enabled[0] or not autoSpawn[0] then
        status, tone = '\206\230\232\228\224\254 \240\243\247\237\238\233 \226\251\225\238\240 \236\229\241\242\224 \241\239\224\226\237\224', 'warning'
        return true
    end
    if sessionPaid then return true end
    if not watchdog and spawnSelected then
        status, tone = '\206\230\232\228\224\254 \226\251\225\238\240 \236\229\241\242\224 \241\239\224\226\237\224', 'warning'
        return true
    end
    if spawnWatchdogUsed and spawnSelected then
        status, tone = '\204\229\237\254 \241\239\224\226\237\224 \237\229 \231\224\234\240\251\235\238\241\252 \239\238\241\235\229 \239\238\226\242\238\240\237\238\233 \239\238\239\251\242\234\232; \226\251\225\229\240\232\242\229 \226\240\243\247\237\243\254', 'warning'
        return true
    end
    local item, inputText = spawnItem(spawnMenu.text, spawnMenu.style)
    if item == nil then
        status, tone = '\204\229\241\242\238 \171' .. (cfg.settings.spawnName ~= '' and cfg.settings.spawnName or spawnOptions[cfg.settings.spawnChoice+1]) .. '\187 \238\242\241\243\242\241\242\226\243\229\242; \226\251\225\229\240\232\242\229 \226\240\243\247\237\243\254', 'warning'
        return true
    end
    if not inputReady() or main_window_state[0] then return true end
    if not nativeSpawn then
        -- Только данные реально полученного onShowDialog; ID и номер строки не угадываются.
        if watchdog then
            spawnWatchdogUsed = true
            chat('\207\240\238\248\235\238 2 \236\232\237\243\242\251: \239\238\226\242\238\240\255\254 \238\242\226\229\242 \239\238\235\243\247\229\237\237\238\236\243 \236\229\237\254 \241\239\224\226\237\224 \247\229\240\229\231 RPC.')
        end
        spawnAttempt = {id=spawnMenu.id, item=item, input=inputText or '', text=spawnMenu.text,
            sentAt=t, automatic=true, nativeSeen=false, responseSeen=false, fallbackSent=true, suppressed=spawnMenu.suppressed}
        spawnSelected, spawnAutoSending = true, true
        local ok, err = pcall(sampSendDialogResponse, spawnMenu.id, 1, item, inputText or '')
        spawnAutoSending = false
        debugLog(('spawn CEF-backed RPC id=%d item=%d input=%s ok=%s'):format(
            spawnMenu.id,item,inputText or '',tostring(ok)))
        if not ok then debugLog(tostring(err)) end
        status, tone = '\206\230\232\228\224\254 \239\238\228\242\226\229\240\230\228\229\237\232\229 \226\251\225\238\240\224 \241\239\224\226\237\224 \238\242 \241\229\240\226\229\240\224', 'busy'
        return true
    end
    if spawnMenu.selectionFailed then
        if watchdog then spawnMenu.selectionFailed, spawnMenu.selectionTries = false, 0
        else return true end
    end
    -- Выделение пересчитывается при изменении выбранного места или содержимого меню.
    if not spawnMenu.confirmAt or spawnMenu.selectedItem ~= item then
        spawnMenu.selectionTries = (spawnMenu.selectionTries or 0) + 1
        sampSetCurrentDialogListItem(item)
        spawnMenu.confirmAt, spawnMenu.selectedItem = t+150, item
        return true
    end
    if t < spawnMenu.confirmAt then return true end
    if not sampIsDialogActive() or sampGetCurrentDialogId() ~= spawnMenu.id
        or not isSpawnMenu(sampGetDialogCaption(), sampGetCurrentDialogType()) then return true end
    if sampGetCurrentDialogListItem() ~= item then
        spawnMenu.confirmAt = nil
        if spawnMenu.selectionTries >= 3 then
            spawnMenu.selectionFailed = true
            spawnSelected = true
            if watchdog then spawnWatchdogUsed = true end
            status, tone = 'SA-MP \237\229 \239\240\232\236\229\237\232\235 \226\251\225\238\240 \241\242\240\238\234\232 \241\239\224\226\237\224; \226\251\225\229\240\232\242\229 \226\240\243\247\237\243\254', 'error'
            chat(status)
        end
        return true
    end
    if watchdog then
        spawnWatchdogUsed = true
        chat('\207\240\238\248\235\238 2 \236\232\237\243\242\251: \236\229\237\254 \241\239\224\226\237\224 \238\242\234\240\251\242\238, \237\224\235\238\227\232 \237\229 \238\239\235\224\247\229\237\251. \207\238\226\242\238\240\255\254 \226\251\225\238\240.')
    end
    spawnAttempt = {id=spawnMenu.id, item=item, input=inputText or '', text=spawnMenu.text, sentAt=t,
        automatic=true, nativeSeen=true, responseSeen=false, fallbackSent=false}
    spawnSelected = true -- Лимит обычной попытки; НЕ признак успешного закрытия.
    spawnAutoSending = true
    local ok, err = pcall(sampCloseCurrentDialogWithButton, 1)
    spawnAutoSending = false
    debugLog(('spawn native response id=%d item=%d input=%s watchdog=%s ok=%s'):format(
        spawnAttempt.id, item, inputText or '', tostring(watchdog), tostring(ok)))
    if not ok then debugLog(tostring(err)) end
    status, tone = '\194\251\225\232\240\224\254 \241\239\224\226\237: ' .. (cfg.settings.spawnName ~= '' and cfg.settings.spawnName or spawnOptions[cfg.settings.spawnChoice+1]), 'busy'
    return true
end


local function periodicRemainingSeconds()
    local hours = math.max(1, math.min(24, cfg.settings.periodicHours))
    return math.max(0, cfg.settings.periodicLastAttemptEpoch + hours*3600 - os.time())
end
-- CEF СПАВН: только реальные имена/ID из event.auth.initializeSpawnPoints.
-- Протокол authSpawn взят из ASS_CEF / AutoSelectSpawnV4, а не из номера строки диалога.
function ext.spawnPoints(payload)
    if type(payload) ~= 'table' then return end
    local points = payload.points or payload.spawnPoints or payload.spawns or payload
    if type(points[1]) == 'table' and type(points[1][1]) == 'table' then points = points[1] end
    local parsed = {}
    for _, p in ipairs(points) do
        if type(p) == 'table' then
            local id, name = p.id or p.spawnId or p.spawn_id, p.spawn or p.name or p.title
            if type(name) == 'string' and (type(id) == 'number' or type(id) == 'string')
                and tostring(id):match('^%d+$') then
                -- normalize() handles both UTF-8 and CP1251; retain readable original name for UI.
                local cp = name
                if name:find('[\208\209][\128-\191]') then
                    local ok, v = pcall(function() return u8:decode(name, 'CP1251') end)
                    if ok then cp = v end
                end
                parsed[#parsed+1] = {id=tostring(id), name=cp}
            end
        end
    end
    if #parsed == 0 then return end
    local signature = ''
    for _, p in ipairs(parsed) do signature = signature .. p.id .. ':' .. p.name .. ';' end
    cefSpawnPoints = parsed
    if ext.cefMenu and ext.cefMenu.signature == signature then return end
    local names={}
    for _,point in ipairs(parsed) do names[#names+1]=point.name end
    ext.rowsText=nil
    ext.setLabels(names,true)
    ext.cefMenu = {signature=signature, tries=0}
    spawnMenu, spawnAttempt, readySince = nil, nil, nil
    spawnSelected = false
    debugLog('CEF spawn received: ' .. #parsed .. ' points')
end
function ext.sendSpawn(id)
    local payload = 'authSpawn|' .. id
    ext.sending = true
    local ok, err
    if ext.acef then
        ok, err = pcall(ext.acef.send, 'onArizonaSend', {server_id=0,text=payload})
    else
        -- В приложенных ASS_CEF/AutoSelectSpawnV4 для authSpawn указан uint32 length.
        -- Баннеры/банк используют другой подтверждённый этими файлами формат uint16.
        local bs = raknetNewBitStream()
        if not bs then ext.sending=false return false, 'bitstream allocation failed' end
        ok, err = pcall(function()
            raknetBitStreamWriteInt8(bs,220); raknetBitStreamWriteInt8(bs,18)
            raknetBitStreamWriteInt32(bs,#payload); raknetBitStreamWriteString(bs,payload)
            raknetBitStreamWriteInt32(bs,0); raknetSendBitStreamEx(bs,1,7,1)
        end)
        raknetDeleteBitStream(bs)
    end
    ext.sending = false
    return ok and err ~= false, err
end
function ext.completeCEF(t)
    ext.cefMenu = nil
    spawnSelected, spawnSettleUntil, readySince = true, t+2000, nil
    if not autoCancelledByActivity and not sessionPaid then sessionUsed=false end
    status, tone = 'CEF: \226\251\225\238\240 \236\229\241\242\224 \241\239\224\226\237\224 \239\238\228\242\226\229\240\230\228\184\237', 'busy'
end
function ext.tickCEFSpawn(t)
    local m = ext.cefMenu
    if not m then return false end
    readySince = nil
    if (m.ack or (m.serverPosition and m.serverControl)) and spawned() then ext.completeCEF(t) return true end
    if paymentRunning then finish('error', '\206\242\234\240\251\242\238 \236\229\237\254 CEF \241\239\224\226\237\224') end
    if not enabled[0] or not autoSpawn[0] then
        status,tone='\206\230\232\228\224\254 \240\243\247\237\238\233 \226\251\225\238\240 CEF \241\239\224\226\237\224','warning'; return true
    end
    if not inputReady() or main_window_state[0] or sampIsDialogActive() then return true end
    if m.sentAt then
        if t-m.sentAt < 10000 then status,tone='\206\230\232\228\224\254 \239\238\228\242\226\229\240\230\228\229\237\232\229 CEF \241\239\224\226\237\224...','busy'; return true end
        if m.tries >= 2 or not firstSpawnAt or t-firstSpawnAt < 120000 then
            status,tone='CEF \241\239\224\226\237 \237\229 \239\238\228\242\226\229\240\230\228\184\237; \242\229\235\229\244\238\237 \238\230\232\228\224\229\242 \231\224\234\240\251\242\232\255 \236\229\237\254','warning'; return true
        end
    end
    local wanted=normalize(cfg.settings.spawnName ~= '' and cfg.settings.spawnName or spawnOptions[cfg.settings.spawnChoice+1])
    local chosen
    for _, p in ipairs(cefSpawnPoints) do if normalize(p.name)==wanted then chosen=p break end end
    if not chosen then status,tone='\194\251\225\240\224\237\237\238\229 \236\229\241\242\238 \238\242\241\243\242\241\242\226\243\229\242 \226 CEF \241\239\232\241\234\229; \226\251\225\229\240\232\242\229 \228\240\243\227\238\229 \226 /tax','warning'; return true end
    m.tries, m.sentAt, m.id = m.tries+1, t, chosen.id
    local ok, err=ext.sendSpawn(chosen.id)
    debugLog('CEF spawn id=' .. chosen.id .. ' name=' .. chosen.name .. ' sent=' .. tostring(ok))
    if not ok then status,tone='\206\248\232\225\234\224 \238\242\239\240\224\226\234\232 CEF \241\239\224\226\237\224: '..tostring(err),'error' end
    return true
end

-- БАННЕРЫ: события и команды взяты из трёх приложенных скриптов Freym.
-- Очередь исполняется только в активной игре, перед оплатой или во время неё.
function ext.observeCEF(text)
    if type(text) ~= 'string' then return end
    local event, data = text:match("window%.executeEvent%('([%w%.]+)',%s*`(.-)`%)")
    if not event then event,data=text:match("window%.executeEvent%('([%w%.]+)',%s*'(.-)'%)") end
    if event == 'event.auth.initializeSpawnPoints' and data then
        local ok, decoded = pcall(decodeJson,data)
        if ok then ext.spawnPoints(decoded) else debugLog('CEF spawn JSON decode failed') end
    end
    local payload
    if has(text,'event.rewardBanner.initializeRewards') or has(text,'event.rewardBanner.initializeData')
        or (has(text,'event.setActiveView') and has(text,'RewardBanner')) then payload='rewardBanner.close'
    elseif has(text,'event.setActiveView') and has(text,'RewardsNewYear') then payload='rewardsNewYear.exit'
    elseif has(text,'securityBanner') and has(text,'cef.modals.showModal') then payload='securityBanner.close' end
    if payload then
        for _, existing in ipairs(ext.bannerQueue) do if existing==payload then return end end
        ext.bannerQueue[#ext.bannerQueue+1]=payload
    end
end
function ext.closeBanner(t)
    if not cfg.settings.closeBanners or #ext.bannerQueue==0 then return false end
    if not enabled[0] or not inputReady() or not connected() or main_window_state[0] then return false end
    if t < (ext.bannerNextAt or 0) then return true end
    local payload=ext.bannerQueue[1]
    if t-(ext.bannerLast[payload] or -10000)<2000 then
        ext.bannerNextAt=ext.bannerLast[payload]+2000
        return true -- Повторно появившееся окно сохраняем в очереди до конца cooldown.
    end
    if t-(ext.bannerLast[payload] or -10000)>=2000 then
        local ok,err=sendArizonaCef(payload)
        debugLog('banner close '..payload..' ok='..tostring(ok)..' '..tostring(err or ''))
        if not ok then
            ext.bannerFailures=(ext.bannerFailures or 0)+1
            ext.bannerNextAt=t+500
            if ext.bannerFailures>=2 then
                ext.bannerQueue={}
                if paymentRunning then finish('error','\205\229 \243\228\224\235\238\241\252 \231\224\234\240\251\242\252 CEF \225\224\237\237\229\240: '..payload) end
            end
            return true
        end
        ext.bannerLast[payload]=t
    end
    table.remove(ext.bannerQueue,1)
    ext.bannerFailures=0
    ext.bannerNextAt=t+200
    return true
end
-- Не меняем указатель чтения чужих обработчиков. Для сжатого Packet220
-- временно читаем штатным декодером RakNet и обязательно восстанавливаем offset.
function ext.receive(id,bs)
    if id==239 then
        local data,size=getBitStreamData(bs)
        if data and size<=262144 then ext.observeCEF(ffi.string(data,size)) end
    elseif id==220 then
        local offset=raknetBitStreamGetReadOffset(bs)
        local ok,text=pcall(function()
            raknetBitStreamSetReadOffset(bs,0)
            if raknetBitStreamReadInt8(bs)~=220 or raknetBitStreamReadInt8(bs)~=17 then return end
            raknetBitStreamIgnoreBits(bs,32)
            local length=raknetBitStreamReadInt16(bs)
            if length<0 then length=length+65536 end
            local encoded=raknetBitStreamReadInt8(bs)
            if encoded<0 then encoded=encoded+256 end
            if length>32768 then return end
            return encoded~=0 and raknetBitStreamDecodeString(bs,length+encoded) or raknetBitStreamReadString(bs,length)
        end)
        raknetBitStreamSetReadOffset(bs,offset)
        if ok and text then ext.observeCEF(text) end
    end
end
-- Необязательная библиотека ASS_CEF. Без неё работает исходный протокол этих примеров.
do
    local ok, acef=pcall(require,'arizona-events')
    if ok and type(acef)=='table' and type(acef.send)=='function' then
        ext.acef=acef
        local previous=acef.onArizonaDisplay
        function acef.onArizonaDisplay(packet)
            local decodedOk=pcall(function()
                acef.decode(packet)
                if packet.event=='event.auth.initializeSpawnPoints' then ext.spawnPoints(packet.json) end
            end)
            if not decodedOk then debugLog('arizona-events spawn decode failed') end
            if previous then return previous(packet) end
        end
    end
end

-- ЗАПУСК ОПЛАТЫ: проверяет переключатели и игрока, не допускает второй процедуры.
-- Здесь начинается ручная и автоматическая оплата; меню закрывается перед работой с телефоном.
local function startTaxPayment(fast, source, forceLearn)
    source = source or 'manual'
    if paymentRunning then chat('\206\239\235\224\242\224 \243\230\229 \226\251\239\238\235\237\255\229\242\241\255') return false end
    if not enabled[0] then chat('\209\234\240\232\239\242 \226\251\234\235\254\247\229\237. \194\234\235\254\247\232\242\229 \229\227\238 \226 /tax.') return false end
    if ext.cefMenu or spawnMenu or spawnAttempt or now() < spawnSettleUntil then chat('\209\237\224\247\224\235\224 \231\224\226\229\240\248\232\242\229 \226\251\225\238\240 \241\239\224\226\237\224.') return false end
    if not spawned() then chat('\209\237\224\247\224\235\224 \226\238\233\228\232\242\229 \237\224 \241\229\240\226\229\240 \232 \228\238\230\228\232\242\229\241\252 \241\239\224\226\237\224.') return false end
    if not inputReady() or sampIsDialogActive() then
        chat('\199\224\234\240\238\233\242\229 \247\224\242, \228\232\224\235\238\227 \232\235\232 \239\224\243\231\243 \232 \226\229\240\237\232\242\229\241\252 \226 \238\234\237\238 GTA.') return false
    end
    local haveBank = validBankCefPayload(cfg.settings.bankCefPayload)
    if (source == 'auto' or source == 'periodic') and not haveBank then
        status, tone = '\205\243\230\237\238 \238\228\232\237 \240\224\231 \232\231\243\247\232\242\252 CEF \225\224\237\234\224. \205\224\230\236\232\242\229 ' .. hotkeyName(cfg.settings.paymentHotkey) .. '.', 'warning'
        chat(status)
        return false
    end
    fastPayment = fast == true
    currentPaymentSource = source
    main_window_state[0] = false
    sessionUsed = true
    paymentRunning, paymentSent = true, false
    pendingDialog, resultSignal = nil, nil
    phoneCefConfirmed, phoneOpenedByScript = false, false
    learningBank = forceLearn == true or not haveBank
    bankLearnCandidate = nil
    startedAt = now()
    if cfg.settings.closeBanners then
        ext.bannerQueue = {'rewardBanner.close', 'rewardsNewYear.exit', 'securityBanner.close'}
    end
    state('CLEARING_BANNERS', '\207\238\228\227\238\242\224\226\235\232\226\224\254 \232\237\242\229\240\244\229\233\241...', fastPayment and 50 or 150, 6000)
    if learningBank then
        chat('\208\229\230\232\236 \238\225\243\247\229\237\232\255 CEF: \239\238\241\235\229 \238\242\234\240\251\242\232\255 \242\229\235\229\244\238\237\224 \238\228\232\237 \240\224\231 \237\224\230\236\232\242\229 \239\240\232\235\238\230\229\237\232\229 \193\224\237\234 \226\240\243\247\237\243\254.')
    else
        chat(fastPayment and '\193\251\241\242\240\224\255 \238\239\235\224\242\224 \239\238 ' .. hotkeyName(cfg.settings.paymentHotkey) .. '...' or '\205\224\247\232\237\224\254 \224\226\242\238\238\239\235\224\242\243 \237\224\235\238\227\238\226...')
    end
    return true
end

-- ВХОДЯЩИЕ ДИАЛОГИ: распознаёт список налогов и подтверждение без постоянного dialog ID.
-- Подходящий диалог перехватывается, а ответ отправляется позже из tickPayment.
function sampev.onShowDialog(id, style, title, button1, button2, text)
    debugLog(('dialog=%s style=%s title=%s b1=%s b2=%s state=%s'):format(
        tostring(id), tostring(style), tostring(title), tostring(button1), tostring(button2), currentState))
    if isSpawnMenu(title, style) then
        rememberSpawnMenu(id, text, style, now())
        readySince = nil
        if enabled[0] and autoSpawn[0]
            and spawnItem(text, style) ~= nil then
            spawnMenu.suppressed, spawnMenu.title = true, title
            spawnMenu.button1, spawnMenu.button2 = button1, button2
            return false -- AutoSelectSpawnV4: не создаём окно, которое потом может зависнуть.
        end
        return
    end
    spawnMenu = nil
    if not paymentRunning or not enabled[0] then return end
    if currentState == 'OPENING_PHONE' or currentState == 'WAIT_PHONE_CEF' or currentState == 'WAIT_BANK_LEARN_CLICK' then return end
    local result = serverResult(normalize(text))
    if result then resultSignal = result return false end
    if currentState == 'OPENING_BANK_CEF' or currentState == 'WAITING_INFO_DIALOG' then
        local index = taxItem(style, text)
        if index ~= nil then
            if learningBank and bankLearnCandidate then
                cfg.settings.bankCefPayload = bankLearnCandidate
                learningBank = false
                chat('CEF \193\224\237\234\224 \241\238\245\240\224\237\184\237: ' .. bankLearnCandidate)
                saveConfig()
            end
            pendingDialog = {id = id, item = index, kind = 'list', input = '\206\239\235\224\242\224 \226\241\229\245 \237\224\235\238\227\238\226', at = now() + (fastPayment and 80 or 200)}
            -- Suppress only the recognized dialog. Sending the response later
            -- avoids RPC reentrancy and needs no extra local close/second RPC.
            return false
        end
    end
    if currentState == 'WAITING_CONFIRM_DIALOG' and isConfirmation(style, title, button1, text) then
        pendingDialog = {id = id, item = 0, kind = 'confirm', at = now() + (fastPayment and 80 or 250)}
        return false
    end
    -- Never answer another script's dialog, login, or a changed bank menu.
    if tonumber(id) ~= 65535 and tonumber(id) ~= -1 then
        pendingDialog = nil
        resultSignal = {kind = 'error', text = '\207\238\255\226\232\235\241\255 \239\238\241\242\238\240\238\237\237\232\233 \232\235\232 \237\229\232\231\226\229\241\242\237\251\233 \228\232\224\235\238\227'}
    end
end
-- СООБЩЕНИЯ СЕРВЕРА: во время оплаты ищет подтверждение, отсутствие налогов или ошибку.
function sampev.onServerMessage(color, text)
    local s = normalize(text)
    if ext.cefMenu and has(s, '\226\251 \226\251\225\240\224\235\232 \236\229\241\242\238\236 \241\239\224\226\237\224') then ext.cefMenu.ack=true end
    if spawnAttempt and has(s, '\226\251 \226\251\225\240\224\235\232 \236\229\241\242\238\236 \241\239\224\226\237\224') then
        spawnAttempt.responseSeen = true
        spawnAttempt.serverAcknowledged = true
        debugLog('spawn server acknowledgement received')
    end

    if isAfkReturnMessage(s) then setSafetyHold(300, 'AFK return') end

    if paymentRunning and enabled[0] and currentState ~= 'OPENING_PHONE'
        and currentState ~= 'WAIT_PHONE_CEF' and currentState ~= 'WAIT_BANK_LEARN_CLICK' then
        -- Exclude common player chat / advertisement envelopes.
        if not has(s, ']:') and not has(s, '\240\229\234\235\224\236\224') and not has(s, '\227\238\226\238\240\232\242:') then
            local result = serverResult(s)
            if result then resultSignal = result end
        end
    end
end
-- РУЧНОЙ ВЫБОР: любой ответ меню спавна прекращает ожидание этого диалога.
function sampev.onSendDialogResponse(id, button, listitem, input)
    if spawnAttempt and spawnAttempt.id == id then
        local a = spawnAttempt
        if button == 1 and listitem == a.item then
            a.responseSeen = true
            debugLog(('spawn RPC observed id=%d button=%d item=%d input=%s'):format(id,button,listitem,tostring(input)))
        elseif not spawnAutoSending then
            -- Пользователь выбрал другую строку/закрыл меню: не навязываем старую строку.
            a.responseSeen, a.automatic, a.item, a.input = true, false, listitem, input or ''
        end
    elseif spawnMenu and spawnMenu.id == id then
        spawnAttempt = {id=id, item=listitem, input=input or '', sentAt=now(),
            automatic=false, responseSeen=true, fallbackSent=false}
        spawnSelected = true
    end
    if spawnMenu or spawnAttempt then readySince = nil end
end
-- СЕССИЯ: события подключения/отключения разрешают одну новую автоматическую попытку.
-- Ответ сервера после выбора: перенос персонажа И возврат управления.
-- Сам исходящий authSpawn / onSendSpawn не считаем подтверждением.
function sampev.onSetPlayerPos(position)
    if ext.cefMenu and ext.cefMenu.sentAt then ext.cefMenu.serverPosition=true end
end
function sampev.onSetPlayerPosFindZ(position) sampev.onSetPlayerPos(position) end
function sampev.onTogglePlayerControllable(controllable)
    if ext.cefMenu and ext.cefMenu.sentAt then ext.cefMenu.serverControl=controllable end
end
function sampev.onInitGame() sessionReset = true end
function sampev.onConnectionClosed() sessionReset = true end
function sampev.onConnectionLost() sessionReset = true end


-- CEF HOOK: Packet 220/subId 18. Не блокирует и не изменяет пакет.
function onSendPacket(id, bs, priority, reliability, orderingChannel)
    if tonumber(id) ~= CEF_PACKET_ID then return end
    local subId, payload, size = parseArizonaSend(bs)
    cefLog('SEND', subId, payload or printablePacketText(bs), size)
    if not payload then return end
    local chosen=payload:match('^authSpawn|(%d+)$')
    if chosen and ext.cefMenu and not ext.sending then
        ext.cefMenu.sentAt, ext.cefMenu.id, ext.cefMenu.tries=now(),chosen,2
    end
    if paymentRunning and currentState == 'WAIT_PHONE_CEF' and payload == PHONE_OPEN_EVENT then
        phoneCefConfirmed = true
        debugLog('phone CEF confirmed')
        return
    end
    if paymentRunning and learningBank and currentState == 'WAIT_BANK_LEARN_CLICK'
        and validBankCefPayload(payload) then
        bankLearnCandidate = payload
        debugLog('bank CEF candidate=' .. payload)
        state('WAITING_INFO_DIALOG', '\207\240\238\226\229\240\255\254 \228\232\224\235\238\227 \225\224\237\234\224...', 0, 10000)
        chat('CEF \234\224\237\228\232\228\224\242: ' .. payload .. '. \207\240\238\226\229\240\255\254, \247\242\238 \253\242\238 \193\224\237\234...')
    end
end
function onReceivePacket(id, bs)
    local ok,err=pcall(ext.receive,tonumber(id),bs)
    if not ok then debugLog('CEF receive: '..tostring(err)) end
    if tonumber(id) ~= CEF_PACKET_ID or not cfg.settings.cefDebug then return end
    local data, size = getBitStreamData(bs)
    local subId = nil
    if data and size > 0 then
        subId = tonumber(data[0]) == CEF_PACKET_ID and (size > 1 and tonumber(data[1]) or nil) or tonumber(data[0])
    end
    cefLog('RECV', subId, printablePacketText(bs), size)
end

-- АВТОМАТ ОПЛАТЫ: один шаг на кадр, без длинной цепочки wait().
-- Телефон -> вкладка -> банк -> строка налогов -> подтверждение -> результат.
-- Здесь находятся таймауты, остановка и однократные резервные клики/Enter.
local function tickPayment(t)
    if not paymentRunning then return end
    if not enabled[0] then finish('error', '\206\241\242\224\237\238\226\235\229\237\238: \241\234\240\232\239\242 \226\251\234\235\254\247\229\237') return end
    if not spawned() then finish('error', '\209\238\229\228\232\237\229\237\232\229 \239\238\242\229\240\255\237\238 \232\235\232 \232\227\240\238\234 \237\229 \231\224\241\239\224\226\237\229\237') return end
    if t < safetyHoldUntil then return end

    -- Чат/пауза/потеря фокуса больше не завершают оплату ошибкой.
    -- Процесс просто замораживает собственные таймауты и продолжает позже.
    if not inputReady() then
        if not inputPauseStart then inputPauseStart = t end
        return
    elseif inputPauseStart then
        local shift = t - inputPauseStart
        shiftPaymentTimers(shift)
        inputPauseStart = nil
        resumeAt = math.max(resumeAt, t + 300)
        return
    end
    if main_window_state[0] then
        if not menuPauseStart then menuPauseStart = t end
        if t - menuPauseStart < 10000 then return end
        main_window_state[0] = false
    end
    if menuPauseStart then
        local shift = t - menuPauseStart
        due, deadline, startedAt = due + shift, deadline + shift, startedAt + shift
        if pendingDialog then pendingDialog.at = math.max(pendingDialog.at, t + 300) end
        menuPauseStart = nil
        resumeAt = t + 300
        return
    end
    if t < resumeAt then return end
    if resultSignal then
        local r = resultSignal
        if paymentSent and r.kind ~= 'error' and t < due then return end
        finish(r.kind, r.text) return
    end
    if t - startedAt > 45000 then finish('error', '\207\240\229\226\251\248\229\237\238 \238\225\249\229\229 \226\240\229\236\255 \238\239\235\224\242\251') return end
    if ext.closeBanner(t) then return end
    if pendingDialog and t >= pendingDialog.at then
        local d = pendingDialog
        pendingDialog = nil
        debugLog(('response id=%d button=1 item=%d'):format(d.id, d.item))
        if d.kind == 'list' then
            state('WAITING_CONFIRM_DIALOG', '\206\230\232\228\224\254 \239\238\228\242\226\229\240\230\228\229\237\232\229 \238\239\235\224\242\251...', 0, 9000)
        else
            paymentSent = true
            state('CONFIRMING_PAYMENT', '\207\238\228\242\226\229\240\230\228\224\254 \238\239\235\224\242\243...', 1200, 9000)
        end
        sampSendDialogResponse(d.id, 1, d.item, d.input or '')
        return
    end
    if pendingDialog then return end
    if t >= deadline then
        if currentState == 'CONFIRMING_PAYMENT' then
            finish('warning', '\207\238\228\242\226\229\240\230\228\229\237\232\229 \238\242\239\240\224\226\235\229\237\238; \241\229\240\226\229\240 \237\229 \239\238\228\242\226\229\240\228\232\235 \240\229\231\243\235\252\242\224\242')
        elseif currentState == 'WAIT_BANK_LEARN_CLICK' then
            finish('error', '\205\229 \239\238\235\243\247\232\235 CEF \239\240\232\235\238\230\229\237\232\255 \193\224\237\234. \205\224\230\236\232\242\229 ' .. hotkeyName(cfg.settings.paymentHotkey) .. ' \232 \239\238\226\242\238\240\232\242\229.')
        elseif currentState == 'WAITING_INFO_DIALOG' and bankLearnCandidate then
            -- A failed manual calibration must not erase the working bank ID.
            finish('error', '\207\229\240\229\245\226\224\247\229\237\237\251\233 CEF \237\229 \238\242\234\240\251\235 \193\224\237\234; \238\225\243\247\229\237\232\229 \237\229 \241\238\245\240\224\237\229\237\238.')
        else
            finish('error', '\210\224\233\236\224\243\242: ' .. currentState)
        end
        return
    end
    if t < due then return end

    if currentState == 'CLEARING_BANNERS' then
        state('OPENING_PHONE', '\206\242\234\240\251\226\224\254 \242\229\235\229\244\238\237...', 250, 6000)
    elseif currentState == 'OPENING_PHONE' then
        phoneOpenedByScript = true
        phoneCefConfirmed = false
        state('WAIT_PHONE_CEF', '\206\230\232\228\224\254 CEF \242\229\235\229\244\238\237\224...', 0, 5000)
        sampSendChat('/phone')
    elseif currentState == 'WAIT_PHONE_CEF' then
        if not phoneCefConfirmed then return end
        phoneCefConfirmed = false
        if learningBank then
            state('WAIT_BANK_LEARN_CLICK', '\205\224\230\236\232\242\229 \239\240\232\235\238\230\229\237\232\229 \193\224\237\234 \238\228\232\237 \240\224\231...', 0, 20000)
            chat('\210\229\235\229\244\238\237 \238\242\234\240\251\242. \206\228\232\237 \240\224\231 \239\229\240\229\233\228\232\242\229 \237\224 \237\243\230\237\243\254 \226\234\235\224\228\234\243 \232 \237\224\230\236\232\242\229 \193\224\237\234 \226\240\243\247\237\243\254; \228\224\235\252\248\229 \241\234\240\232\239\242 \241\228\229\235\224\229\242 \226\241\184 \241\224\236.')
        else
            state('OPENING_BANK_CEF', '\206\242\234\240\251\226\224\254 \193\224\237\234 \247\229\240\229\231 CEF...', fastPayment and 80 or 200, 4000)
        end
    elseif currentState == 'OPENING_BANK_CEF' then
        local ok, err = sendArizonaCef(cfg.settings.bankCefPayload)
        if not ok then finish('error', 'CEF Bank: ' .. tostring(err)) return end
        state('WAITING_INFO_DIALOG', '\206\230\232\228\224\254 \228\232\224\235\238\227 \193\224\237\234\224...', 0, 10000)
    elseif currentState == 'WAITING_INFO_DIALOG' then
        -- Событие onShowDialog само переведёт процесс дальше.
    elseif currentState == 'WAITING_CONFIRM_DIALOG' then
        -- Ожидаем либо подтверждение «Оплатить», либо сообщение «налогов нет».
    elseif currentState == 'CONFIRMING_PAYMENT' then
        -- Ждём подтверждение сервера; serverResult() завершит процесс.
    end
end

-- КООРДИНАТНЫЙ резерв выбора спавна удалён: используются только стандартные SA-MP dialog API.

-- ГЛАВНЫЙ КОНТРОЛЬ: обрабатывает реконнект, ручной запуск и текущую процедуру.
-- Автооплата запускается после autoPayDelaySeconds секунд готовности, один раз за подключение.
-- Чат, пауза, диалог, меню или отсутствие спавна сбрасывают отсчёт готовности.
-- РЕЗЕРВ ПО ПРОСЬБЕ ПОЛЬЗОВАТЕЛЯ: один Enter через 150 секунд от спавна.
-- Сначала отпускаем кнопку даже при сворачивании/отключении, чтобы она не залипла.
local function releaseSpawnEnter()
    if spawnEnterReleaseAt then
        user32.AAT_keybd_event(13, 28, 2, 0)
        spawnEnterReleaseAt = nil
    end
end
local function tickSpawnEnter(t)
    if not autoSpawn[0] then return false end
    if not ext.cefMenu and not spawnMenu and not (sampIsDialogActive() and isSpawnMenu(sampGetDialogCaption(), sampGetCurrentDialogType())) then return false end
    if spawnEnterUsed or not firstSpawnAt or t-firstSpawnAt < 150000 then return false end
    if not enabled[0] or sessionPaid or paymentRunning or not spawned() then return false end
    if not inputReady() or main_window_state[0] or t < safetyHoldUntil then return false end
    if sampIsDialogActive() and not isSpawnMenu(sampGetDialogCaption(), sampGetCurrentDialogType()) then
        return false -- Нельзя подтвердить чужой стандартный диалог.
    end
    spawnEnterUsed = true -- Устанавливается ДО нажатия: только один раз за подключение.
    spawnEnterReleaseAt = t+80
    user32.AAT_keybd_event(13, 28, 0, 0)
    readySince = nil
    status, tone = '150 \241\229\234\243\237\228 \225\229\231 \238\239\235\224\242\251: \237\224\230\232\236\224\254 Enter \228\235\255 \236\229\237\254 \241\239\224\226\237\224', 'warning'
    chat(status)
    debugLog('spawn recovery: physical Enter down at 150 seconds or later')
    -- Не объявляем спавн/оплату успешными: результат обработают существующие события.
    return true
end

-- ПЕРЕНАЗНАЧЕНИЕ: ждёт одно нажатие; Escape отменяет, новая клавиша не запускает оплату.
local function tickHotkey()
    if captureHotkey then
        if not main_window_state[0] then captureHotkey = false return end
        if not inputReady() then return end
        if wasKeyPressed(27) then captureHotkey = false return end
        for _, key in ipairs(allowedKeys) do
            if wasKeyPressed(key) then
                cfg.settings.paymentHotkey = key
                captureHotkey = false
                saveConfig()
                return
            end
        end
        return
    end
    -- A letter typed in a point name or a numeric field must never trigger a payment.
    if not enabled[0] or (main_window_state[0] and (ext.editing or (ext.editUntil and now()<ext.editUntil))) then return end
    if inputReady() and wasKeyPressed(cfg.settings.paymentHotkey) then
        if paymentRunning then chat('\206\239\235\224\242\224 \243\230\229 \226\251\239\238\235\237\255\229\242\241\255')
        else manualRequested = 'fast' end
    end
end
local function tick()
    local t, isConnected = now(), connected()
    if enabled[0] and periodicAutoPay[0] and cfg.settings.periodicLastAttemptEpoch>os.time() then
        cfg.settings.periodicLastAttemptEpoch=os.time()
        saveConfig()
    end
    if spawnEnterReleaseAt then
        if t >= spawnEnterReleaseAt or not enabled[0] or not isConnected or not gameWindow() then
            releaseSpawnEnter()
        end
        return
    end
    if menuSaveRequested or ext.labelsDirty then
        ext.labelsDirty=false
        menuSaveRequested = false
        menuGeometryDirty = false
        saveConfig()
    end
    if sessionReset or (connectedBefore and not isConnected) then
        sessionReset = false
        ext.cefMenu, cefSpawnPoints, ext.bannerQueue = nil, {}, {}
        -- A disconnected phone cannot be closed by a toggle on the NEW connection.
        phoneOpenedByScript = false
        if paymentRunning then finish('error', '\209\238\229\228\232\237\229\237\232\229 \241 \241\229\240\226\229\240\238\236 \232\231\236\229\237\232\235\238\241\252') end
        sessionUsed, readySince = false, nil
        autoActivityGuardUntil, autoActivityGuardActive = 0, false
        spawnMenu, spawnSelected, spawnSettleUntil = nil, false, 0
        firstSpawnAt, sessionPaid = nil, false
        releaseSpawnEnter()
        spawnEnterUsed = false
        spawnAttempt, spawnWatchdogUsed, spawnAutoSending, autoCancelledByActivity = nil, false, false, false
        phoneCefConfirmed, learningBank, bankLearnCandidate = false, false, nil
        backgroundSince, inputPauseStart = nil, nil
        safetyHoldUntil = 0
    end
    connectedBefore = isConnected

    if cancelRequested then
        local reason = cancelRequested
        cancelRequested = nil
        if paymentRunning then finish('error', reason) end
    end

    if not firstSpawnAt and spawned() then
        firstSpawnAt = t
        if enabled[0] and autoPay[0] and not sessionUsed then
            autoActivityGuardUntil, autoActivityGuardActive = t + 10000, true
            debugLog('10-second post-spawn activity guard started')
        end
    end

    -- При свёрнутой/неактивной GTA вообще ничего не отправляем серверу.
    -- work-in-pause оставлен только для того, чтобы заметить возврат и корректно сдвинуть таймеры.
    if not gameWindow() then
        readySince = nil
        if not backgroundSince then
            backgroundSince = t
            debugLog('automation suspended: GTA window is not foreground')
        end
        return
    elseif backgroundSince then
        local away = math.max(0, t - backgroundSince)
        backgroundSince = nil
        shiftPaymentTimers(away)
        -- Возврат в игру остаётся безопасным, но больше не спамит игровой чат.
        setSafetyHold(300, 'focus restored')
        return
    end

    if t < safetyHoldUntil then
        readySince = nil
        return
    end

    -- Проверяем W/A/S/D и чат до ранних return выбора спавна.
    tickAutoActivityGuard(t)
    tickHotkey()

    if tickSpawnEnter(t) then return end
    if ext.tickCEFSpawn(t) or tickSpawn(t) then
        if manualRequested then
            manualRequested = false
            chat('\209\237\224\247\224\235\224 \231\224\226\229\240\248\232\242\229 \226\251\225\238\240 \241\239\224\226\237\224.')
        end
        return
    end

    if manualRequested then
        local request = manualRequested
        local fast = request == 'fast'
        local forceLearn = request == 'learn'
        manualRequested = false
        startTaxPayment(fast, 'manual', forceLearn)
    end

    tickPayment(t)

    if not spawned() then readySince = nil return end
    if not inputReady() or sampIsDialogActive() or main_window_state[0] then readySince = nil return end
    if not readySince then readySince = t end

    -- Автооплата при входе: одна попытка за подключение после окна активности.
    if enabled[0] and autoPay[0] and not sessionUsed and not paymentRunning and not autoActivityGuardActive
        and t - readySince >= cfg.settings.autoPayDelaySeconds * 1000 then
        sessionUsed = true
        startTaxPayment(false, 'auto')
        return
    end

    -- Периодическая автооплата 1-24 часа. Если срок наступил во время AFK/свёрнутой игры,
    -- попытка просто ждёт безопасного состояния и не запускается в фоне.
    if enabled[0] and periodicAutoPay[0] and not paymentRunning and not sampIsDialogActive()
        and not autoActivityGuardActive then
        if cfg.settings.periodicLastAttemptEpoch <= 0 then
            cfg.settings.periodicLastAttemptEpoch = os.time()
            saveConfig()
        end
        local interval = math.max(1, math.min(24, cfg.settings.periodicHours)) * 3600
        if os.time() - cfg.settings.periodicLastAttemptEpoch >= interval and t >= periodicRetryAt then
            if validBankCefPayload(cfg.settings.bankCefPayload) then
                if startTaxPayment(false, 'periodic') then
                    cfg.settings.periodicLastAttemptEpoch = os.time()
                    saveConfig()
                else
                    periodicRetryAt = t + 60000
                end
            else
                periodicRetryAt = t + 60000
                status, tone = '\207\229\240\232\238\228\232\247\229\241\234\224\255 \238\239\235\224\242\224 \230\228\184\242 \238\225\243\247\229\237\232\255 CEF \193\224\237\234\224', 'warning'
            end
        end
    end
end

-- Presentation only. Coordinates are in a 960 x 570 design space.
local taxUI = {tab=1, fade=0, anim={},
    closeBanners=new.bool(cfg.settings.closeBanners),
    query=new.char[256](), filter=''}
-- ImGui reads this array lazily when building the font atlas. Keep it alive.
taxUI.ranges=ffi.new('unsigned short[19]',{
    0x0020,0x00FF, 0x0192,0x0192, 0x0400,0x052F, 0x2000,0x206F,
    0x20A0,0x20BF, 0x2116,0x2116, 0x2122,0x2122, 0x2190,0x2199,
    0x2212,0x2212, 0
})
imgui.OnInitialize(function()
    local io=imgui.GetIO()
    io.IniFilename=nil
    local st=imgui.GetStyle()
    st.WindowPadding=imgui.ImVec2(12,9)
    st.WindowBorderSize=0
    st.WindowRounding=18
    st.FrameRounding=8
    st.PopupRounding=10
    st.ScrollbarSize=10
    st.ScrollbarRounding=6
    st.FramePadding=imgui.ImVec2(12,8)
    st.ItemSpacing=imgui.ImVec2(6,6)
    local C=imgui.Col
    for k,v in pairs({ScrollbarBg={.08,.09,.15},ScrollbarGrab={.32,.32,.48},ScrollbarGrabHovered={.46,.41,.76},ScrollbarGrabActive={.53,.43,.95},FrameBg={.10,.12,.20},FrameBgHovered={.16,.17,.29},FrameBgActive={.19,.18,.34},
        PopupBg={.09,.10,.17},Header={.24,.19,.54},HeaderHovered={.34,.26,.73},HeaderActive={.36,.26,.8},
        Button={.20,.18,.38},ButtonHovered={.31,.24,.62},ButtonActive={.4,.3,.8},Text={.95,.96,1}}) do
        st.Colors[C[k]]=imgui.ImVec4(v[1],v[2],v[3],1)
    end
    local path=(os.getenv('WINDIR') or 'C:\\Windows')..'\\Fonts\\'
    local sw,sh=getScreenResolution()
    local baseScale=math.min(1.15,(sw-20)/960,(sh-20)/570)
    taxUI.fontScale=baseScale
    taxUI.font={}
    local semi=doesFileExist(path..'seguisb.ttf') and 'seguisb.ttf' or 'segoeui.ttf'
    for _,size in ipairs({17,19,20,21,25,31,34}) do
        local file=path..(size<=20 and semi or 'segoeuib.ttf')
        if doesFileExist(file) then
            taxUI.font[size]=io.Fonts:AddFontFromFileTTF(file,math.floor(size*baseScale+.5),nil,taxUI.ranges)
        end
    end
end)

taxUI.resetTimer=function(v)
            cfg.settings.periodicAutoPay=v
            if v then cfg.settings.periodicLastAttemptEpoch,periodicRetryAt=os.time(),0 end
        end
function taxUI.paint()
    local U,I,V=taxUI,imgui,imgui.ImVec2
    ext.editing=false
    local s,origin,dl=U.scale,I.GetWindowPos(),I.GetWindowDrawList()
    local white,sub,edge,mint,violet='f5f5ff','a9b1ce','30354e','53e9bc','b6a2ff'
    local alpha=U.fade
    local function pos(x,y) return V(origin.x+x*s,origin.y+y*s) end
    local function col(hex,a)
        local n=tonumber(hex,16)
        return I.ColorConvertFloat4ToU32(I.ImVec4(math.floor(n/65536)/255, math.floor(n/256)%256/255,n%256/255,alpha*(a or 1)))
    end
    local function box(x,y,w,h,r,c,a,border)
        dl:AddRectFilled(pos(x,y),pos(x+w,y+h),col(c,a),r*s)
        if border then dl:AddRect(pos(x+.5,y+.5),pos(x+w-.5,y+h-.5),col(border),r*s,15,s) end
    end
    local function line(x,y,u,v,c,a,t) dl:AddLine(pos(x,y),pos(u,v),col(c,a),(t or 1)*s) end
    local function dot(x,y,r,c,a) dl:AddCircleFilled(pos(x,y),r*s,col(c,a),32) end
    local function ring(x,y,r,c,t) dl:AddCircle(pos(x,y),r*s,col(c),32,(t or 1.7)*s) end
    local function txt(x,y,str,size,c,width,align)
        if size==16 or size==18 then size=size+1;y=y-.5 end
        local font=U.font[size] or I.GetFont()
        local h=math.floor(size*s+.5)
        local function measure(v) return font:CalcTextSizeA(h,10000,0,v).x/s end
        local w=measure(str)
        if width and w>width then
            local original=str
            repeat str=str:gsub('[%z\1-\127\194-\244][\128-\191]*$','') until #str==0 or measure(str..'...')<=width
            str=str..'...'; w=measure(str)
            if I.IsMouseHoveringRect(pos(x,y),pos(x+width,y+size)) then I.SetTooltip('%s',original) end
        end
        if align=='center' then x=x+(width-w)/2 elseif align=='right' then x=x+width-w end
        dl:AddTextFontPtr(font,h,pos(x,y),col(c or white),str)
    end
    local dt=math.min(.06,I.GetIO().DeltaTime)
    local function smooth(old,target,rate)
        local v=target+((old or target)-target)*math.exp(-rate*dt)
        if math.abs(v-target)<.002 then return target end
        return v
    end
    local function ease(id,target,rate)
        U.anim[id]=smooth(U.anim[id],target,rate or 16)
        return U.anim[id]
    end
    local function mix(a,b,v)
        if v==0 then return a end
        if v==1 then return b end
        local function channel(i)
            return math.floor(tonumber(a:sub(i,i+1),16)*(1-v)+tonumber(b:sub(i,i+1),16)*v+.5)
        end
        return ('%02x%02x%02x'):format(channel(1),channel(3),channel(5))
    end
    local function hit(id,x,y,w,h)
        I.SetCursorPos(V(x*s,y*s))
        local clicked=I.InvisibleButton('##aat'..id,V(w*s,h*s))
        local hover=I.IsItemHovered()
        if hover then I.SetMouseCursor(I.MouseCursor.Hand) end
        local down=I.IsItemActive()
        local h=ease('h'..id,hover and 1 or 0,hover and 22 or 14)
        local p=ease('p'..id,(clicked or down) and 1 or 0,down and 32 or 15)
        return clicked,h+.65*p
    end
    local function icon(kind,x,y,c)
        local function l(a,b,d,e) line(x+a,y+b,x+d,y+e,c,1,1.85) end
        local function rect(a,b,w,h,r) dl:AddRect(pos(x+a,y+b),pos(x+a+w,y+b+h),col(c),r*s,15,1.7*s) end
        if kind==1 then for _,a in ipairs({-9,2}) do for _,b in ipairs({-9,2}) do rect(a,b,7,7,2) end end
        elseif kind==2 then ring(x,y,9,c);l(0,-5,0,0);l(0,0,4,2)
        elseif kind==3 then
            -- One closed outline, mirrored about the same pixel centre as the inner dot.
            local cx,cy=math.floor(origin.x+x*s+.5)+.5,math.floor(origin.y+(y-3)*s+.5)+.5
            if not U.pin or U.pin.x~=cx or U.pin.y~=cy or U.pin.scale~=s then
                local pts=ffi.new('ImVec2[?]',40)
                for i=0,20 do
                    local a=math.pi*i/20
                    pts[i]=V(cx-7.5*s*math.cos(a),cy-7.5*s*math.sin(a))
                end
                for i=1,10 do
                    local t=i/10
                    local dx=7.5*(1-t*t)
                    local dy=13*t
                    pts[20+i]=V(cx+dx*s,cy+dy*s)
                    if i<10 then pts[40-i]=V(cx-dx*s,cy+dy*s) end
                end
                U.pin={x=cx,y=cy,scale=s,points=pts}
            end
            dl:AddPolyline(U.pin.points,40,col(c),true,1.85*s)
            dl:AddCircleFilled(V(cx,cy),2.5*s,col(c),24)
        elseif kind==4 then l(-10,0,-5,0);l(-5,0,-2,-8);l(-2,-8,2,8);l(2,8,5,0);l(5,0,10,0)
        elseif kind==5 then rect(-10,-7,20,15,3);rect(1,-2,10,6,2);dot(x+4,y+1,1,c);l(-9,-7,5,-11);l(5,-11,6,-7)
        elseif kind==6 then l(-6,-6,6,6);l(-6,6,6,-6)
        elseif kind==7 then l(-3,-5,2,0);l(2,0,-3,5)
        elseif kind==8 then l(-7,0,-2,5);l(-2,5,7,-5)
        else rect(-8,-10,16,20,3);l(-4,-4,4,-4);l(-4,0,4,0);l(-4,4,1,4) end
    end
    local function panel(y,h) box(244,y,690,h,14,'161a2b',1,edge) end
    local function button(id,x,y,w,h,label,primary,locked)
        if locked then
            box(x,y,w,h,10,'26283e',1,'3c3e57')
            txt(x+6,y+(h-19)/2,label,19,'a2a5bf',w-12,'center')
            return false
        end
        local click,t=hit(id,x,y,w,h)
        if primary then
            for j=1,4 do box(x-j,y-j,w+2*j,h+2*j,10+j,'7750ff',.035+t*.025) end
        end
        box(x,y,w,h,10,primary and '6842ee' or '23283e',1,primary and '977aff' or '404763')
        box(x+1,y+1,w-2,h-2,9,'c0acff',t*.15)
        local pad=id=='master' and enabled[0] and 20 or 0
        if pad>0 then
            box(x+26,y+12,3,12,1,white)
            box(x+32,y+12,3,12,1,white)
        end
        txt(x+6+pad,y+(h-19)/2,label,19,white,w-12-pad,'center')
        return click
    end
    local function toggle(id,y,label,hint,ref,change)
        local click,t=hit(id,254,y,670,64)
        if click then
            ref[0]=not ref[0]
            if change then change(ref[0]) end
            saveConfig()
        end
        box(254,y,670,64,10,'aca0ff',t*.065)
        txt(268,y+9,label,19,white,575)
        txt(268,y+34,hint,16,sub,575)
        local a=ease(id,ref[0] and 1 or 0)
        box(866,y+20,44,24,12,'414863')
        box(866,y+20,44,24,12,'7955ff',a)
        dot(878+20*a,y+32,9,white)
    end
    local function step(id,y,label,ref,lo,hi,change)
        txt(268,y+9,label,18,sub,452)
        I.SetCursorPos(V(740*s,y*s)); I.SetNextItemWidth(170*s)
        local changed=I.InputInt('##'..id,ref,1,5)
        ext.editing=ext.editing or I.IsItemActive()
        if changed then
            ref[0]=math.max(lo,math.min(hi,ref[0])); change(ref[0]);saveConfig()
        end
    end
    local function timer()
        if not periodicAutoPay[0] then return 'Не задана' end
        local sec=math.max(0,math.floor(periodicRemainingSeconds()))
        if sec==0 then return 'Срок наступил' end
        return ('%02d:%02d:%02d'):format(math.floor(sec/3600),math.floor(sec/60)%60,sec%60)
    end
    box(0,0,960,570,18,'0d101d',.995)
    box(1,1,215,568,17,'131628')
    box(190,1,26,568,0,'131628')
    line(216,1,216,569,edge)
    dl:AddRect(pos(.5,.5),pos(959.5,569.5),col('373c58'),18*s,15,s)
    box(20,23,44,44,13,'7049f5',1,'ae93ff')
    icon(5,42,46,white)
    txt(76,30,'Auto Taxes',25)
    line(20,89,196,89,edge)
    local names={'Обзор','Автооплата','Спавн'}
    for k,title in ipairs(names) do
        local y=111+55*(k-1)
        local clicked,t=hit('nav'..k,14,y,188,46)
        if clicked and U.tab~=k then U.tab=k; U.pageStart=now();captureHotkey=false end
        local a=ease('nav'..k,U.tab==k and 1 or 0)
        box(14,y,188,46,11,'aca0ff',t*.09)
        box(14,y,188,46,11,'5733ce',a)
        dl:AddRect(pos(14,y),pos(202,y+46),col('977aff',a),11*s,15,s)
        icon(k,39,y+23,mix('bec4e0',white,a))
        txt(62,y+13,title,20,mix('c3c9df',white,a))
    end
    -- A shared contour motif instead of per-page image assets.
    if not U.wave or U.wave.x~=origin.x or U.wave.y~=origin.y or U.wave.s~=s then
        U.wave={x=origin.x,y=origin.y,s=s}
    end
    local function wave(key,x,step,n,fn,a)
        local points=U.wave[key]
        if not points then
            points=ffi.new('ImVec2[?]',n)
            for i=0,n-1 do
                local xx=x+i*step
                points[i]=pos(xx,fn(xx))
            end
            U.wave[key]=points
        end
        dl:AddPolyline(points,n,col('946aff',a),false,1.1*s)
    end
    for j=0,19 do
        wave(j,2,6,36,function(x) return 436+math.sin(x/43+j*.067)*26+j*2.8 end,.12+.2*math.sin(j/19*3.14))
    end
    line(20,509,196,509,edge)
    txt(20,517,'ModioZodio',16,white)
    txt(20,537,'v1.1',16,sub)
    box(132,519,64,34,9,'262942',1,'434966')
    -- Align the visible ink of /tax, including the slash, rather than the font's line box.
    local font=U.font[20]
    if font then
        if not U.taxInk then
            local pen,x1,x2,y1,y2=0,1e4,-1e4,1e4,-1e4
            for code in ('/tax'):gmatch('.') do
                local g=font:FindGlyph(code:byte())
                x1,x2=math.min(x1,pen+g.X0),math.max(x2,pen+g.X1)
                y1,y2=math.min(y1,g.Y0),math.max(y2,g.Y1)
                pen=pen+g.AdvanceX
            end
            U.taxInk={x=(x1+x2)*.5,y=(y1+y2)*.5}
        end
        local center=pos(164,536)
        local h=math.floor(20*s+.5)
        local ratio=h/font.FontSize
        local x=math.floor(center.x-U.taxInk.x*ratio+.5)
        local y=math.floor(center.y-U.taxInk.y*ratio+.5)
        dl:AddTextFontPtr(font,h,V(x,y),col('e0d8ff'),'/tax')
    else txt(132,526,'/tax',20,'e0d8ff',64,'center') end
    txt(244,25,names[U.tab],34)
    local active=enabled[0]
    if button('master',751,25,132,36,active and 'Пауза' or 'Возобновить',not active) then
        captureHotkey=false
        enabled[0]=not active
        active=enabled[0]
        if not active then
            manualRequested=false
            cancelRequested=u8:decode('Оплата остановлена')
        end
        saveConfig()
    end
    local close,t=hit('close',898,25,36,36)
    box(898,25,36,36,10,'262a40',.85)
    box(898,25,36,36,10,'ec5879',t*.45)
    icon(6,916,43,white)
    if close then main_window_state[0]=false;captureHotkey=false;menuSaveRequested=true end
    alpha=alpha*(.68+.32*math.min(1,(now()-(U.pageStart or -500))/160))
    local resuming=now()<safetyHoldUntil
    local locked=not active or paymentRunning or resuming or captureHotkey or manualRequested
    local warning=not active and 'Оплата и выбор спавна на паузе'
        or paymentRunning and uiText(status)
        or tone=='error' and uiText(status)
    if U.tab~=1 and warning then
        txt(484,34,warning,16,'ffcb90',253,'right')
    end
    if U.tab==1 then
        box(244,82,690,164,16,'201b43',1,'514283')
        for j=1,36 do
            local function curve(x) return 163+math.sin(x/66+j*.043)*39+1.8*(j-18) end
            for k=0,6 do wave(30+j*7+k,540+56*k,8,8,curve,.05+.055*k) end
        end
        -- Stacked coins with milled edges.
        local function coins(x,y,r,count,base,face,rim)
            for i=1,count do
                local cy=y-i*10
                box(x-r,cy,2*r,13,6,base,1,rim)
                for dx=-r+7,r-6,6 do line(x+dx,cy+5,x+dx,cy+10,rim,.42) end
            end
            local cy=y-count*10+2
            for i=0,16 do
                local a=i/8-1
                local w=math.sqrt(1-a*a)*(r-1)
                line(x-w,cy+i-8,x+w,cy+i-8,face,1,1.6)
            end
            line(x-r*.52,cy,x+r*.52,cy,rim,.9,2)
        end
        coins(817,191,39,7,'623cd5','9873ff','cbbaff')
        coins(764,203,34,4,'4733ac','8962fb','b5a1ff')
        coins(859,212,30,2,'ad6026','ffbd59','ffe0a2')
        for _,pt in ipairs({{735,137,4},{882,121,5},{899,171,3},{777,109,2}}) do
            local x,y,r=unpack(pt)
            line(x-r,y,x+r,y,'ffe5af',.92,1.6)
            line(x,y-r,x,y+r,'ffe5af',.92,1.6)
        end
        txt(270,102,'Налоги на имущество',31)
        local detail=captureHotkey and 'Нажмите новую клавишу или Esc для отмены'
            or warning or 'Оплата через банк в телефоне'
        txt(271,142,detail,18,warning and 'ffd094' or 'cbc6eb',412)
        if button('pay',270,181,199,44,paymentRunning and 'Оплата...' or 'Оплатить сейчас',true,locked) then
            manualRequested='manual'
        end
        local key=captureHotkey and 'Отменить' or 'Клавиша: '..hotkeyName(cfg.settings.paymentHotkey)
        if button('key',481,181,183,44,key,false,paymentRunning or resuming) then captureHotkey=not captureHotkey end
        if not resuming and not paymentRunning and I.IsItemHovered() then
            I.SetTooltip(captureHotkey and 'Отменить назначение' or 'Изменить клавишу оплаты')
        end
        local function metric(x,k,label,value,hint,c)
            box(x,262,337,118,14,'171b2e',1,edge)
            box(x+19,278,30,30,9,k==2 and '16314a' or '312954')
            icon(k,x+34,293,c)
            txt(x+60,284,label,18,sub)
            txt(x+20,312,value,25,white,298)
            txt(x+20,346,hint,16,c,298)
        end
        local last=cfg.history.lastPayment
        local result=cfg.history.lastResult
        local day,month,year,hm=last:match('^(%d%d)%.(%d%d)%.(%d%d%d%d) (%d%d:%d%d)')
        local stamp=day and (day..'.'..month..'.'..year..'    '..hm) or uiText(last)
        metric(244,9,'Последняя оплата',last=='-' and 'Платежей ещё нет' or stamp,
            result=='-' and 'Здесь появится результат проверки' or uiText(result),violet)
        local timerHint=not active and 'Нажмите «Возобновить» для продолжения'
            or not periodicAutoPay[0] and 'Включите оплату по таймеру ниже'
            or periodicRemainingSeconds()==0 and 'После закрытия меню'
            or 'До проверки по таймеру'
        metric(597,2,'Следующая проверка',active and timer() or 'На паузе',timerHint,'80cfff')
        panel(396,148)
        toggle('login',403,'Оплачивать после входа','Через '..autoPayDelay[0]..' сек. после спавна',autoPay)
        line(268,470,910,470,edge)
        toggle('schedule',477,'Оплачивать по таймеру','Интервал: '..periodicHours[0]..' ч',periodicAutoPay,U.resetTimer)
    elseif U.tab==2 then
        panel(82,160)
        toggle('login',99,'Оплачивать после входа','Отсчёт начинается после выбора места спавна',autoPay)
        line(268,171,910,171,edge)
        step('wait',189,'Задержка после входа, от 5 до 300 сек.',autoPayDelay,5,300,function(v) cfg.settings.autoPayDelaySeconds,readySince=v,nil end)
        panel(258,160)
        toggle('schedule',275,'Оплачивать по таймеру',not periodicAutoPay[0] and 'Включите, чтобы проверять налоги через равные интервалы' or not active and 'Оплата приостановлена' or 'Следующая проверка: '..timer(),periodicAutoPay,U.resetTimer)
        line(268,347,910,347,edge)
        step('hours',365,'Интервал, от 1 до 24 ч',periodicHours,1,24,function(v)
            cfg.settings.periodicHours,cfg.settings.periodicLastAttemptEpoch,periodicRetryAt=v,os.time(),0
        end)
        panel(434,110)
        toggle('banners',457,'Закрывать баннеры перед оплатой','Награды, календарь и уведомления безопасности',U.closeBanners,function(v) cfg.settings.closeBanners=v end)
    elseif U.tab==3 then
        local current=cfg.settings.spawnName~='' and cfg.settings.spawnName or spawnOptions[cfg.settings.spawnChoice+1]
        local selected=normalize(current)
        panel(82,94)
        toggle('spawn',97,'Автовыбор места спавна','Выбрано: '..uiText(current),autoSpawn)
        panel(192,352)
        txt(268,214,'Места спавна',21,white)
        I.SetCursorPos(V(533*s,207*s))
        I.SetNextItemWidth(335*s)
        local changed=I.InputTextWithHint('##findSpawn','Найти место',U.query,256)
        ext.editing=I.IsItemActive()
        if changed then U.filter=normalize(ffi.string(U.query)) end
        if U.filter~='' then
            local clear,hover=hit('clear',875,207,35,35)
            box(875,207,35,35,8,'363955',.55+hover*.4)
            icon(6,892,225,sub)
            if clear then ffi.fill(U.query,256);U.filter='' end
        end
        if U.rows~=ext.labels or U.lastQuery~=U.filter then
            U.rows,U.lastQuery,U.filtered=ext.labels,U.filter,{}
            for _,point in ipairs(U.rows) do
                point.hover,point.press=0,0
                point.active=point.key==selected and 1 or 0
                if point.key:find(U.filter,1,true) then U.filtered[#U.filtered+1]=point end
            end
            U.scrollReset=true
        end
        txt(431,216,U.filter=='' and tostring(#U.rows) or (#U.filtered..' / '..#U.rows),16,sub,85,'right')
        line(268,254,910,254,edge)
        I.SetCursorPos(V(258*s,261*s))
        local visible=I.BeginChild('##spawnList',V(662*s,270*s),false)
        if visible then
            if U.scrollReset then I.SetScrollY(0);U.scrollReset=false end
            local outer,base=dl,origin
            dl,origin=I.GetWindowDrawList(),I.GetWindowPos()
            if #U.filtered==0 then txt(12,125,'Нет совпадений. Измените запрос.',18,sub,622,'center') end
            for n,point in ipairs(U.filtered) do
                I.SetCursorPos(V(0,(n-1)*45*s))
                local y=(I.GetCursorScreenPos().y-origin.y)/s
                local click=I.InvisibleButton('##spawnRow'..n,V(644*s,42*s))
                local visibleRow=I.IsItemVisible()
                local hover=visibleRow and I.IsItemHovered()
                if hover then I.SetMouseCursor(I.MouseCursor.Hand) end
                if click and selected~=point.key then
                    cfg.settings.spawnName=point.name
                    selected=point.key
                    saveConfig()
                end
                local down=click or I.IsItemActive()
                point.hover=smooth(point.hover or 0,hover and 1 or 0,hover and 20 or 14)
                point.press=smooth(point.press or 0,down and 1 or 0,down and 36 or 14)
                point.active=smooth(point.active,selected==point.key and 1 or 0,15)
                if visibleRow then
                    local a,h,p=point.active,point.hover,point.press
                    local light=math.min(1,a+.34*h+.22*p)
                    box(0,y,644,42,9,'694bda',a*.34)
                    box(0,y,644,42,9,'b4a8ff',h*.095+p*.105)
                    dl:AddRect(pos(.5,y+.5),pos(643.5,y+41.5),col('967bff',light*.82),9*s,15,s)
                    ring(22,y+21,7.5,mix('808aa9',violet,light),1.6)
                    if a>0 then dot(22,y+21,4*a,violet,a) end
                    txt(44,y+11,point.label,20,mix('d5d9ec',white,math.min(1,a+h*.8)),544)
                    if a>0 then
                        local baseAlpha=alpha
                        alpha=alpha*a
                        icon(8,620+4*(1-a),y+21,mint)
                        alpha=baseAlpha
                    end
                end
            end
            dl,origin=outer,base
        end
        I.EndChild()
    end

end

imgui.OnFrame(function() return main_window_state[0] or taxUI.fade>0 end,function()
    local I,U=imgui,taxUI
    local show=main_window_state[0]
    local dt=math.min(.05,I.GetIO().DeltaTime)
    U.fade=math.max(0,math.min(1,U.fade+(show and 1 or -1)*dt/.20))
    local sw,sh=getScreenResolution()
    U.scale=math.min(1.15,(sw-20)/960,(sh-20)/570)
    local s=U.scale
    local w,h=960*s,570*s
    if menuNeedsLayout or sw~=lastMenuScreenW or sh~=lastMenuScreenH then
        local nx,ny=cfg.settings.menuPosXNorm,cfg.settings.menuPosYNorm
        U.x,U.y=(nx>=0 and nx or .5)*sw-w/2,(ny>=0 and ny or .5)*sh-h/2
        lastMenuScreenW,lastMenuScreenH,menuNeedsLayout=sw,sh,false
    end
    if U.drag and I.IsMouseDown(0) and show then
        local m=I.GetMousePos()
        U.x,U.y=m.x-U.drag.x,m.y-U.drag.y
    else U.drag=nil end
    U.x,U.y=math.max(0,math.min(sw-w,U.x)),math.max(0,math.min(sh-h,U.y))
    cfg.settings.menuPosXNorm,cfg.settings.menuPosYNorm=(U.x+w/2)/sw,(U.y+h/2)/sh
    I.SetNextWindowPos(I.ImVec2(U.x,U.y),I.Cond.Always)
    I.SetNextWindowSize(I.ImVec2(w,h),I.Cond.Always)
    local flags=I.WindowFlags
    I.PushStyleVarFloat(I.StyleVar.Alpha,U.fade)
    I.PushStyleVarVec2(I.StyleVar.WindowPadding,I.ImVec2(0,0))
    local visible=I.Begin('###ArizonaAutoTaxes',nil,flags.NoDecoration+flags.NoBackground+flags.NoMove+flags.NoSavedSettings+(show and 0 or flags.NoInputs))
    I.PopStyleVar()
    if visible then
        I.SetWindowFontScale(s/U.fontScale)
        I.GetStyle().FramePadding=I.ImVec2(12*s,8*s)
        I.PushFont(U.font[19] or I.GetFont())
        I.SetCursorPos(I.ImVec2(4*s,4*s))
        I.InvisibleButton('##drag',I.ImVec2(730*s,74*s))
        if I.IsItemActive() and not U.drag then
            local m=I.GetMousePos()
            U.drag={x=m.x-U.x,y=m.y-U.y}
        end
        U.paint()
        if ext.editing then ext.editUntil=now()+100 end
        I.PopFont()
    end
    I.End()
    I.PopStyleVar()
end)



function main()
    if not isSampLoaded() or not isSampfuncsLoaded() then
        print('[AutoTaxes] SA-MP and SAMPFUNCS are required.') return
    end
    while not isSampAvailable() do wait(200) end
    saveConfig()
    sampRegisterChatCommand('tax', function()
        if main_window_state[0] then
            main_window_state[0] = false
            captureHotkey = false
            menuSaveRequested = true
        else
            menuNeedsLayout = true
            main_window_state[0] = true
        end
    end)
    sampRegisterChatCommand('ceflearn', function()
        if paymentRunning then chat('\206\239\235\224\242\224 \243\230\229 \226\251\239\238\235\237\255\229\242\241\255') return end
        manualRequested = 'learn'
    end)
    sampRegisterChatCommand('cefclearbank', function()
        if paymentRunning then return end
        cfg.settings.bankCefPayload='launchedApp|24'
        saveConfig()
        chat(u8:decode('Настройки банка восстановлены.'))
    end)
    chat('\209\234\240\232\239\242 \231\224\227\240\243\230\229\237. \204\229\237\254: /tax')
    while true do
        wait(0)
        local ok, err = xpcall(tick, debug.traceback)
        if not ok then
            pcall(releaseSpawnEnter)
            print('[AutoTaxes] ' .. tostring(err))
            finish('error', '\194\237\243\242\240\229\237\237\255\255 \238\248\232\225\234\224; \239\238\228\240\238\225\237\238\241\242\232 \226 moonloader.log')
            manualRequested = false
            -- Prevent a broken native API from being retried every frame.
            enabled[0] = false
            saveConfig()
            while not enabled[0] do wait(100) end
        end
    end
end
-- ВЫГРУЗКА: освобождает ввод и при возможности закрывает открытый скриптом телефон.
function onScriptTerminate(script, quitGame)
    if script == thisScript() then
        pcall(releaseSpawnEnter)
        pcall(saveConfig)
        if not quitGame then pcall(closePhone) end
    end
end
