local submit,dir,u8=...
local imgui=require 'mimgui'
local ffi=require 'ffi'
local socket=require 'socket'
ffi.cdef[[
long __stdcall ShellExecuteA(void*, const char*, const char*, const char*, const char*, int);
unsigned long __stdcall GetCurrentProcessId(void);
unsigned char __stdcall SystemFunction036(void*,unsigned long);
void* __stdcall OpenFileMappingA(unsigned long,int,const char*);
void* __stdcall MapViewOfFile(void*,unsigned long,unsigned long,unsigned long,size_t);
int __stdcall UnmapViewOfFile(const void*);
int __stdcall CloseHandle(void*);
typedef struct {int pitch; unsigned char *bits;} MirrorLock;
typedef struct {int left,top,right,bottom;} MirrorRect;
typedef long (__stdcall *MirrorCreate)(void*,unsigned,unsigned,unsigned,unsigned,int,int,void**,void*);
typedef long (__stdcall *MirrorLockFn)(void*,unsigned,MirrorLock*,const MirrorRect*,unsigned);
typedef long (__stdcall *MirrorUnlockFn)(void*,unsigned);
typedef unsigned long (__stdcall *MirrorRelease)(void*);
]]
local shell=ffi.load('shell32')
local exe=os.getenv('LOCALAPPDATA')..'\\ModioMirror\\runtime\\node_modules\\electron\\dist\\electron.exe'
local random=ffi.load('advapi32')
local expected,requestToken
if not doesFileExist(exe) or not doesFileExist(dir..'\\game.cjs') then error('Missing HTML runtime') end
local active,server,peer,texture,token,started,auth
local EXIT_TIME,WINDOW_TIME=0.23,0.25
local previous,blendStart
-- Immediate motion, constant middle speed and a short ease-out.
local function remaining(t)
    t=math.max(0,math.min(1,t))
    return (1-t)*(1-0.38*t)
end
local overlay,closing,shownAt,closeAlpha,dragX,dragY
local function smooth(t)
    t=math.max(0,math.min(1,t))
    return t*t*(3-2*t)
end
local function opacity(now)
    if closing then return closeAlpha*remaining((now-closing)/WINDOW_TIME) end
    return smooth((now-(shownAt or started))/0.21)
end
local function fadeClose()
    if closing then return end
    local now=socket.gettime()
    closeAlpha=opacity(now)
    closing=now
    dragX,dragY=nil,nil
end
local w,h,rx,tx,lastX,lastY,pressed
local x,y,view,lock,unlock,release
local locked,rect=ffi.new('MirrorLock[1]'),ffi.new('MirrorRect[1]')
local function method(obj,index,ctype)
    return ffi.cast(ctype,ffi.cast('void***',obj)[0][index])
end
-- Reuse two full-size textures. Only the new surface receives CPU uploads.
local function createTexture()
    local dev=ffi.cast('void*',getD3DDevicePtr())
    if dev==nil then return nil end
    local dst=ffi.new('void*[1]')
    local create=method(dev,23,'MirrorCreate')
    if create(dev,w,h,1,0,21,1,dst,nil)~=0 or dst[0]==nil then return nil end
    return dst[0]
end
local function initSurface()
    local handle=ffi.C.OpenFileMappingA(4,0,'Local\\ModioFrame'..token)
    if handle==nil then return false end
    view=ffi.cast('unsigned char*',ffi.C.MapViewOfFile(handle,4,0,0,w*h*4))
    ffi.C.CloseHandle(handle)
    if view==nil then return false end
    texture=createTexture()
    if texture==nil then return false end
    lock=method(texture,19,'MirrorLockFn')
    unlock=method(texture,20,'MirrorUnlockFn')
    release=method(texture,2,'MirrorRelease')
    return true
