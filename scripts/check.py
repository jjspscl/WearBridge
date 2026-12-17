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
for key,tag in [('steps',2),('floors',9),('distanceCm',10)]:
    cls=key[0].upper()+key[1:]
    assert f'TYPE_{key.upper()} = {tag}\n' in read('HealthTlv.kt')
    assert f'case {key} = {tag}\n' in read('HealthTLV.swift')
    assert f'is {cls} -> ByteWriter(28)' in read('HealthTlv.kt')
    assert f'writer.write{cls}(' in read('HealthSyncManager.swift')
    assert f'func write{cls}(' in read('HealthKitWriter.swift')
    assert f'HealthRecordMapper.{key}(' in read('HealthServicesCollector.kt')
    assert f'record(&w, type: {tag}, id: 7)' in read('HealthTLVTests.swift')
for path in (root/'ios-app').rglob('*.swift'):
    if 'DerivedData' not in path.parts: assert path.name+' in Sources' in read('project.pbxproj'),path
print('Static checks passed for XML, HealthKit metadata, Xcode sources, merge markers and activity record mappings.')
