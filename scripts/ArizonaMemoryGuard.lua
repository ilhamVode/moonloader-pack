script_name('ArizonaMemoryGuard')
script_author('ModioZodio')
script_version('1.2.0')
script_description('Pressure-triggered resource cleanup with memory diagnostics')
script_properties('work-in-pause')

-- This is a mitigation, not a repair of leaks or of a hung graphics driver.
-- Addresses below are for the inspected GTA_SA.exe only. No code is patched.
local ffi = require 'ffi'
local bit = require 'bit'
local memory = require 'memory'
local MiB = 1024 * 1024
local CSV_HEADER = 'time,tick_ms,event,stream_mb,private_mb,working_set_mb,free_va_mb,largest_free_mb,committed_mb,reserved_mb,foreground,device_lost,x,y,z,details,sample_age_ms,scan_ms,account\n'
local cfg = {
    stream_mb = 400,
    private_mb = 3000,
    free_va_mb = 512,
    largest_free_mb = 64,
    sample_ms = 10000,
    cooldown_ms = 60000,
    ineffective_backoff_ms = 180000,
    quiet_retry_ms = 600000,
    resume_delay_ms = 10000,
    minimum_frames = 60,
    background_delay_ms = 5000,
    background_txd_goal_mb = 64
}

ffi.cdef[[
typedef struct {
    unsigned long BaseAddress, AllocationBase, AllocationProtect;
    unsigned long RegionSize, State, Protect, Type;
} AMG_MEMORY_BASIC_INFORMATION32;
typedef struct {
    unsigned long cb, PageFaultCount;
    unsigned long PeakWorkingSetSize, WorkingSetSize;
    unsigned long QuotaPeakPagedPoolUsage, QuotaPagedPoolUsage;
    unsigned long QuotaPeakNonPagedPoolUsage, QuotaNonPagedPoolUsage;
    unsigned long PagefileUsage, PeakPagefileUsage, PrivateUsage;
} AMG_PROCESS_MEMORY_COUNTERS_EX32;
unsigned long __stdcall GetTickCount(void);
unsigned long __stdcall GetCurrentProcessId(void);
unsigned long __stdcall GetCurrentThreadId(void);
void* __stdcall GetCurrentProcess(void);
void* __stdcall GetModuleHandleA(const char* name);
int __stdcall IsWow64Process(void* process, int* result);
unsigned long __stdcall VirtualQuery(const void* address, void* info, unsigned long size);
int __stdcall GetProcessMemoryInfo(void* process, void* info, unsigned long size);
]]

local kernel = ffi.load('kernel32')
local psapi = ffi.load('psapi')
local state = {
    enabled = true, foreground = false, lost = false, frames = 0,
    render_thread = nil, ready_since = 0, last_sample = nil,
    last_clean = nil, cooldown = cfg.cooldown_ms, pending = false,
    last_warning = nil, sample = nil, log_path = nil, va_limit = 0, last_block = nil,
    last_present = nil, events = {}, dropped_events = 0, log_error = false, main_thread = nil,
    account = nil, session = nil, log_directory = nil, log_part = 1,
    last_account_check = nil, account_error = false
}
-- Reuse these buffers; a memory-pressure monitor should avoid needless allocations.
local counters = ffi.new('AMG_PROCESS_MEMORY_COUNTERS_EX32[1]')
local region = ffi.new('AMG_MEMORY_BASIC_INFORMATION32[1]')
local access_region = ffi.new('AMG_MEMORY_BASIC_INFORMATION32[1]')
local function now() return tonumber(kernel.GetTickCount()) end
local function elapsed(a, b) return (a - b) % 4294967296 end
local function mb(n) return n / MiB end
local function chat(s)
    if isSampAvailable() then sampAddChatMessage('[MemGuard] '..s, 0x80D8FF)
    else print('[MemGuard] '..s) end
end

