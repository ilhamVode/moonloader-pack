"""Rebuild the versioned UI archive and self-contained MoonLoader installer."""
import base64, hashlib, io, json, os, sys, zipfile
from pathlib import Path

os.chdir(Path(__file__).resolve().parents[1])
ui = Path('modio_ui')
manifest = Path('manifest.json')
version = json.loads(manifest.read_bytes())['manager']['version']
lock = json.loads((ui/'package-lock.json').read_bytes())['packages']
files = {p.name:p for p in ui.iterdir() if p.is_file() and p.name not in
         {'package.json','package-lock.json','server.mjs','setup.mjs','default.json'}}
files['default.json'] = manifest
buf = io.BytesIO()
with zipfile.ZipFile(buf,'w') as z:
    for name,p in sorted(files.items()):
        info = zipfile.ZipInfo(name)
        info.create_system = 0
        data = p.read_bytes()
        if p.suffix not in ('.woff2','.webp'):
            data = data.replace(b'\r\n', b'\n')
        z.writestr(info,data)
digest = hashlib.sha256(buf.getvalue()).hexdigest()
lua = Path('modio_manager.lua')
old = lua.read_text('utf8')
ps = Path('tools/bootstrap.ps1').read_text('utf8')
for token, module in [('KOFFI','koffi'),('NATIVE','@koromix/koffi-win32-x64')]:
    entry = lock['node_modules/'+module]
    ps = ps.replace('@'+token+'_URL@',entry['resolved']).replace('@'+token+'_HASH@',base64.b64decode(entry['integrity'].split('-')[1]).hex())
assert '"' not in ps and len(ps)<7800 and ps.isascii()
template = Path('tools/install.lua').read_text('utf8')
install = template.replace('@INSTALLER@',ps).replace('@VERSION@',version).replace('@SHA@',digest).replace('@FILES@',','.join(map(repr,sorted(files))))
new = old.split('-- BEGIN INSTALL')[0]+'-- BEGIN INSTALL\n'+install+'-- END INSTALL'+old.split('-- END INSTALL')[1]
archive = Path('dist')/('modio-ui-'+version+'.zip')
if '--check' in sys.argv:
    assert new == old and archive.read_bytes()==buf.getvalue(), 'Run python tools/pack_ui.py'
else:
    archive.parent.mkdir(exist_ok=True)
    archive.write_bytes(buf.getvalue())
    lua.write_bytes(new.encode())
print(archive,digest)
