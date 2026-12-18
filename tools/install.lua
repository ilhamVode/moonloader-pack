local uiHash='@SHA@'
local runtime=(os.getenv('LOCALAPPDATA') or '')..'\\ModioMirror\\runtime\\node_modules\\'
local function ready()
    local marker=io.open(uiDir..'\\ready','r')
    if not marker then return false end
    local hash=marker:read('*l')
    marker:close()
    if hash~=uiHash then return false end
    for _,name in ipairs({@FILES@}) do
        if not doesFileExist(uiDir..'\\'..name) then return false end
    end
    for _,file in ipairs({'electron\\dist\\electron.exe','electron\\dist\\resources.pak','koffi\\package.json','@koromix\\koffi-win32-x64\\win32_x64\\koffi.node'}) do
        if not doesFileExist(runtime..file) then return false end
    end
    local lib=getWorkingDirectory()..'\\lib\\'
    return doesFileExist(lib..'mimgui\\init.lua') and doesFileExist(lib..'mimgui\\cimguidx9.dll')
       and ((doesFileExist(lib..'socket.lua') and doesFileExist(lib..'socket\\core.dll'))
       or (doesFileExist(uiDir..'\\socket.lua') and doesFileExist(uiDir..'\\socket.dll')))
end
if not ready() then
    local installer=[=[
@INSTALLER@
]=]
    function main()
        while not isSampAvailable() do wait(100) end
        local ffi=require 'ffi'
        ffi.cdef[[long __stdcall ShellExecuteA(void*,const char*,const char*,const char*,const char*,int);]]
        local root=getWorkingDirectory()
        local err=config_dir..'\\install-error.txt'
        os.remove(err)
        local function status(text) sampAddChatMessage('[Modio] '..u8:decode(text),0xBCADFF) end
        local cmd=parallel and 'modiom' or 'modio'
        local function progress() status('Загружаю интерфейс и библиотеки. При первом запуске это может занять несколько минут.') end
        sampRegisterChatCommand(cmd,progress)
        progress()
        local ps=os.getenv('SystemRoot')..'\\System32\\WindowsPowerShell\\v1.0\\powershell.exe'
        local args='-NoProfile -NonInteractive -Command "& {'..installer:gsub('@CHANNEL@',channel)..'}"'
        if ffi.load('shell32').ShellExecuteA(nil,'open',ps,args,root,0)>32 then
            for i=1,3600 do
                wait(250)
                if ready() then
                    status('Готово! Открыть — /'..cmd)
                    thisScript():reload()
                    wait(-1)
                    return
                end
                if doesFileExist(err) then break end
            end
        end
        status('Установка прервалась. Проверьте moonloader\\config\\modio_manager'..(parallel and '_dev' or '')..'\\install-error.txt и перезапустите игру.')
    end
    return
end
if not doesFileExist(getWorkingDirectory()..'\\lib\\socket\\core.dll') or not doesFileExist(getWorkingDirectory()..'\\lib\\socket.lua') then
    package.preload['socket.core']=assert(package.loadlib(uiDir..'\\socket.dll','luaopen_socket_core'))
    package.preload.socket=assert(loadfile(uiDir..'\\socket.lua'))
end
if not pcall(require,'windows.message') then
    package.loaded['windows.message']={WM_KILLFOCUS=8,WM_SETCURSOR=32,WM_KEYDOWN=256,WM_KEYUP=257,WM_CHAR=258,
      WM_SYSKEYDOWN=260,WM_SYSKEYUP=261,WM_LBUTTONDOWN=513,WM_LBUTTONUP=514,WM_LBUTTONDBLCLK=515,
      WM_RBUTTONDOWN=516,WM_RBUTTONUP=517,WM_RBUTTONDBLCLK=518,WM_MBUTTONDOWN=519,WM_MBUTTONUP=520,
      WM_MBUTTONDBLCLK=521,WM_MOUSEWHEEL=522}
end
-- mimgui reads optional DPI settings through MoonLoader's ini helper.
if not pcall(require,'inicfg') then
    package.loaded.inicfg={load=function(defaults) return defaults end}
end