local function log(event, sample, details, event_tick, context)
    if not state.log_path then return end
    local f = io.open(state.log_path, 'a')
    if not f then
        if not state.log_error then print('[MemGuard] Cannot append to diagnostic log.'); state.log_error = true end
        return
    end
    sample = sample or {}
    local function v(key)
        return sample[key] and string.format('%.2f', mb(sample[key])) or ''
    end
    local x, y, z = '', '', ''
    if isSampAvailable() and sampIsLocalPlayerSpawned() and doesCharExist(PLAYER_PED) then
        local px, py, pz = getCharCoordinates(PLAYER_PED)
        x, y, z = string.format('%.1f', px), string.format('%.1f', py), string.format('%.1f', pz)
    end
    details = tostring(details or ''):gsub('[\r\n,]', ' ')
    local tick = event_tick or now()
    local age = sample.sampled_at and elapsed(tick, sample.sampled_at) or nil
    age = age and age < 2147483648 and tostring(age) or ''
    local foreground, lost = state.foreground, state.lost
    if context then foreground, lost = context.foreground, context.lost end
    local ok, written = pcall(f.write, f, table.concat({os.date('%Y-%m-%d %H:%M:%S'), tostring(tick), event,
        v('stream'), v('private'), v('working_set'), v('free_va'), v('largest_free'),
        v('committed'), v('reserved'), tostring(foreground), tostring(lost),
        x, y, z, details, age, tostring(sample.scan_ms or ''),
        state.account and state.account:gsub('[^A-Za-z0-9_%-]', '_'):sub(1, 32) or 'pending'}, ','), '\n')
    pcall(f.close, f) -- Flush each event; a logging failure must not kill cleanup.
    if (not ok or not written) and not state.log_error then
        print('[MemGuard] Diagnostic log write failed.'); state.log_error = true
    end
end

local function player_account()
    if not isSampAvailable() or not sampIsLocalPlayerSpawned() or not doesCharExist(PLAYER_PED) then return end
    local ok, nickname = pcall(function()
        local found, id = sampGetPlayerIdByCharHandle(PLAYER_PED)
        if not found then return end
        return sampGetPlayerNickname(id)
    end)
    if ok and type(nickname) == 'string' and #nickname > 0 then return nickname:sub(1, 64) end
end

local function log_filename(account, part)
    local safe = account and account:gsub('[^A-Za-z0-9_%-]', '_'):sub(1, 32) or 'awaiting_account'
    return state.log_directory..'\\ArizonaMemoryGuard_'..safe..'_'..state.session..'_part'..part..'.csv'
end

local function initialize_log(path)
    local f = io.open(path, 'w')
    if not f then return false end
    local ok, written = pcall(f.write, f, CSV_HEADER)
    pcall(f.close, f)
    return ok and written ~= nil
end

local function update_account()
    local account = player_account()
    if not account or account == state.account then return end
    local first_account = state.account == nil
    local part = first_account and state.log_part or state.log_part + 1
    local path = log_filename(account, part)
    local ok
    if first_account then
        -- Every event write closes its handle. This rename preserves pre-login rows.
        local called, renamed = pcall(os.rename, state.log_path, path)
        ok = called and renamed ~= nil
    else
        -- A different account in this PID gets a new file; keep the old account's log.
        ok = initialize_log(path)
    end
    if not ok then
        if not state.account_error then
            log('account-log-change-failed', state.sample, account)
            state.account_error = true
        end
        return
    end
    state.log_path, state.account, state.log_part, state.account_error = path, account, part, false
    log(first_account and 'account-identified' or 'account-changed', state.sample, account)
end

-- Lost/reset handlers may run inside Direct3D. Do no file I/O or game queries there.
local function queue_event(event)
    if #state.events < 32 then
        state.events[#state.events + 1] = {name = event, tick = now(), sample = state.sample,
            foreground = state.foreground, lost = state.lost}
    else state.dropped_events = state.dropped_events + 1 end
end
local function flush_events()
    if #state.events == 0 and state.dropped_events == 0 then return end
    for _, event in ipairs(state.events) do log(event.name, event.sample, nil, event.tick, event) end
    state.events = {}
    if state.dropped_events > 0 then
        log('events-coalesced', nil, state.dropped_events)
        state.dropped_events = 0
    end
end

