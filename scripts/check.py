"""Offline integrity checks. Native suites still need Xcode and Gradle."""
import pathlib, plistlib, re, xml.etree.ElementTree as ET
root = pathlib.Path(__file__).resolve().parents[1]
def read(name):
    return next(root.rglob(name)).read_text()
for path in root.rglob('*'):
    if any(part in ('.git','.gradle','build','DerivedData') for part in path.parts): continue
    if path.suffix in ('.swift','.kt','.kts','.pbxproj','.yml'):
        assert not re.search(r'^(<<<<<<< |>>>>>>> |=======($| ))',path.read_text(),re.M),path
    if path.suffix == '.xml': ET.parse(path)
assert plistlib.loads(read('AncsBridge.entitlements').encode())['com.apple.developer.healthkit']
assert plistlib.loads(read('Info-Generated.plist').encode())['NSHealthUpdateUsageDescription']
# The extension reads a single status file. Both plists and both provisioning
# entitlements must expand to the same App Group for any local bundle ID.
group = 'group.$(WEARBRIDGE_BUNDLE_ID)'
for target, info in [('AncsBridge', 'Info-Generated.plist'), ('WatchStatus', 'Info.plist')]:
    folder = root / 'ios-app' / target
    assert plistlib.loads((folder / info).read_bytes())['WearBridgeWidgetGroup'] == group
    entitlements = plistlib.loads((folder / f'{target}.entitlements').read_bytes())
    assert entitlements['com.apple.security.application-groups'] == [group]
    assert read('project.pbxproj').count(f'CODE_SIGN_ENTITLEMENTS = {target}/{target}.entitlements;') == 2
    assert f'CODE_SIGN_ENTITLEMENTS: {target}/{target}.entitlements' in read('project.yml')

android = '{http://schemas.android.com/apk/res/android}'
manifest = ET.parse(root / 'wearos-app/app/src/main/AndroidManifest.xml')
services = {s.get(android + 'name'): s for s in manifest.findall('application/service')}
for kind, names in [('Tile', ['Camera', 'FindPhone', 'DeviceStatus', 'Tools', 'Health', 'Sleep']),
                    ('Complication', ['Camera', 'FindPhone', 'Battery', 'Connection', 'Sync', 'Tools', 'Health'])]:
    for name in names:
        package = 'health' if name in ('Health', 'Sleep') else 'tools'
        service = services[f'.{package}.{name}{kind}Service']
        assert service.get(android + 'exported') == 'true'
        assert service.get(android + 'permission') == f'com.google.android.wearable.permission.BIND_{kind.upper()}_PROVIDER'
        if kind == 'Complication':
            metadata = {m.get(android + 'name'): m.get(android + 'value') for m in service.findall('meta-data')}
            assert metadata['android.support.wearable.complications.SUPPORTED_TYPES'] == 'SHORT_TEXT'
            assert metadata['android.support.wearable.complications.UPDATE_PERIOD_SECONDS'] == ('300' if name in ('Battery', 'Connection', 'Health') else '0')
for key,tag in [('steps',2),('floors',9),('distanceCm',10)]:
    cls=key[0].upper()+key[1:]
    assert f'TYPE_{key.upper()} = {tag}\n' in read('HealthTlv.kt')
    assert f'case {key} = {tag}\n' in read('HealthTLV.swift')
    assert f'is {cls} -> ByteWriter(28)' in read('HealthTlv.kt')
    assert f'writer.write{cls}(' in read('HealthSyncManager.swift')
    assert f'func write{cls}(' in read('HealthKitWriter.swift')
    assert f'HealthRecordMapper.{key}(' in read('HealthServicesCollector.kt')
    assert f'record(&w, type: {tag}, id: 7)' in read('HealthTLVTests.swift')
assert 'TYPE_DETECTED_SLEEP = 11' in read('HealthTlv.kt')
assert 'case detectedSleep = 11' in read('HealthTLV.swift')
assert 'writer.writeDetectedSleep(' in read('HealthSyncManager.swift')
assert 'HKCategoryValueSleepAnalysis.asleepUnspecified' in read('HealthKitWriter.swift')
for path in (root/'ios-app').rglob('*.swift'):
    if 'DerivedData' not in path.parts: assert path.name+' in Sources' in read('project.pbxproj'),path
print('Static checks passed for XML, HealthKit metadata, widgets, Tiles, complications, Xcode sources, merge markers and activity record mappings.')
