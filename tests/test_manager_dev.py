"""Run in an isolated folder with Python and lupa (LuaJIT 2.1). No GTA or network."""
import json
import tempfile
from pathlib import Path
from lupa.luajit21 import LuaRuntime

root = Path(__file__).resolve().parents[1]
catalog = json.loads((root / 'manifest.json').read_text(encoding='utf8'))
lua = LuaRuntime()
code = (root / 'modio_manager.lua').read_text(encoding='utf8')
lua.compile(code)
code = code.split('-- BEGIN INSTALL')[0] + code.split('-- END INSTALL')[1]
lua.compile((root / 'modio_ui/bridge.lua').read_text(encoding='utf8'))
assert "local MANAGER_VERSION = '%s'" % catalog['manager']['version'] in code
for item in catalog['scripts']:
    assert item['category'] and item['emoji']
    assert (root/'scripts'/item['file']).is_file()
    assert item['url'].endswith('/main/scripts/'+item['file'])
with tempfile.TemporaryDirectory() as folder:
    tmp = Path(folder)
    tmp.joinpath('config','modio_manager_dev','tmp').mkdir(parents=True)
    lua.globals().folder = folder
    lua.globals().decodeJson = lambda raw: lua.table_from(json.loads(raw),recursive=True)
    lua.globals().manifestPath = str(root / 'manifest.json')
    lua.execute(r"""
    if package.config:sub(1,1)=='/' then
        local open,rename,remove=io.open,os.rename,os.remove
        local function native(path) return (path:gsub('\\','/')) end
        io.open=function(p,m)return open(native(p),m) end
        os.rename=function(p,q)return rename(native(p),native(q))end
        os.remove=function(p)return remove(native(p))end
    end
    function noop() end
    wait=noop
    lua_thread={create=function(fn) deferred=fn end}
    script_name=noop;script_author=noop;script_version=noop;script_properties=noop
    function thisScript() return {filename=currentFile} end
    package.loaded['lib.moonloader']={}
    package.loaded.moonloader={download_status={STATUSEX_ENDDOWNLOAD=58}}
    package.loaded.mimgui={OnInitialize=noop,OnFrame=noop,new={bool=function()return {[0]=false} end}}
    package.loaded.encoding={UTF8={decode=function(self,s)return s end}}
    package.loaded.vkeys={}
    function getWorkingDirectory()return folder end
    function doesFileExist(f)local h=io.open(f,'rb');if h then h:close();return true end;return false end
    function doesDirectoryExist()return true end
    script={list=function()return {} end,load=noop}
    sampAddChatMessage=noop
    function downloadUrlToFile(url,dst,callback)
        if badDownload then callback(0,-1);return end
        local file=assert(io.open(dst,'w'))
        file:write("script_version('1.1')");file:close()
        callback(0,58)
    end
    """)
    lua.globals().currentFile = 'modio_manager.lua'
    lua.execute(code + r"""
    assert(uiDir==folder..'\\config\\modio_manager\\ui')
    assert(not parallel and loadManifestFromFile(manifestPath,true))
    assert(manifest.manager.url:find('/main/',1,true))
    assert(config_dir:match('modio_manager$'))
    """)
    lua.globals().currentFile = 'modio_mirror.lua'
    lua.execute(code + r"""
    assert(uiDir==folder..'\\config\\modio_manager_dev\\ui')
    assert(parallel and config_dir:match('modio_manager_dev$'))
    assert(loadManifestFromFile(manifestPath,true))
    assert(manifest.manager.url:find('/dev/',1,true))
    local copied
    function setClipboardText(value) copied=value end
    function getClipboardText() return copied end
    assert(submit({op='copy',command='/autoroulette'})=='ok')
    assert(copied=='/autoroulette')
    for _,cmd in ipairs({'/memguard','/memguard clean','/memguard off','/memguard on','/memguard mark','/ghr','/gho'}) do
        assert(submit({op='copy',command=cmd})=='ok' and copied==cmd,cmd)
    end
    for _,cmd in ipairs({'/memguard extra','/memguard off now','/ghr [ID]'}) do
        assert(submit({op='copy',command=cmd})=='invalid')
    end
    assert(submit({op='copy',command='/unknown'})=='invalid')
    assert(submit({op='copy',command='/autoroulette extra'})=='invalid')
    function getClipboardText() return '' end
    assert(submit({op='copy',command='/ctrllkm'})=='clipboard')
    function setClipboardText() error('busy') end
    assert(submit({op='copy',command='/ctrllkm'})=='clipboard')
    local root='https://raw.githubusercontent.com/ilhamVode/moonloader-pack/dev/'
    for _,url in ipairs({MANIFEST_URL,manifest.manager.url,manifest.scripts[1].url}) do
        local direct=cacheBustUrl(url)
        assert(direct:find(root,1,true)==1 and direct:find('?modio_ts=',1,true))
    end
    assert(manifest.scripts[1].url:find('/dev/scripts/',1,true))
    html={reply=function(s)result=s end}
    local function call(op,targets)
        result=nil
        assert(not submit({op=op,targets=targets}))
        processRequest()
        assert(result,'no response')
        return result
    end
    local function target(id,installed)
        for _,s in ipairs(manifest.scripts)do
            if s.id==id then return {id=id,file=s.file,version=s.version,installed=installed} end
        end
        error(id)
    end
    local item=target('ctrllkm',false)
    assert(call('install',{item})=='ok')
    assert(call('install',{item})=='stale')
    item.installed=true
    assert(call('purge',{item})=='stale')
    assert(call('delete',{item})=='ok')
    assert(call('install',{target('lavaka',false)})=='invalid')
    item.file='../example.lua'
    assert(call('delete',{item})=='stale')
    badDownload=true
    assert(call('install',{target('ctrllkm',false)})=='error')
    badDownload=false
    local forbidden={target('fpsfix',true),target('graffitihelper',true)}
    for _,s in ipairs(forbidden)do io.open(getScriptPath(s),'w'):close() end
    assert(call('purge',{forbidden[1],target('ctrllkm',true)})=='stale')
    for _,s in ipairs(forbidden)do assert(doesFileExist(getScriptPath(s))) end
    assert(call('purge',forbidden)=='ok')
    for _,s in ipairs(forbidden)do assert(not doesFileExist(getScriptPath(s))) end
    """)
    def fetch_revision(url, dst, callback):
        if 'api.github.com' in url:
            Path(dst).write_text(json.dumps(dict(object=dict(type='commit',sha='a'*40))))
        else:
            assert ('/'+'a'*40+'/manifest.json?') in url
            Path(dst).write_bytes((root/'manifest.json').read_bytes())
        callback(0,58)
    lua.globals().downloadUrlToFile=fetch_revision
    lua.execute(code + r"""
    html={reply=function(s)result=s end}
    assert(not submit({op='refresh'}))
    processRequest()
    assert(checking and deferred)
    deferred()
    processRequest()
    assert(result=='ok' and catalogRevision==string.rep('a',40))
    assert(cacheBustUrl(manifest.manager.url,catalogRevision):find('/'..catalogRevision..'/modio_manager.lua?',1,true))
    """)
print('Manager tests passed')