local function verify_game()
    if not ffi.abi('32bit') then return false, '32-bit MoonLoader required' end
    if ffi.sizeof('AMG_MEMORY_BASIC_INFORMATION32') ~= 28 or
       ffi.sizeof('AMG_PROCESS_MEMORY_COUNTERS_EX32') ~= 44 then
        return false, 'unexpected Win32 structure layout'
    end
    local base = tonumber(ffi.cast('uintptr_t', kernel.GetModuleHandleA(nil)))
    if base ~= 0x400000 or memory.read(base, 2, false) ~= 0x5A4D then
        return false, 'unrecognized executable base/header'
    end
    local pe = base + memory.read(base + 0x3C, 4, false)
    if pe ~= base + 0x80 or memory.read(pe, 4, false) ~= 0x4550 or
       memory.read(pe + 4, 2, false) ~= 0x14C or
       memory.read(pe + 8, 4, false) ~= 0x437101CA or
       memory.read(pe + 40, 4, false) ~= 0x424570 or
       memory.read(pe + 80, 4, false) ~= 0x1177000 then
        return false, 'executable differs from the inspected GTA_SA.exe'
    end
    local wow = ffi.new('int[1]')
    if kernel.IsWow64Process(kernel.GetCurrentProcess(), wow) == 0 then
        return false, 'cannot determine process address limit'
    end
    local large_aware = bit.band(memory.read(pe + 22, 2, false), 0x20) ~= 0
    state.va_limit = (large_aware and wow[0] ~= 0) and 4294967296 or 2147483648
    return true
end

local function sample_memory_impl()
    local started = now()
    local p = counters
    p[0].cb = ffi.sizeof(p[0])
    if psapi.GetProcessMemoryInfo(kernel.GetCurrentProcess(), p, p[0].cb) == 0 then
        return nil, 'GetProcessMemoryInfo failed'
    end
    local result = {
        stream = memory.read(0x8E4CB4, 4, false),
        private = tonumber(p[0].PrivateUsage), working_set = tonumber(p[0].WorkingSetSize),
        free_va = 0, largest_free = 0, committed = 0, reserved = 0
    }
    local info = region
    local address, iterations = 0, 0
    while address < state.va_limit do
        local count = kernel.VirtualQuery(ffi.cast('void*', address), info, ffi.sizeof(info[0]))
        if count < ffi.sizeof(info[0]) then
            -- Windows excludes a final 64 KiB boundary from application allocation.
            if count == 0 and address >= state.va_limit - 65536 then break end
            return nil, 'VirtualQuery failed at '..string.format('%X', address)
        end
        local base, size = tonumber(info[0].BaseAddress), tonumber(info[0].RegionSize)
        local finish = math.min(base + size, state.va_limit)
        if size == 0 or base > address or finish <= address then
            return nil, 'invalid virtual memory region'
        end
        local bytes = finish - address
        if info[0].State == 0x10000 then
            result.free_va = result.free_va + bytes
            result.largest_free = math.max(result.largest_free, bytes)
        elseif info[0].State == 0x1000 then result.committed = result.committed + bytes
        elseif info[0].State == 0x2000 then result.reserved = result.reserved + bytes
        else return nil, 'unexpected virtual memory region state' end
        address, iterations = finish, iterations + 1
        if iterations > 65536 then return nil, 'region scan limit reached' end
    end
    result.sampled_at, result.scan_ms = now(), elapsed(now(), started)
    return result
end

local function sample_memory()
    local ok, result, err = pcall(sample_memory_impl)
    if not ok then return nil, 'memory-query-error: '..tostring(result) end
    return result, err
end

local function pressure_reason(s)
    if s.free_va < cfg.free_va_mb * MiB then return 'low-free-address-space' end
    if s.largest_free < cfg.largest_free_mb * MiB then return 'fragmented-address-space' end
    if s.private > cfg.private_mb * MiB then return 'high-private-commit' end
    if s.stream > cfg.stream_mb * MiB then return 'high-streaming' end
end

local function pointer_accessible(pointer, length, executable)
    local address = tonumber(ffi.cast('uintptr_t', pointer))
    if not address or address < 65536 or address + length > state.va_limit then return false end
    local info = access_region
    if kernel.VirtualQuery(ffi.cast('void*', address), info, ffi.sizeof(info[0])) < ffi.sizeof(info[0]) then
        return false
    end
    local protection = tonumber(info[0].Protect)
    if info[0].State ~= 0x1000 or bit.band(protection, 0x101) ~= 0 then return false end
    local basic = bit.band(protection, 0xFF)
    local allowed = executable and (basic == 0x10 or basic == 0x20 or basic == 0x40 or basic == 0x80)
        or (not executable and (basic == 0x02 or basic == 0x04 or basic == 0x08 or
            basic == 0x20 or basic == 0x40 or basic == 0x80))
    return allowed and tonumber(info[0].BaseAddress) <= address and
        tonumber(info[0].BaseAddress) + tonumber(info[0].RegionSize) >= address + length
end

