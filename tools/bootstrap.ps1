$ErrorActionPreference='Stop'
$root=(Get-Location).Path
[Environment]::CurrentDirectory=$root
$config=Join-Path $root 'config\modio_manager'
if('@CHANNEL@' -eq 'dev'){$config=Join-Path $root 'config\modio_manager_dev'}
$ui=Join-Path $config 'ui'
$modules=Join-Path $env:LOCALAPPDATA 'ModioMirror\runtime\node_modules'
$work=Join-Path $env:TEMP ('modio-'+[guid]::NewGuid())
$lock=New-Object System.Threading.Mutex($false,'Local\ModioInstall')
$curl=Join-Path $env:SystemRoot 'System32\curl.exe'
$tar=Join-Path $env:SystemRoot 'System32\tar.exe'
function Fetch($url,$hash,$dest,$strip=0,$cache=''){
    $file=Join-Path $work 'download'
    if($cache -and (Test-Path -LiteralPath $cache)){Copy-Item -LiteralPath $cache -Destination $file}
    else {
        & $curl -fsSL --proto '=https' --retry 2 --connect-timeout 20 --max-time 480 -o $file $url
        if($LASTEXITCODE){throw ('Download failed '+$url)}
    }
    $alg=if($hash.Length -eq 128){'SHA512'}else{'SHA256'}
    if((Get-FileHash -LiteralPath $file -Algorithm $alg).Hash -ne $hash){throw ('Invalid checksum '+$url)}
    [IO.Directory]::CreateDirectory($dest)|Out-Null
    & $tar -xf $file -C $dest --strip-components $strip
    if($LASTEXITCODE){throw ('Extraction failed '+$url)}
}
try{
    try{$held=$lock.WaitOne(900000)}catch [Threading.AbandonedMutexException]{$held=$true}
    if(!$held){throw 'Install busy'}
    [IO.Directory]::CreateDirectory($work)|Out-Null
    $bundle=Join-Path $work 'ui'
    $base='https://raw.githubusercontent.com/ilhamVode/moonloader-pack/'
    $zip='/dist/modio-ui-@VERSION@.zip'
    $hash='@SHA@'
    try{Fetch ($base+'@CHANNEL@'+$zip) $hash $bundle}
    catch{Fetch ($base+'dev'+$zip) $hash $bundle}
    if(!(Test-Path 'lib\mimgui\init.lua') -or !(Test-Path 'lib\mimgui\cimguidx9.dll')){
        Fetch 'https://github.com/THE-FYP/mimgui/releases/download/v1.7.1/mimgui-v1.7.1.zip' '6B9E829ECB4B27701AADCAFC4FD234FC7895B12CF23C7C8036D57D22934D462C' $work
        [IO.Directory]::CreateDirectory((Join-Path $root 'lib\mimgui'))|Out-Null
        Get-ChildItem (Join-Path $work 'mimgui') | ForEach-Object {
            if(!(Test-Path (Join-Path 'lib\mimgui' $_.Name))){Copy-Item -LiteralPath $_.FullName 'lib\mimgui'}
        }
    }
    if(!(Test-Path 'lib\socket.lua') -or !(Test-Path 'lib\socket\core.dll')){
        Fetch 'https://luarocks.org/luasocket-2.0.2-3.win32-x86.rock' '3A193F48CCBF4F14543EACAD029F8703DB886F4A8D2151E18B13CAC4A9CE5ECD' $work
        Copy-Item (Join-Path $work 'lua\socket.lua') $bundle
        # LuaRocks links Lua 5.1 under a different filename from MoonLoader LuaJIT.
        $bytes=[Text.Encoding]::GetEncoding(28591)
        $dll=$bytes.GetString([IO.File]::ReadAllBytes((Join-Path $work 'lib\socket\core.dll')))
        [IO.File]::WriteAllBytes((Join-Path $bundle 'socket.dll'),$bytes.GetBytes($dll.Replace('lua5.1.dll',('lua51.dll'+[char]0))))
    }
    if(!(Test-Path (Join-Path $modules 'electron\dist\electron.exe')) -or !(Test-Path (Join-Path $modules 'electron\dist\resources.pak'))){
        $cache=Join-Path $env:LOCALAPPDATA 'electron\Cache\c2aad34434acbffb06318138c20482c4532e30f5e9d9a8bf9a1e7937e1073288\electron-v45.8.2-win32-x64.zip'
        Fetch 'https://github.com/electron/electron/releases/download/v45.8.2/electron-v45.8.2-win32-x64.zip' '995589212d0daceb6e37e828dcc565765c343aba9bf2b7acbc4f912c8b1be3b3' (Join-Path $modules 'electron\dist') 0 $cache
    }
    if(!(Test-Path (Join-Path $modules 'koffi\package.json')) -or !(Test-Path (Join-Path $modules '@koromix\koffi-win32-x64\win32_x64\koffi.node'))){
        Fetch '@KOFFI_URL@' '@KOFFI_HASH@' (Join-Path $modules 'koffi') 1
        Fetch '@NATIVE_URL@' '@NATIVE_HASH@' (Join-Path $modules '@koromix\koffi-win32-x64') 1
    }
    [IO.Directory]::CreateDirectory($ui)|Out-Null
    # Only replace package files. Keep the other channel, local files and loaded DLLs intact.
    $marker=Join-Path $ui 'ready'
    [IO.File]::WriteAllText($marker,'installing')
    foreach($item in (Get-ChildItem -LiteralPath $bundle -File)){
        $target=Join-Path $ui $item.Name
        if((Test-Path -LiteralPath $target -PathType Leaf) -and
            ((Get-FileHash -LiteralPath $target).Hash -eq (Get-FileHash -LiteralPath $item.FullName).Hash)){continue}
        Copy-Item -LiteralPath $item.FullName -Destination $target -Force
    }
    [IO.File]::WriteAllText($marker,$hash)
}catch{
    [IO.Directory]::CreateDirectory($config)|Out-Null
    [IO.File]::WriteAllText((Join-Path $config 'install-error.txt'),$_.Exception.Message)
}finally{
    if($held){$lock.ReleaseMutex()}
    $lock.Dispose()
    if(Test-Path -LiteralPath $work){Remove-Item -LiteralPath $work -Recurse -Force}
}
