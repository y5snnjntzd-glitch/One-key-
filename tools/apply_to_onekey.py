#!/usr/bin/env python3
"""Apply to OneKey qr-polish (verified source layout); no Xcode needed."""
from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1]

def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f'Expected exactly one occurrence of {old!r}; base branch has changed')
    return text.replace(old, new, 1)

phone = root/'OneKey/OneKeyApp.swift'
watch = root/'OneKeyWatch/OneKeyWatchApp.swift'
project = root/'OneKey.xcodeproj/project.pbxproj'
for f in (phone, watch, project):
    if not f.is_file(): sys.exit(f'Missing {f}; overlay the archive on branch qr-polish')
for name in ('AccessAdapter.swift','BLEAdapter.swift','LabAccessView.swift'):
    if not (root/'Shared'/name).is_file(): sys.exit(f'Missing Shared/{name}')
p, w, x = (f.read_text() for f in (phone,watch,project))
marker = 'NavigationLink { LabAccessView() }'
if marker in p or marker in w or 'C04000000000000000000001' in x:
    if marker in p and marker in w and 'C04000000000000000000001' in x:
        print('Already integrated'); sys.exit(0)
    sys.exit('Partially integrated; inspect manually')
nav = 'NavigationLink { BLEView() } label: { Label("Bluetooth", systemImage: "antenna.radiowaves.left.and.right") }'
link = '\n                    NavigationLink { LabAccessView() } label: { Label("BLE-стенд", systemImage: "key.horizontal") }'
p = replace_once(p, nav, nav+link)
w = replace_once(w, nav, nav+link)
p = replace_once(p,'    @State private var previousBrightness: CGFloat?', '    @StateObject private var qrAdapter = QRAdapter()\n    @State private var previousBrightness: CGFloat?')
p = replace_once(p,'if let image = QRRenderer.make(pass.payload) {','if case .presentedQR(let payload) = qrAdapter.state, let image = QRRenderer.make(payload) {')
p = replace_once(p,'} else { Text("Не удалось построить QR-код.") }','} else if qrAdapter.state == .idle { ProgressView() } else { Text("Не удалось построить QR-код.") }')
p = replace_once(p,'.onAppear { previousBrightness = UIScreen.main.brightness; UIScreen.main.brightness = 1 }', '''.onAppear {
                    qrAdapter.discover(DoorCredential(doorID: pass.title, qrPayload: pass.payload))
                    qrAdapter.authenticate(); qrAdapter.open()
                    previousBrightness = UIScreen.main.brightness; UIScreen.main.brightness = 1
                }''')
ids = [f'C04{i:021X}' for i in range(1,10)]
refs, iph, wch = ids[:3], ids[3:6], ids[6:9]
objects = []
for name,r,i,j in zip(('AccessAdapter.swift','BLEAdapter.swift','LabAccessView.swift'), refs, iph, wch):
    objects += [f' {r} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {name}; sourceTree = "<group>"; }};',
                f' {i} = {{isa = PBXBuildFile; fileRef = {r}; }};',f' {j} = {{isa = PBXBuildFile; fileRef = {r}; }};']
x = replace_once(x,' objects = {',' objects = {\n'+'\n'.join(objects))
x = replace_once(x,'children = (B00000000000000000000006); path = Shared','children = (B00000000000000000000006, '+', '.join(refs)+'); path = Shared')
x = replace_once(x,'files = (A00000000000000000000001, B00000000000000000000008, B00000000000000000000009);','files = (A00000000000000000000001, B00000000000000000000008, B00000000000000000000009, '+', '.join(iph)+');')
x = replace_once(x,'files = (B00000000000000000000010, B00000000000000000000011);','files = (B00000000000000000000010, B00000000000000000000011, '+', '.join(wch)+');')
watch_setting='INFOPLIST_KEY_WKCompanionAppBundleIdentifier = com.onekey.prototype;'
if x.count(watch_setting)!=2: sys.exit('Watch target settings changed')
x=x.replace(watch_setting,watch_setting+' INFOPLIST_KEY_WKRunsIndependentlyOfCompanionApp = YES;')
if x.count('CURRENT_PROJECT_VERSION = 3; MARKETING_VERSION = 0.3.0;')!=4: sys.exit('Unexpected version')
x=x.replace('CURRENT_PROJECT_VERSION = 3; MARKETING_VERSION = 0.3.0;','CURRENT_PROJECT_VERSION = 4; MARKETING_VERSION = 0.4.0;')
for f,s in ((phone,p),(watch,w),(project,x)): f.write_text(s)
print('Integrated shared adapters in iOS + watchOS, routed iPhone QR through QRAdapter')