local function device_ready()
    local thread = tonumber(kernel.GetCurrentThreadId())
    if thread ~= state.main_thread or (state.render_thread and thread ~= state.render_thread) or
       not state.render_thread then
        return false, 'not-render-thread'
    end
    local ptr = getD3DDevicePtr()
    if not ptr or ptr == 0 then return false, 'no-d3d-device' end
    if not pointer_accessible(ptr, 4, false) then return false, 'unreadable-d3d-device' end
    local device = ffi.cast('void*', ptr)
    local vtable = ffi.cast('void***', device)[0]
    if not pointer_accessible(vtable, 16, false) then return false, 'unreadable-d3d-vtable' end
    if not pointer_accessible(vtable[3], 1, true) then return false, 'invalid-d3d-test-function' end
    local test = ffi.cast('long (__stdcall *)(void*)', vtable[3])
    local hr = tonumber(test(device))
    return hr == 0, 'd3d-status='..tostring(hr)
end

local function streaming_idle()
    local ok, busy = pcall(callFunction, 0x4076A0, 0, 0) -- CStreaming::IsVeryBusy
    if not ok or type(busy) ~= 'number' then return false, 'streaming-busy-query-failed' end
    if bit.band(busy, 0xFF) ~= 0 then return false, 'streaming-busy' end
    return true
end

local function critical(s)
    return s.free_va < 192 * MiB or s.largest_free < 32 * MiB
end

-- Only suppress repeated automatic background attempts under stable pressure.
-- Manual requests and foreground play still use the normal cooldown.
local function quiet_retry(t, s)
    local prev = state.quiet_sample
    if not prev then return false end
    if state.foreground or elapsed(t, prev.sampled_at) >= cfg.quiet_retry_ms or
       s.free_va <= prev.free_va - 64 * MiB or s.largest_free <= prev.largest_free - 32 * MiB or
       s.private >= prev.private + 64 * MiB or s.stream >= prev.stream + 32 * MiB or
       s.stream > cfg.stream_mb * MiB or critical(s) then
        state.quiet_sample, state.weak_attempts = nil, 0
        return false
    end
    return not state.pending
end

local function can_clean(t, ignore_cooldown)
    if not state.enabled then return false, 'disabled' end
    if not isSampAvailable() or not sampIsLocalPlayerSpawned() or
       not doesCharExist(PLAYER_PED) then
        return false, 'not-in-active-game'
    end
    if not ignore_cooldown and state.last_clean and elapsed(t, state.last_clean) < state.cooldown then
        return false, 'cooldown'
    end
    if state.lost then return false, 'inactive-or-device-lost' end
    local foreground = isGameWindowForeground()
    if not foreground then
        if state.foreground then return false, 'waiting-for-background-settle' end
        if elapsed(t, state.ready_since) < cfg.background_delay_ms then
            return false, 'waiting-for-background-settle'
        end
        local ready, why = device_ready()
        if not ready then return false, why end
        local idle, block = streaming_idle()
        if not idle then return false, block end
        if isGameWindowForeground() or state.foreground or
           elapsed(now(), state.ready_since) < cfg.background_delay_ms then
            return false, 'waiting-for-background-settle'
        end
        return true, why, 'background'
    end
    if not state.foreground or state.lost then return false, 'inactive-or-device-lost' end
    if elapsed(t, state.ready_since) < cfg.resume_delay_ms or state.frames < cfg.minimum_frames then
        return false, 'waiting-after-focus-or-reset'
    end
    if isPauseMenuActive() then return false, 'not-in-active-game' end
    if not state.last_present or elapsed(t, state.last_present) > 2000 then
        return false, 'no-recent-render'
    end
    local idle, block = streaming_idle()
    if not idle then return false, block end
    local ready, why = device_ready()
    return ready, why, 'foreground'
end

