"""Bundle the Vulkan loader, MoltenVK and SDL; leave Apple system libraries to macOS."""
import json, os, pathlib, plistlib, re, shutil, subprocess, sys
build, app = map(lambda p: pathlib.Path(p).resolve(), sys.argv[1:])
root = pathlib.Path(__file__).resolve().parents[2]
manifest = dict(re.findall(r'set\((\w+) "([^"]+)"\)', (build/'package-Release.cmake').read_text()))
molten = pathlib.Path(os.environ.get('YONDER_MOLTENVK_LIBRARY', str(root/'tools/vulkan/MoltenVK/MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib')))
if not molten.exists():
    sdk = pathlib.Path(os.environ.get('VULKAN_SDK', '/nonexistent'))
    candidates = [sdk/'lib/libMoltenVK.dylib', sdk.parent/'MoltenVK/dynamic/dylib/macOS/libMoltenVK.dylib']
    molten = next((p for p in candidates if p.exists()), molten)
if not molten.exists():
    raise SystemExit('Set YONDER_MOLTENVK_LIBRARY to the SDK libMoltenVK.dylib')
if app.exists(): shutil.rmtree(app)
contents = app/'Contents'; frameworks = contents/'Frameworks'; resources = contents/'Resources'; macos = contents/'MacOS'
for p in (frameworks, resources, macos): p.mkdir(parents=True)
subprocess.run(['cmake', '--install', str(build), '--prefix', str(resources), '--component', 'Runtime'], check=True)
shutil.move(resources/'yonder_client', macos/'Yonder')
plist = dict(CFBundleExecutable='Yonder', CFBundleName='Yonder', CFBundleIdentifier='com.yonder.online', CFBundlePackageType='APPL', CFBundleIconFile='Yonder.icns', CFBundleShortVersionString='0.2', CFBundleVersion='2', LSMinimumSystemVersion='12.0', NSHighResolutionCapable=True, NSPrincipalClass='NSApplication')
subprocess.run([str(root/'client/macos/make_icns.sh'),str(resources/'Yonder.png'),str(resources/'Yonder.icns')],check=True)
search = [pathlib.Path(manifest[k]).parent for k in ('YONDER_SDL', 'YONDER_VULKAN')]+[molten.parent]
copied = {}
def dependencies(path):
    return [line.strip().split(' (')[0] for line in subprocess.check_output(['otool','-L',str(path)],text=True).splitlines()[1:]]
def bundle(source, name=None):
    source = source.resolve(); name = name or source.name
    if name in copied: return frameworks/name
    dest = frameworks/name; shutil.copy2(source,dest); copied[name]=dest
    subprocess.run(['install_name_tool','-id','@rpath/'+name,str(dest)],check=True)
    fix(source,dest)
    return dest
def fix(source,dest):
    for dep in dependencies(source):
        if dep.startswith(('/System/','/usr/lib/')): continue
        name = pathlib.Path(dep).name
        if name == dest.name: continue
        options = [pathlib.Path(dep), source.parent/name]+[p/name for p in search]
        resolved = next((p for p in options if p.exists()),None)
        if resolved is None: raise RuntimeError('Cannot resolve '+dep)
        bundle(resolved,name)
        subprocess.run(['install_name_tool','-change',dep,'@rpath/'+name,str(dest)],check=True)
    # Strip developer RPATHs and use the portable sibling Frameworks directory.
    lines = subprocess.check_output(['otool','-l',str(dest)],text=True)
    for path in re.findall(r'cmd LC_RPATH\n.*?\n\s*path (.*?) \(offset',lines):
        subprocess.run(['install_name_tool','-delete_rpath',path,str(dest)],check=True)
    subprocess.run(['install_name_tool','-add_rpath','@executable_path/../Frameworks',str(dest)],check=True)
bundle(molten,'libMoltenVK.dylib'); fix(pathlib.Path(manifest['YONDER_EXECUTABLE']),macos/'Yonder')
icd = resources/'vulkan/icd.d'; icd.mkdir(parents=True)
(icd/'MoltenVK_icd.json').write_text(json.dumps({'file_format_version':'1.0.0','ICD':{'library_path':'../../../Frameworks/libMoltenVK.dylib','api_version':'1.2.0','is_portability_driver':True}},indent=2))
licenses = resources/'licenses'; licenses.mkdir()
for source in (build/'_deps').glob('*-src'):
    for name in ('LICENSE','LICENSE.txt','LICENSE.md','COPYING.txt','copying.txt'):
        notice = source/name
        if notice.is_file(): shutil.copy2(notice,licenses/(source.name+'-'+name))
for candidate in (molten.parents[3]/'LICENSE', molten.parents[4]/'LICENSE',root/'tools/vulkan/MoltenVK/LICENSE'):
    if candidate.is_file(): shutil.copy2(candidate,licenses/'MoltenVK.txt');break
sdl_notice = pathlib.Path(manifest['YONDER_SDL']).parent.parent/'share/licenses/SDL2/LICENSE.txt'
if sdl_notice.is_file(): shutil.copy2(sdl_notice,licenses/'SDL2.txt')
minimum_versions = [(12,0)]
for binary in [*copied.values(),macos/'Yonder']:
    load_commands = subprocess.check_output(['otool','-l',str(binary)],text=True)
    minimum_versions += [tuple(map(int,v.split('.'))) for v in re.findall(r'^\s*minos ([0-9.]+)',load_commands,re.M)]
plist['LSMinimumSystemVersion']='.'.join(map(str,max(minimum_versions)))
with (contents/'Info.plist').open('wb') as f: plistlib.dump(plist,f)
for path in [*copied.values(),macos/'Yonder',app]: subprocess.run(['codesign','--force','--sign','-','--timestamp=none',str(path)],check=True)
print(app)