end
local function upload(a,b,width,height)
    if not height or not width or not a or not b or width<1 or height<1
        or a+width>w or b+height>h then return false end
    if texture==nil and not initSurface() then return false end
    local r=rect[0]
    r.left=a;r.top=b;r.right=a+width;r.bottom=b+height
    if lock(texture,0,locked,rect,0)~=0 then return false end
    local dst,pitch=locked[0].bits,locked[0].pitch
    local stride=width*4
    if pitch==stride then
        ffi.copy(dst,view,stride*height)
    else
        for row=0,height-1 do ffi.copy(dst+row*pitch,view+row*stride,stride) end
    end
    return unlock(texture,0)==0
end
local function info(s)
    sampAddChatMessage('[Modio] '..u8:decode(s,'CP1251'),0xAC94FF)
end
local function close(reason)
    active=false
    if peer then peer:close();peer=nil end
    if server then server:close();server=nil end
    if texture~=nil then release(texture);texture=nil end
    if previous~=nil then release(previous);previous=nil end
    blendStart=nil
    if view~=nil then ffi.C.UnmapViewOfFile(view);view=nil end
    dragX,dragY=nil,nil
    if reason then info(reason) end
end
local function start()
    if active then fadeClose();return end
    overlay,closing,shownAt,pressed=false,nil,nil,false
    local sx,sy=getScreenResolution()
    w=math.floor(math.min(1672,sx*0.93))
    h=math.floor(math.min(941,sy*0.90))
    server=socket.bind('127.0.0.1',0)
    if not server then return info('Не удалось открыть локальный канал.') end
    server:settimeout(0)
    local _,port=server:getsockname()
    local pid=tonumber(ffi.C.GetCurrentProcessId())
    started=socket.gettime()
    local bytes=ffi.new('unsigned char[16]')
    if random.SystemFunction036(bytes,16)==0 then return close('Не удалось открыть локальный канал.') end
    token=(ffi.string(bytes,16):gsub('.',function(c)return string.format('%02x',c:byte())end))
    expected=nil
    rx,tx,lastX,lastY,pressed,auth='','',nil,nil,false,false
    x=x or math.floor((sx-w)/2);y=y or math.floor((sy-h)/2)
    local params=string.format('"%s\\game.cjs" %d %s %d %d %d',dir,port,token,w,h,pid)..' '..thisScript().filename
    if shell.ShellExecuteA(nil,'open',exe,params,dir,0)<=32 then
        return close('Не запустился движок Modio.')
    end
    active=true
end
local function send(line)
    if auth and #tx<8192 then tx=tx..line..'\n' end
end
-- Flush input and frame acknowledgements before this frame ends.
local function flush()
    if not peer or not auth then return end
    if #tx>0 then
        local n,err,partial=peer:send(tx)
        if err=='closed' then active=false;lua_thread.create(function() wait(0);close() end);return end
        tx=tx:sub((n or partial or 0)+1)
    end