local function cleanup(reason, before, mode)
    state.quiet_sample = nil
    state.last_clean = now()
    state.cooldown = cfg.ineffective_backoff_ms
    log('cleanup-begin', before, 'reason='..reason..' mode='..mode)
    -- Only unused streaming models and the game's reusable D3D resource cache.
    -- No DeleteAllRwObjects, loadScene, forced Reset, or working-set trimming.
    -- pcall catches Lua/API errors only; it cannot recover a native access violation.
    local stage = 'stream-only'
    local ok, err = pcall(function()
        local ready, _, live_mode = can_clean(now(), true)
        if not ready or live_mode ~= mode then stage = 'skipped-state-change'; return end
        callFunction(0x40CF80, 0, 0) -- CStreaming::RemoveAllUnusedModels
        if mode == 'background' then
            stage = 'background-models'
            -- This engine routine checks TXD reference counts and pending model
            -- requests. It releases only unused dictionaries, without a scene reload.
            local usable, _, current_mode = can_clean(now(), true)
            if usable and current_mode == 'background' then
                local used = memory.read(0x8E4CB4, 4, false)
                local goal = math.max(0, used - cfg.background_txd_goal_mb * MiB)
                callFunction(0x40D2F0, 1, 1, goal) -- CStreaming::RemoveReferencedTxds
                stage = 'background-models-and-unused-txd'
            end
            return
        end
        -- The preceding engine call can dispatch a focus/lost/reset event.
        if state.foreground and isGameWindowForeground() and not state.lost and
           elapsed(now(), state.ready_since) >= cfg.resume_delay_ms then
            local ready, _, current_mode = can_clean(now(), true)
            if ready and current_mode == 'foreground' then
                callFunction(0x53C500, 2, 2, true, true) -- CGame::TidyUpMemory
                stage = 'stream-and-cache'
            end
        end
    end)
    state.last_clean = now() -- Cooldown starts when the work finishes.
    if not ok then
        state.enabled, state.sample = false, nil
        log('cleanup-error', nil, err)
        chat('Cleanup disabled after an API error; see the diagnostic log.')
        return
    end
    if stage == 'skipped-state-change' then
        state.last_clean, state.cooldown = now(), 1000
        if reason == 'manual' and state.enabled then state.pending = true end
        log('cleanup-skipped', before, stage)
        return
    end
    local after, err = sample_memory()
    if not after then state.sample = nil; log('sample-error', nil, err); return end
    state.sample, state.last_sample = after, after.sampled_at
    local freed_va = after.free_va - before.free_va
    local freed_private = before.private - after.private
    local freed_stream = before.stream - after.stream
    if math.max(freed_va, freed_private, freed_stream) < 8 * MiB then
        state.cooldown = cfg.ineffective_backoff_ms
    else state.cooldown = cfg.cooldown_ms end
    local weak = mode == 'background' and reason == 'low-free-address-space' and
        math.max(freed_va, freed_private, after.largest_free - before.largest_free) < 8 * MiB and
        after.stream <= cfg.stream_mb * MiB and not critical(after) and
        pressure_reason(after) == reason
    state.weak_attempts = weak and ((state.weak_attempts or 0) + 1) or 0
    if state.weak_attempts >= 2 then
        state.quiet_sample = after
        log('background-backoff', after, 'stable pressure; retry in up to 600s')
    end
    log('cleanup-end', after, string.format('reason=%s mode=%s stage=%s freed_va=%.2f freed_private=%.2f freed_stream=%.2f',
        reason, mode, stage, mb(freed_va), mb(freed_private), mb(freed_stream)))
    if mode == 'background' and math.max(freed_va, freed_private) < 8 * MiB then
        log('background-low-process-release', after, 'Streaming cleanup freed less than 8 MiB of VA/private; other allocations may remain.')
    end
    chat(string.format('Cleaned: VA %+d MB; private %+d MB; stream %+d MB.',
        math.floor(mb(freed_va)), math.floor(mb(freed_private)), math.floor(mb(freed_stream))))
end

local function status()
    local s = state.sample
    if not s then chat('Waiting for first memory sample.'); return end
    chat(string.format('%s | stream %.0f; private %.0f; free VA %.0f; largest block %.0f MB.',
        state.enabled and 'ON (BG enabled)' or 'OFF', mb(s.stream), mb(s.private), mb(s.free_va), mb(s.largest_free)))
end

local function command(arg)
    arg = (arg or ''):lower():match('^%s*(.-)%s*$')
    if arg == 'clean' then
        if not state.enabled then chat('Cleanup OFF. Use /memguard on first.'); return end
        state.pending = true
        chat('Cleanup queued; foreground/background checks and cooldown apply.')
    elseif arg == 'off' then state.enabled = false; state.pending = false; chat('Automatic cleanup OFF.')
    elseif arg == 'on' then state.enabled = true; chat('Automatic cleanup ON.')
    elseif arg == 'mark' or arg:match('^mark%s') then
        log('user-mark', state.sample, arg:sub(1, 160)); chat('Location/event marked in log.')
    else status() end
end

local function render_present()
    state.render_thread = tonumber(kernel.GetCurrentThreadId())
    state.last_present = now()
    if state.foreground and not state.lost then state.frames = math.min(state.frames + 1, 1000) end