end
-- Only one frame is in flight. Never wait for a network read in the game loop.
local function pump(afterControl)
    if not texture and socket.gettime()-started>20 then return close('Нет ответа от окна. Откройте менеджер повторно.') end
    if not peer then
        peer=server:accept()
        if not peer then return end
        peer:settimeout(0)
        peer:setoption('tcp-nodelay',true)
    end
    if not auth then
        local s,err,part=peer:receive(#token+1-#rx)
        rx=rx..(s or part or '')
        if err=='closed' then return close('Окно недоступно.') end
        if not s then return end
        if rx~=token..'\n' then peer:close();peer=nil;rx='';return end
        auth=true;rx='';server:close();server=nil
    end
    local s,err,part=peer:receive((expected or 16)-#rx)
    if err=='closed' then return close() end
    rx=rx..(s or part or '')
    if not s then return end
    if not expected and (rx=='@overlay:visible' or rx=='@overlay:hidden ') then
        overlay=rx=='@overlay:visible'
        dragX,dragY=nil,nil
        rx=''
        -- Drain an already queued paint without an extra game-frame delay.
        if not afterControl then pump(true) end
        return
    end
    if expected then
        local ok,payload=pcall(decodeJson,rx)
        rx='';expected=nil
        if not ok or type(payload)~='table' then send('result invalid');return end
        local rejection=submit(payload)
        if rejection then send('result '..rejection) else requestToken=token end
        return
    elseif rx:match('^!%d+$') then
        expected=tonumber(rx:sub(2));rx=''
        if expected<1 or expected>16384 then return close() end
        return
    end
    -- A tilde marks a complete replacement frame. Keep the old surface
    -- untouched so all its elements fade together at the game's frame rate.
    if rx:sub(1,1)=='~' then
        rx='0'..rx:sub(2)
        if texture~=nil and rx==string.format('00000000%04d%04d',w,h) then
            previous=previous or createTexture()
            if previous~=nil then
                previous,texture=texture,previous
                blendStart=socket.gettime()
            end
        end
    end
    if not rx:match('^%d+$') or not upload(tonumber(rx:sub(1,4)),tonumber(rx:sub(5,8)),
            tonumber(rx:sub(9,12)),tonumber(rx:sub(13,16))) then
        return close('Не удалось обновить текстуру DirectX 9.')
    end
    rx=''
    send('ack')
end
local keys={[8]='Backspace',[9]='Tab',[13]='Enter',[35]='End',[36]='Home',[37]='Left',[39]='Right',[46]='Delete'}
local esc=false
addEventHandler('onWindowMessage',function(msg,k)
    if msg==257 and k==27 and esc then
        esc=false;consumeWindowMessage(true,true);return
    end
    if not active then return end
    if msg==256 then
        if k==27 then
            if not esc then
                if overlay then send('key Escape') else fadeClose() end
            end
            esc=true
        elseif keys[k] then send('key '..keys[k])
        elseif isKeyDown(17) and (k==65 or k==70) then send('key '..string.char(k)..' ctrl') end
    elseif msg==258 and k>=32 and k~=127 then
        if k>=192 and k<=255 then k=k+848 elseif k==168 then k=1025 elseif k==184 then k=1105 end
        send('char '..tostring(k))
    end
    if msg==256 or msg==257 or msg==258 then consumeWindowMessage(true,true) end
end)
local function loading(x,y,alpha)
    local draw=imgui.GetWindowDrawList()
    local vec=imgui.ImVec2
    local function tint(r,g,b) return imgui.ColorConvertFloat4ToU32(imgui.ImVec4(r,g,b,alpha)) end
    draw:AddRectFilled(vec(x,y),vec(x+w,y+h),tint(.055,.061,.112),16,0)
    local cx,cy=x+w/2,y+h/2
    local violet=tint(.46,.29,.96)
    draw:AddRectFilled(vec(cx-29,cy-85),vec(cx+29,cy-27),tint(.13,.114,.235),12,0)
    local pts={{-16,15},{-16,-14},{0,5},{16,-14}}
    for i=1,3 do
        local a,b=pts[i],pts[i+1]
        draw:AddLine(vec(cx+a[1],cy-56+a[2]),vec(cx+b[1],cy-56+b[2]),tint(1,1,1),5)
    end
    draw:AddLine(vec(cx+16,cy-57),vec(cx+16,cy-41),tint(.66,.54,1),5)
    local function caption(text,dy,scale)
        imgui.SetWindowFontScale(scale)
        imgui.SetCursorPos(vec((w-imgui.CalcTextSize(text).x)/2,h/2+dy))
        imgui.PushStyleVarFloat(imgui.StyleVar.Alpha,math.max(alpha,0.001))
        imgui.TextUnformatted(text)
        imgui.PopStyleVar(1)
    end
    caption('Modio Manager',-10,1.45)
    caption('Загружаем каталог скриптов…',23,1)
    local pos=cx-88+math.sin((socket.gettime()-started)*4)*88
    draw:AddRectFilled(vec(cx-120,cy+62),vec(cx+120,cy+66),tint(.16,.17,.29),2,0)
    draw:AddRectFilled(vec(pos,cy+62),vec(pos+64,cy+66),violet,2,0)
end
local flags=bit.bor(imgui.WindowFlags.NoDecoration,imgui.WindowFlags.NoMove,
    imgui.WindowFlags.NoSavedSettings,imgui.WindowFlags.NoScrollWithMouse)
local frame=imgui.OnFrame(function() return active==true end,function()
    if not active then return end
    -- Fade a frozen composite so text, icons and panels leave together.
    local now=socket.gettime()
    if closing and now-closing>=WINDOW_TIME then close();return end
    if not closing then
        pump()
        now=socket.gettime()
    end
    if not active then return end
    if texture~=nil and not shownAt and not closing then shownAt=now end
    local alpha=opacity(now)
    local sx,sy=getScreenResolution()
    local p=imgui.GetMousePos()
    local mx,my=math.floor(p.x),math.floor(p.y)
    local a,b=mx-x,my-y
    local head=w<=750 and 62 or math.max(70,math.min(88,h*0.086))
    local inside=a>=0 and b>=0 and a<w and b<h
    if not closing and overlay and not inside and imgui.IsMouseClicked(0) then send('key Escape') end
    if not closing and not overlay and imgui.IsMouseClicked(0) and inside and b<head then
        if a>=w-52 and a<w-12 and math.abs(b-head/2)<=20 then fadeClose() end
        if a<w-(w>750 and 312 or 104) then dragX,dragY=a,b end
    end
    if dragX then
        if imgui.IsMouseDown(0) then x=mx-dragX;y=my-dragY
        else dragX,dragY=nil,nil;lastX,lastY=nil,nil end
    end
    x=math.max(0,math.min(x,sx-w));y=math.max(0,math.min(y,sy-h))
    imgui.SetNextWindowPos(imgui.ImVec2(x,y))
    imgui.SetNextWindowSize(imgui.ImVec2(w,h))
    imgui.PushStyleVarFloat(imgui.StyleVar.Alpha,texture~=nil and 1 or math.max(alpha,0.001))
    imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding,imgui.ImVec2(0,0))
    imgui.PushStyleVarFloat(imgui.StyleVar.WindowBorderSize,0)
    imgui.SetNextWindowBgAlpha(0)
    imgui.Begin('##modiohtml',nil,flags)
    if texture~=nil then
        -- A quick dismissal during the opening blend also fades the loader.
        local blend=closing and closeAlpha or alpha
        if blend<1 then
            local loaderAlpha=closing and remaining((now-closing)/WINDOW_TIME) or 1
            loading(x,y,(1-blend)*loaderAlpha)
        end
        imgui.SetCursorPos(imgui.ImVec2(0,0))
        imgui.Image(texture,imgui.ImVec2(w,h),imgui.ImVec2(0,0),imgui.ImVec2(1,1),imgui.ImVec4(1,1,1,alpha))
        if blendStart then
            local t=((closing or now)-blendStart)/EXIT_TIME
            if t>=1 then blendStart=nil
            else
                imgui.SetCursorPos(imgui.ImVec2(0,0))
                imgui.Image(previous,imgui.ImVec2(w,h),imgui.ImVec2(0,0),imgui.ImVec2(1,1),imgui.ImVec4(1,1,1,alpha*remaining(t)))
            end
        end
        if not dragX and not closing then
            local pos=' '..a..' '..b
            if a~=lastX or b~=lastY then send('mouseMove'..pos);lastX=a;lastY=b end
            if inside and imgui.IsMouseClicked(0) then send('mouseDown'..pos);pressed=true end
            if pressed and (imgui.IsMouseReleased(0) or not imgui.IsMouseDown(0)) then send('mouseUp'..pos);pressed=false end
            local wheel=imgui.GetIO().MouseWheel
            if inside and wheel~=0 then send('mouseWheel'..pos..' '..math.floor(wheel*95)) end
        end
    else
        loading(x,y,alpha)
    end
    imgui.End()
    imgui.PopStyleVar(3)
    flush()
end)
frame.LockPlayer=true
addEventHandler('onScriptTerminate',function(scr)
    if scr==thisScript() then close() end
end)
return {
    toggle=function() start();return true end,
    reply=function(result)
        if requestToken==token then send('result '..result) end
        requestToken=nil
    end
}