end
local function device_lost()
    state.lost, state.frames, state.ready_since = true, 0, now()
    queue_event('device-lost')
end
local function device_reset()
    state.lost, state.frames, state.ready_since = false, 0, now()
    queue_event('device-reset')
end
local function window_message(msg, wparam)
    if msg == 0x1C or msg == 0x6 then -- WM_ACTIVATEAPP / WM_ACTIVATE
        state.frames, state.ready_since = 0, now()
        if (msg == 0x1C and wparam == 0) or (msg == 0x6 and bit.band(wparam, 0xFFFF) == 0) then
            state.foreground = false
            queue_event('focus-inactive-message')
        end
    end
end

local function load_market_streamer()
    -- Withdrawn after a live-session crash. No companion is loaded.
    if type(script) ~= 'table' or type(script.list) ~= 'function' then return end
    for _, s in ipairs(script.list()) do
        if s.name == 'ArizonaMarketStreamer' then pcall(function() s:unload() end) end
    end
end

function main()
    local ok, why = verify_game()
    if not ok then print('[MemGuard] Disabled: '..why); return end
    state.main_thread = tonumber(kernel.GetCurrentThreadId())
    repeat wait(250) until isSampAvailable()
    state.log_directory = getWorkingDirectory()..'\\logs'
    if not doesDirectoryExist(state.log_directory) then createDirectory(state.log_directory) end
    state.session = os.date('%Y%m%d_%H%M%S')..'_'..tonumber(kernel.GetCurrentProcessId())..'_'..now()
    state.account = player_account()
    state.log_path = log_filename(state.account, state.log_part)
    if not initialize_log(state.log_path) then
        chat('Cannot initialize memory log; guard disabled.'); return
    end
    if not sampRegisterChatCommand('memguard', command) then
        chat('Cannot register /memguard; guard disabled. Check for a duplicate script.'); return
    end
    addEventHandler('onD3DPresent', render_present)
    addEventHandler('onD3DDeviceLost', device_lost)
    addEventHandler('onD3DDeviceReset', device_reset)
    addEventHandler('onWindowMessage', window_message)
    state.ready_since = now()
    chat('Loaded 1.2.0. Background cleanup ON. /memguard | /memguard off')
    log('start', nil, 'version=1.2.0 background=enabled va_limit_mb='..mb(state.va_limit))
    load_market_streamer()
    while true do
        wait(250)
        flush_events()
        local t, foreground = now(), isGameWindowForeground()
        if not state.last_account_check or elapsed(t, state.last_account_check) >= 10000 then
            state.last_account_check = t
            update_account()
        end
        if foreground ~= state.foreground then
            state.foreground, state.frames, state.ready_since = foreground, 0, t
            log(foreground and 'focus-gained' or 'focus-lost', state.sample)
        end
        if not state.last_sample or elapsed(t, state.last_sample) >= cfg.sample_ms then
            state.last_sample = t
            local s, err = sample_memory()
            if s then state.sample = s; log('sample', s)
            else state.sample = nil; log('sample-error', nil, err) end
        end
        local s = state.sample
        if s then
            if critical(s) and
               (not state.last_warning or elapsed(t, state.last_warning) > 60000) then
                state.last_warning = t
                chat('Address space nearly exhausted. Save progress; restart if cleanup does not help.')
                log('critical-address-pressure', s)
            end
            local reason = state.pending and 'manual' or pressure_reason(s)
            if not reason or foreground then
                state.quiet_sample, state.weak_attempts = nil, 0
            end
            if reason and state.enabled and not quiet_retry(t, s) then
                local ready, blocked = can_clean(t)
                if ready then
                    state.last_block = nil
                    -- Refresh stale samples immediately before any cleanup.
                    local before, err = s, nil
                    if elapsed(now(), s.sampled_at) > 250 then
                        before, err = sample_memory()
                    end
                    if before then
                        local current_reason = reason == 'manual' and reason or pressure_reason(before)
                        -- Focus/device state can change during the address-space scan.
                        local ready_now, _, mode = can_clean(now())
                        if current_reason and ready_now then
                            state.pending = false
                            cleanup(current_reason, before, mode)
                        elseif not current_reason then state.sample = before end
                    else
                        state.sample = nil
                        log('sample-error', nil, err)
                    end
                elseif blocked ~= state.last_block then
                    state.last_block = blocked
                    log('cleanup-deferred', s, blocked)
                end
            end
        end
    end
end
