#!/usr/bin/env python3
"""Generate explicit native targets; no remote dependency, signing identity or activation."""
from pathlib import Path
from hashlib import sha1
import argparse,re,os
from xml.sax.saxutils import escape
root=Path(__file__).resolve().parents[1]
parser=argparse.ArgumentParser(description=__doc__);parser.add_argument('--bundle-id');parser.add_argument('--project-path');args=parser.parse_args()
chosen_bundle=args.bundle_id
chosen_team=os.environ.get('DEVELOPMENT_TEAM','')
local=root/'Native/Signing/LocalSigning.xcconfig'
if local.exists():
 local_text=local.read_text()
 team_matches=re.findall(r'^\s*DEVELOPMENT_TEAM\s*=\s*([A-Za-z0-9]+)\s*(?://.*)?$',local_text,re.M)
 if len(team_matches)==1: chosen_team=team_matches[0]
 if chosen_bundle is None:
  matches=re.findall(r'^\s*STILL_BUNDLE_ID\s*=\s*([A-Za-z0-9.-]+)\s*(?://.*)?$',local_text,re.M)
  if len(matches)!=1:raise SystemExit('LocalSigning.xcconfig needs exactly one literal STILL_BUNDLE_ID assignment.')
  chosen_bundle=matches[0]
if chosen_bundle is None: chosen_bundle='dev.openbrick.still'
if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+',chosen_bundle):raise SystemExit('Invalid bundle identifier')
project=Path(args.project_path).resolve() if args.project_path else root/'Native/Still.xcodeproj'
if project.parent != root/'Native': raise SystemExit('The generated project must be directly inside Native so source paths stay valid.')
project.mkdir(parents=True,exist_ok=True)
native_root=project.parent
# The checked-in manifest and Bloom binary ship by default (their endpoints are .invalid placeholders the
# app refuses). Set STILL_URL_DATA_PATH to another dataset, or to an empty string to bundle none.
url_data_value=os.environ.get('STILL_URL_DATA_PATH', str(root/'Native/URLData'))
url_data_root=Path(url_data_value).resolve() if url_data_value else None
phone_info_path=Path(os.environ.get('STILL_PHONE_INFO_PLIST', str(root/'Native/Signing/PhoneHost-Info.plist'))).resolve()
def native_relative(path):
 return Path(os.path.relpath(path, native_root)).as_posix()
def write_if_changed(path,content):
 if not path.exists() or path.read_text()!=content:path.write_text(content)
def i(s): return sha1(s.encode()).hexdigest()[:24].upper()
def q(s): return '"'+s.replace('\\','\\\\').replace('"','\\"')+'"'
objects=[]
def obj(name,body): objects.append(f'{i(name)} = {{ {body} }};'); return i(name)
refs=[]
file_refs={}
def files(target,paths):
 builds=[]
 for p in paths:
  name=str(p.relative_to(root))
  if name not in file_refs:
   file_refs[name]=obj(name,f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {q("../"+name)}; sourceTree = SOURCE_ROOT;'); refs.append(file_refs[name])
  ref=file_refs[name]
  builds.append(obj('build'+target+name,f'isa = PBXBuildFile; fileRef = {ref};'))
 obj(target+'sources',f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(builds)},); runOnlyForDeploymentPostprocessing = 0;')
# The media tunnel's Darwin modules come from the repository's own Package.swift (local, no
# network). Only the phone-protection host and its .media-tunnel extension link them.
package_ref=obj('localpackage','isa = XCLocalSwiftPackageReference; relativePath = "..";')
def package_product(owner,name):
 dep=obj(owner+'pkg'+name,f'isa = XCSwiftPackageProductDependency; package = {package_ref}; productName = {name};')
 return dep,obj(owner+'pkgbuild'+name,f'isa = PBXBuildFile; productRef = {dep};')
files('app',sorted((root/'Sources/StillApp').rglob('*.swift')))
files('core',sorted((root/'Sources/StillCore').rglob('*.swift')))
app=obj('appproduct','isa = PBXFileReference; explicitFileType = wrapper.application; path = Still.app; sourceTree = BUILT_PRODUCTS_DIR;')
core=obj('coreproduct','isa = PBXFileReference; explicitFileType = wrapper.framework; path = StillCore.framework; sourceTree = BUILT_PRODUCTS_DIR;')
privacy=obj('privacy','isa = PBXFileReference; lastKnownFileType = text.xml; path = PrivacyInfo.xcprivacy; sourceTree = SOURCE_ROOT;')
resources=obj('resources','isa = PBXFileReference; lastKnownFileType = folder; path = ../Sources/StillCore/CategoryData; sourceTree = SOURCE_ROOT;')
assets=obj('assets','isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; sourceTree = SOURCE_ROOT;'); refs.append(assets)
# A half-second of silence, the Live Activity's alert sound at the start of strict hours (docs/LOCK-SCREEN.md, L2).
activity_silence=obj('activitysilence','isa = PBXFileReference; lastKnownFileType = file; path = Sounds/openbrick-silent.caf; sourceTree = SOURCE_ROOT;'); refs.append(activity_silence)
resbuild=[obj('resourcebuild'+str(j),f'isa = PBXBuildFile; fileRef = {ref};') for j,ref in enumerate([privacy,resources,assets])]
obj('appresources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(resbuild)},); runOnlyForDeploymentPostprocessing = 0;')
# Each bundle that runs its own code carries a privacy manifest naming the required-reason APIs its
# code (and linked packages) call. scripts/check-privacy-manifests.py keeps these honest.
def privacy_build(target,bundle):
 ref=obj('privacy-'+bundle,f'isa = PBXFileReference; lastKnownFileType = text.xml; path = {q("Privacy/"+bundle+"/PrivacyInfo.xcprivacy")}; sourceTree = SOURCE_ROOT;')
 if ref not in refs: refs.append(ref)
 return obj('privacy-build-'+target,f'isa = PBXBuildFile; fileRef = {ref};')
corebuild=obj('corelink',f'isa = PBXBuildFile; fileRef = {core};')
obj('appframeworks',f'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({corebuild},); runOnlyForDeploymentPostprocessing = 0;')
obj('coreframeworks','isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
# Protection products use separate schemes, so the normal simulator app stays extension-free.
extra_products=[]
extra_targets=[]
signing=obj('signing-config','isa = PBXFileReference; lastKnownFileType = text.xcconfig; path = Signing/Protection.xcconfig; sourceTree = SOURCE_ROOT;');refs.append(signing)
for key, folder, plist, entitlement, sourcepaths, producttype, filename, platforms, sdk in [
 ('macfilter','Mac','Mac/Info.plist','Mac/StillFilter.entitlements',[root/'Native/Adapters/SharedPolicySnapshot.swift',root/'Native/Adapters/Mac/StillFilterDataProvider.swift',root/'Native/Adapters/Mac/main.swift'],'system-extension',chosen_bundle+'.mac-filter.systemextension','macosx','macosx'),
 ('urlfilter','URLFilter','URLFilter/Info.plist','URLFilter/StillURLFilter.entitlements',[root/'Sources/StillCore/PIRServiceEndpoint.swift',root/'Native/Adapters/URLFilter/URLPrefilterArtifact.swift',root/'Native/Adapters/URLFilter/StillURLFilterControlProvider.swift'],'extensionkit-extension','StillURLFilter.appex','iphoneos iphonesimulator','iphoneos')]:
 files(key,sourcepaths)
 product=obj(key+'product',f'isa = PBXFileReference; explicitFileType = wrapper; path = {q(filename)}; sourceTree = BUILT_PRODUCTS_DIR;'); extra_products.append(product)
 links=[]
 if key=='macfilter': links=[obj(key+'corelink',f'isa = PBXBuildFile; fileRef = {core};')]
 obj(key+'frameworks',f'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({",".join(links)}); runOnlyForDeploymentPostprocessing = 0;')
 res=[privacy_build(key,'StillMacFilter' if key=='macfilter' else 'StillURLFilter')]
 if key=='macfilter': res.append(obj(key+'data',f'isa = PBXBuildFile; fileRef = {resources};'))
 else:
  for artifact in ['url-prefilter.json','prefilter.bin']:
   path=url_data_root/artifact if url_data_root else None
   if path and path.exists():
    ref=obj('url-data-'+artifact,f'isa = PBXFileReference; path = {q(native_relative(path))}; sourceTree = SOURCE_ROOT;');refs.append(ref);res.append(obj('url-data-build-'+artifact,f'isa = PBXBuildFile; fileRef = {ref};'))
 obj(key+'resources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(res)}); runOnlyForDeploymentPostprocessing = 0;')
 for mode in ['Debug','Release']:
  bundle='$(STILL_BUNDLE_ID).mac-filter' if key=='macfilter' else '$(STILL_PHONE_BUNDLE_ID).url-filter'
  extension_name=filename.removesuffix('.systemextension').removesuffix('.appex')
  setting=f'PRODUCT_BUNDLE_IDENTIFIER = {q(bundle)}; PRODUCT_NAME = {q(extension_name)}; PRODUCT_MODULE_NAME = StillNativeFilter; INFOPLIST_FILE = Adapters/{plist}; CODE_SIGN_ENTITLEMENTS = Adapters/{entitlement}; SUPPORTED_PLATFORMS = {q(platforms)}; SDKROOT = {sdk}; MACOSX_DEPLOYMENT_TARGET = 26.0; IPHONEOS_DEPLOYMENT_TARGET = 26.0; SKIP_INSTALL = YES; SWIFT_VERSION = 5.0;'
  if key=='macfilter': setting=setting.replace('CODE_SIGN_ENTITLEMENTS = Adapters/Mac/StillFilter.entitlements;', 'CODE_SIGN_ENTITLEMENTS = "$(STILL_MAC_FILTER_ENTITLEMENTS)";')
  profile='STILL_MAC_FILTER_PROFILE' if key=='macfilter' else 'STILL_URL_FILTER_PROFILE'
  identity='STILL_MAC_SIGN_IDENTITY' if key=='macfilter' else 'STILL_PHONE_SIGN_IDENTITY'
  setting+=f' PROVISIONING_PROFILE_SPECIFIER = "$({profile})"; CODE_SIGN_IDENTITY = "$({identity})";'
  obj(key+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {setting} }}; name = {mode};')
 obj(key+'config',f'isa = XCConfigurationList; buildConfigurations = ({i(key+"Debug")},{i(key+"Release")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
 deps=f'{i("coredependency")},' if key=='macfilter' else ''
 obj(key+'target',f'isa = PBXNativeTarget; buildConfigurationList = {i(key+"config")}; buildPhases = ({i(key+"sources")},{i(key+"frameworks")},{i(key+"resources")},); buildRules = (); dependencies = ({deps}); name = {"StillMacFilter" if key=="macfilter" else "StillURLFilter"}; productName = {key}; productReference = {product}; productType = "com.apple.product-type.{producttype}";')
 extra_targets.append(i(key+'target'))
 # Separate app product embeds only its platform extension.
 host=key+'host';files(host,sorted((root/'Sources/StillApp').rglob('*.swift')))
 hostproduct=obj(host+'product',f'isa = PBXFileReference; explicitFileType = wrapper.application; path = {q("StillMacProtection.app" if key=="macfilter" else "StillPhoneProtection.app")}; sourceTree = BUILT_PRODUCTS_DIR;');extra_products.append(hostproduct)
 link=obj(host+'corelink',f'isa = PBXBuildFile; fileRef = {core};')
 host_links=[link]; host_packages=[]
 if key=='urlfilter':
  for name in ['StillPacketTunnel','StillCertificates']:
   dep,build=package_product(host,name); host_packages.append(dep); host_links.append(build)
 obj(host+'frameworks',f'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({",".join(host_links)},); runOnlyForDeploymentPostprocessing = 0;')
 embed=obj(host+'embedbuild',f'isa = PBXBuildFile; fileRef = {product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
 destination='$(CONTENTS_FOLDER_PATH)/Library/SystemExtensions' if key=='macfilter' else '$(CONTENTS_FOLDER_PATH)/Extensions'
 obj(host+'embed',f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = {q(destination)}; dstSubfolderSpec = 16; files = ({embed},); name = "Embed protection extension"; runOnlyForDeploymentPostprocessing = 0;')
 # The phone host also embeds the DeviceActivity monitor, a classic app extension, into PlugIns.
 if key=='urlfilter':
  obj(host+'embedmonitor',f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; files = ({i("monitorembedbuild")},{i("mediatunnelembedbuild")},{i("shieldconfigurationembedbuild")},{i("shieldactionembedbuild")},{i("lockscreenembedbuild")},{i("controlsembedbuild")},); name = "Embed app extensions"; runOnlyForDeploymentPostprocessing = 0;')
 obj(host+'dependency',f'isa = PBXTargetDependency; target = {i(key+"target")};')
 for mode in ['Debug','Release']:
  app_icon='AppIcon' if key=='macfilter' else 'ShieldAppIcon'
  display_name='OpenBrick'
  host_bundle='$(STILL_BUNDLE_ID)' if key=='macfilter' else '$(STILL_PHONE_BUNDLE_ID)'
  host_ent='Mac/StillHost.entitlements' if key=='macfilter' else 'URLFilter/StillHost.entitlements'
  # The phone app starts and schedules the lock screen's Live Activity (docs/LOCK-SCREEN.md).
  live_activities='INFOPLIST_KEY_NSSupportsLiveActivities = YES; ' if key=='urlfilter' else ''
  group='INFOPLIST_KEY_StillAppGroupIdentifier = "$(STILL_APP_GROUP)"; INFOPLIST_KEY_NSSystemExtensionUsageDescription = "OpenBrick uses a local socket filter to block selected categories. Enable only after reviewing coverage and recovery.";' if key=='macfilter' else 'INFOPLIST_KEY_NFCReaderUsageDescription = "OpenBrick uses your paired NFC key to unlock protection actions."; INFOPLIST_KEY_NSCameraUsageDescription = "OpenBrick uses the camera to check your key. No photo is kept, and nothing it sees leaves this device.";'
  conditions='$(inherited) STILL_PROTECTION_BUILD' + ('' if key=='macfilter' else ' STILL_MEDIA_TUNNEL')
  setting=f'PRODUCT_BUNDLE_IDENTIFIER = {q(host_bundle)}; PRODUCT_NAME = {q("StillMacProtection" if key=="macfilter" else "StillPhoneProtection")}; ASSETCATALOG_COMPILER_APPICON_NAME = {app_icon}; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_CFBundleDisplayName = {q(display_name)}; INFOPLIST_KEY_UILaunchScreen_Generation = YES; {live_activities}CODE_SIGN_ENTITLEMENTS = Adapters/{host_ent}; SUPPORTED_PLATFORMS = {q(platforms)}; SDKROOT = {sdk}; MACOSX_DEPLOYMENT_TARGET = 26.0; IPHONEOS_DEPLOYMENT_TARGET = 26.0; SWIFT_ACTIVE_COMPILATION_CONDITIONS = {q(conditions)}; {group} TARGETED_DEVICE_FAMILY = "1,2";'
  if key=='macfilter':
   setting=setting.replace('GENERATE_INFOPLIST_FILE = YES;', 'GENERATE_INFOPLIST_FILE = NO; INFOPLIST_FILE = Signing/MacHost-Info.plist;')
   setting=setting.replace('CODE_SIGN_ENTITLEMENTS = Adapters/Mac/StillHost.entitlements;', 'CODE_SIGN_ENTITLEMENTS = "$(STILL_MAC_HOST_ENTITLEMENTS)";')
  else:
   # Apple requires a static NSPIRConfiguration in the URL-filter host app. Xcode merges this
   # file with the generated keys; prepare-url-data.py writes it from the staged manifest.
   setting=setting.replace('GENERATE_INFOPLIST_FILE = YES;', f'GENERATE_INFOPLIST_FILE = YES; INFOPLIST_FILE = {q(native_relative(phone_info_path))};')
  profile='STILL_MAC_HOST_PROFILE' if key=='macfilter' else 'STILL_PHONE_HOST_PROFILE'
  identity='STILL_MAC_SIGN_IDENTITY' if key=='macfilter' else 'STILL_PHONE_SIGN_IDENTITY'
  setting+=f' PROVISIONING_PROFILE_SPECIFIER = "$({profile})"; CODE_SIGN_IDENTITY = "$({identity})";'
  obj(host+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {setting} }}; name = {mode};')
 obj(host+'config',f'isa = XCConfigurationList; buildConfigurations = ({i(host+"Debug")},{i(host+"Release")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
 host_extra_dep=(','+i('monitorhostdependency')+','+i('mediatunnelhostdependency')+','+i('shieldconfigurationhostdependency')+','+i('shieldactionhostdependency')+','+i('lockscreenhostdependency')+','+i('controlshostdependency') if key=='urlfilter' else '')
 host_package_list=f' packageProductDependencies = ({",".join(host_packages)},);' if host_packages else ''
 host_extra_embed=(','+i(host+'embedmonitor') if key=='urlfilter' else '')
 host_resources='appresources'
 if key=='urlfilter':
  # The phone host links the packet-tunnel packages, so its manifest differs from the plain app's.
  phone_res=[privacy_build(host,'StillPhoneProtection')]+[obj(host+'resourcebuild'+str(j),f'isa = PBXBuildFile; fileRef = {ref};') for j,ref in enumerate([resources,assets,activity_silence])]
  obj(host+'resources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(phone_res)},); runOnlyForDeploymentPostprocessing = 0;')
  host_resources=host+'resources'
 obj(host+'target',f'isa = PBXNativeTarget; buildConfigurationList = {i(host+"config")}; buildPhases = ({i(host+"sources")},{i(host+"frameworks")},{i(host_resources)},{i(host+"embed")}{host_extra_embed},); buildRules = (); dependencies = ({i("coredependency")},{i(host+"dependency")}{host_extra_dep},); name = {"StillMacProtection" if key=="macfilter" else "StillPhoneProtection"}; productName = {host}; productReference = {hostproduct}; productType = "com.apple.product-type.application";{host_package_list}')
 extra_targets.append(i(host+'target'))

# Second app extension for the phone: the DeviceActivity monitor (classic app-extension) (Screen Time lock-down,
# plan layer c). It is embedded into the StillPhoneProtection host alongside StillURLFilter.appex.
# The shared App-Group ledger model (Lockdown.swift) is compiled directly into this module so the
# extension does not need to link StillCore; it imports only system frameworks.
files('monitor',[root/'Native/Adapters/ActivityMonitor/StillActivityMonitor.swift',root/'Sources/StillCore/Lockdown.swift',
                 root/'Sources/StillPacketTunnel/MediaTunnelContract.swift',
                 # F4: the tighten rules and the stores they drive, shared with the app.
                 root/'Sources/StillCore/Tighten.swift',root/'Sources/StillApp/TightenShield.swift',
                 # F5: the monitor records when it locks the media apps again.
                 root/'Sources/StillCore/MediaRelockLog.swift',
                 # The key-opened window for deleting apps, read by every store writer above.
                 root/'Sources/StillCore/AppDeletionWindow.swift',root/'Sources/StillApp/AppDeletionShield.swift'])
monitor_product=obj('monitorproduct',f'isa = PBXFileReference; explicitFileType = wrapper.app-extension; path = {q("StillActivityMonitor.appex")}; sourceTree = BUILT_PRODUCTS_DIR;');extra_products.append(monitor_product)
obj('monitorframeworks','isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
obj('monitorresources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({privacy_build("monitor","StillActivityMonitor")},); runOnlyForDeploymentPostprocessing = 0;')
for mode in ['Debug','Release']:
 setting='PRODUCT_BUNDLE_IDENTIFIER = "$(STILL_PHONE_BUNDLE_ID).activity-monitor"; PRODUCT_NAME = StillActivityMonitor; PRODUCT_MODULE_NAME = StillActivityMonitor; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) STILL_ACTIVITY_MONITOR"; INFOPLIST_FILE = Adapters/ActivityMonitor/Info.plist; CODE_SIGN_ENTITLEMENTS = Adapters/ActivityMonitor/StillActivityMonitor.entitlements; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 26.0; SKIP_INSTALL = YES; SWIFT_VERSION = 5.0; PROVISIONING_PROFILE_SPECIFIER = "$(STILL_URL_FILTER_PROFILE)"; CODE_SIGN_IDENTITY = "$(STILL_PHONE_SIGN_IDENTITY)";'
 obj('monitor'+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {setting} }}; name = {mode};')
obj('monitorconfig',f'isa = XCConfigurationList; buildConfigurations = ({i("monitorDebug")},{i("monitorRelease")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
obj('monitortarget',f'isa = PBXNativeTarget; buildConfigurationList = {i("monitorconfig")}; buildPhases = ({i("monitorsources")},{i("monitorframeworks")},{i("monitorresources")},); buildRules = (); dependencies = (); name = StillActivityMonitor; productName = monitor; productReference = {monitor_product}; productType = "com.apple.product-type.app-extension";')
extra_targets.append(i('monitortarget'))
obj('monitorembedbuild',f'isa = PBXBuildFile; fileRef = {monitor_product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
obj('monitorhostdependency',f'isa = PBXTargetDependency; target = {i("monitortarget")};')

# F1, the moment-of-choice shield (docs/PRODUCT-ROADMAP.md): a ShieldConfiguration extension that
# draws OpenBrick's shield and a ShieldAction extension whose only answer is Close. Embedded in
# StillPhoneProtection and in Crossed, beside the monitor. Like the monitor, the configuration
# extension compiles the StillCore files it shares with the app instead of linking StillCore:
# MomentOfChoiceShield.swift for the reason and the count, Lockdown.swift to tell a media-gate
# shield from a lock-down one.
for key,name,folder,sources in [
 ('shieldconfiguration','StillShieldConfiguration','ShieldConfiguration',[root/'Native/Adapters/ShieldConfiguration/StillShieldConfiguration.swift',root/'Sources/StillCore/MomentOfChoiceShield.swift',root/'Sources/StillCore/Lockdown.swift']),
 ('shieldaction','StillShieldAction','ShieldAction',[root/'Native/Adapters/ShieldAction/StillShieldAction.swift'])]:
 files(key,sources)
 product=obj(key+'product',f'isa = PBXFileReference; explicitFileType = wrapper.app-extension; path = {q(name+".appex")}; sourceTree = BUILT_PRODUCTS_DIR;');extra_products.append(product)
 obj(key+'frameworks','isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
 obj(key+'resources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({privacy_build(key,name)},); runOnlyForDeploymentPostprocessing = 0;')
 suffix='shield-configuration' if key=='shieldconfiguration' else 'shield-action'
 profile='STILL_SHIELD_CONFIGURATION_PROFILE' if key=='shieldconfiguration' else 'STILL_SHIELD_ACTION_PROFILE'
 for mode in ['Debug','Release']:
  setting=f'PRODUCT_BUNDLE_IDENTIFIER = "$(STILL_PHONE_BUNDLE_ID).{suffix}"; PRODUCT_NAME = {name}; PRODUCT_MODULE_NAME = {name}; INFOPLIST_FILE = Adapters/{folder}/Info.plist; CODE_SIGN_ENTITLEMENTS = Adapters/{folder}/{name}.entitlements; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 26.0; SKIP_INSTALL = YES; SWIFT_VERSION = 5.0; PROVISIONING_PROFILE_SPECIFIER = "$({profile})"; CODE_SIGN_IDENTITY = "$(STILL_PHONE_SIGN_IDENTITY)";'
  obj(key+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {setting} }}; name = {mode};')
 obj(key+'config',f'isa = XCConfigurationList; buildConfigurations = ({i(key+"Debug")},{i(key+"Release")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
 obj(key+'target',f'isa = PBXNativeTarget; buildConfigurationList = {i(key+"config")}; buildPhases = ({i(key+"sources")},{i(key+"frameworks")},{i(key+"resources")},); buildRules = (); dependencies = (); name = {name}; productName = {key}; productReference = {product}; productType = "com.apple.product-type.app-extension";')
 extra_targets.append(i(key+'target'))
 obj(key+'embedbuild',f'isa = PBXBuildFile; fileRef = {product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
 obj(key+'hostdependency',f'isa = PBXTargetDependency; target = {i(key+"target")};')
 # Crossed embeds its own copy of the product, so it needs its own build file and dependency.
 obj('storehost'+key+'embedbuild',f'isa = PBXBuildFile; fileRef = {product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
 obj('storehost'+key+'dependency',f'isa = PBXTargetDependency; target = {i(key+"target")};')

# The .media-tunnel packet tunnel (M1 spikes, development only), embedded only in
# StillPhoneProtection. Not in Crossed: the App Store v1 build has no Network Extension.
# STILL_STUDENT_MODEL_DIR may point at a folder of compiled .mlmodelc bundles for spike S4; the
# models are never committed.
files('mediatunnel',[root/'Native/Adapters/MediaTunnel/MediaTunnelProvider.swift'])
tunnel_product=obj('mediatunnelproduct',f'isa = PBXFileReference; explicitFileType = wrapper.app-extension; path = {q("StillMediaTunnel.appex")}; sourceTree = BUILT_PRODUCTS_DIR;');extra_products.append(tunnel_product)
tunnel_dep,tunnel_build=package_product('mediatunnel','StillPacketTunnel')
obj('mediatunnelframeworks',f'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({tunnel_build},); runOnlyForDeploymentPostprocessing = 0;')
tunnel_res=[privacy_build('mediatunnel','StillMediaTunnel')]
model_value=os.environ.get('STILL_STUDENT_MODEL_DIR')
if model_value:
 for model in sorted(Path(model_value).resolve().glob('*.mlmodelc')):
  ref=obj('student-'+model.name,f'isa = PBXFileReference; lastKnownFileType = folder; path = {q(native_relative(model))}; sourceTree = SOURCE_ROOT;');refs.append(ref)
  tunnel_res.append(obj('student-build-'+model.name,f'isa = PBXBuildFile; fileRef = {ref};'))
obj('mediatunnelresources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(tunnel_res)}); runOnlyForDeploymentPostprocessing = 0;')
for mode in ['Debug','Release']:
 setting='PRODUCT_BUNDLE_IDENTIFIER = "$(STILL_PHONE_BUNDLE_ID).media-tunnel"; PRODUCT_NAME = StillMediaTunnel; PRODUCT_MODULE_NAME = StillMediaTunnel; INFOPLIST_FILE = Adapters/MediaTunnel/Info.plist; CODE_SIGN_ENTITLEMENTS = Adapters/MediaTunnel/StillMediaTunnel.entitlements; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 26.0; SKIP_INSTALL = YES; SWIFT_VERSION = 5.0; PROVISIONING_PROFILE_SPECIFIER = "$(STILL_MEDIA_TUNNEL_PROFILE)"; CODE_SIGN_IDENTITY = "$(STILL_PHONE_SIGN_IDENTITY)";'
 obj('mediatunnel'+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {setting} }}; name = {mode};')
obj('mediatunnelconfig',f'isa = XCConfigurationList; buildConfigurations = ({i("mediatunnelDebug")},{i("mediatunnelRelease")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
obj('mediatunneltarget',f'isa = PBXNativeTarget; buildConfigurationList = {i("mediatunnelconfig")}; buildPhases = ({i("mediatunnelsources")},{i("mediatunnelframeworks")},{i("mediatunnelresources")},); buildRules = (); dependencies = (); name = StillMediaTunnel; productName = mediatunnel; productReference = {tunnel_product}; productType = "com.apple.product-type.app-extension"; packageProductDependencies = ({tunnel_dep},);')
extra_targets.append(i('mediatunneltarget'))
obj('mediatunnelembedbuild',f'isa = PBXBuildFile; fileRef = {tunnel_product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
obj('mediatunnelhostdependency',f'isa = PBXTargetDependency; target = {i("mediatunneltarget")};')

# W3, lock screen presence (docs/LOCK-SCREEN.md): a WidgetKit extension with the Lock Screen and
# StandBy widget and the Live Activity, embedded in
# StillPhoneProtection and Crossed. App Groups only, no Family Controls: it reads the App Group through
# W2's read-only protection state model (ProtectionStateModel) and never writes. Like the monitor, it compiles the
# StillCore files it needs instead of linking StillCore, plus W4's brick-wall drawing (BrickWall.swift and
# BrickWallView.swift, STILL_BRICK_WALL_STANDALONE) and the design tokens (PresenceArt.swift is the one place that uses the art).
files('lockscreen',[root/'Native/Adapters/LockScreen/StillLockScreen.swift',root/'Native/Adapters/LockScreen/PresenceWidget.swift',
                    root/'Native/Adapters/LockScreen/PresenceArt.swift',
                    root/'Sources/StillCore/Lockdown.swift',root/'Sources/StillCore/Tighten.swift',
                    root/'Sources/StillCore/ProtectionState.swift',root/'Sources/StillCore/AppDeletionWindow.swift',
                    root/'Sources/StillCore/LockScreenPresence.swift',root/'Sources/StillCore/PresenceActivityPlan.swift',
                    root/'Native/Adapters/LockScreen/PresenceLiveActivity.swift',root/'Sources/StillApp/PresenceActivityAttributes.swift',
                    root/'Sources/StillCore/BrickWall.swift',
                    root/'Sources/StillApp/StillDesign.swift',root/'Sources/StillApp/BrickWallView.swift'])
lockscreen_product=obj('lockscreenproduct',f'isa = PBXFileReference; explicitFileType = wrapper.app-extension; path = {q("StillLockScreen.appex")}; sourceTree = BUILT_PRODUCTS_DIR;');extra_products.append(lockscreen_product)
obj('lockscreenframeworks','isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
obj('lockscreenresources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({privacy_build("lockscreen","StillLockScreen")},); runOnlyForDeploymentPostprocessing = 0;')
for mode in ['Debug','Release']:
 setting='PRODUCT_BUNDLE_IDENTIFIER = "$(STILL_PHONE_BUNDLE_ID).lock-screen"; PRODUCT_NAME = StillLockScreen; PRODUCT_MODULE_NAME = StillLockScreen; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) STILL_LOCK_SCREEN STILL_BRICK_WALL_STANDALONE"; INFOPLIST_FILE = Adapters/LockScreen/Info.plist; CODE_SIGN_ENTITLEMENTS = Adapters/LockScreen/StillLockScreen.entitlements; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 26.0; TARGETED_DEVICE_FAMILY = "1,2"; SKIP_INSTALL = YES; SWIFT_VERSION = 5.0; PROVISIONING_PROFILE_SPECIFIER = "$(STILL_LOCK_SCREEN_PROFILE)"; CODE_SIGN_IDENTITY = "$(STILL_PHONE_SIGN_IDENTITY)";'
 obj('lockscreen'+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {setting} }}; name = {mode};')
obj('lockscreenconfig',f'isa = XCConfigurationList; buildConfigurations = ({i("lockscreenDebug")},{i("lockscreenRelease")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
obj('lockscreentarget',f'isa = PBXNativeTarget; buildConfigurationList = {i("lockscreenconfig")}; buildPhases = ({i("lockscreensources")},{i("lockscreenframeworks")},{i("lockscreenresources")},); buildRules = (); dependencies = (); name = StillLockScreen; productName = lockscreen; productReference = {lockscreen_product}; productType = "com.apple.product-type.app-extension";')
extra_targets.append(i('lockscreentarget'))
obj('lockscreenembedbuild',f'isa = PBXBuildFile; fileRef = {lockscreen_product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
obj('lockscreenhostdependency',f'isa = PBXTargetDependency; target = {i("lockscreentarget")};')
obj('storehostlockscreenembedbuild',f'isa = PBXBuildFile; fileRef = {lockscreen_product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
obj('storehostlockscreendependency',f'isa = PBXTargetDependency; target = {i("lockscreentarget")};')

# W3, the Control Center control (docs/LOCK-SCREEN.md): "tighten now", which opens OpenBrick on the
# tighten sheet through OpenTightenIntent and W5's TightenEntry. Its own small widget extension, embedded
# only in StillPhoneProtection: Crossed (App Store v1) compiles TightenEntry's delivery out, so a control
# there would do nothing. No App Group, no Family Controls: it reads and writes nothing.
files('controls',[root/'Native/Adapters/Controls/StillControls.swift',root/'Sources/StillApp/OpenTightenIntent.swift'])
controls_product=obj('controlsproduct',f'isa = PBXFileReference; explicitFileType = wrapper.app-extension; path = {q("StillControls.appex")}; sourceTree = BUILT_PRODUCTS_DIR;');extra_products.append(controls_product)
obj('controlsframeworks','isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;')
obj('controlsresources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({privacy_build("controls","StillControls")},); runOnlyForDeploymentPostprocessing = 0;')
for mode in ['Debug','Release']:
 setting='PRODUCT_BUNDLE_IDENTIFIER = "$(STILL_PHONE_BUNDLE_ID).controls"; PRODUCT_NAME = StillControls; PRODUCT_MODULE_NAME = StillControls; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) STILL_CONTROLS"; INFOPLIST_FILE = Adapters/Controls/Info.plist; CODE_SIGN_ENTITLEMENTS = Adapters/Controls/StillControls.entitlements; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 26.0; TARGETED_DEVICE_FAMILY = "1,2"; SKIP_INSTALL = YES; SWIFT_VERSION = 5.0; PROVISIONING_PROFILE_SPECIFIER = "$(STILL_CONTROLS_PROFILE)"; CODE_SIGN_IDENTITY = "$(STILL_PHONE_SIGN_IDENTITY)";'
 obj('controls'+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {setting} }}; name = {mode};')
obj('controlsconfig',f'isa = XCConfigurationList; buildConfigurations = ({i("controlsDebug")},{i("controlsRelease")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
obj('controlstarget',f'isa = PBXNativeTarget; buildConfigurationList = {i("controlsconfig")}; buildPhases = ({i("controlssources")},{i("controlsframeworks")},{i("controlsresources")},); buildRules = (); dependencies = (); name = StillControls; productName = controls; productReference = {controls_product}; productType = "com.apple.product-type.app-extension";')
extra_targets.append(i('controlstarget'))
obj('controlsembedbuild',f'isa = PBXBuildFile; fileRef = {controls_product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
obj('controlshostdependency',f'isa = PBXTargetDependency; target = {i("controlstarget")};')

# App Store v1 product (scheme Crossed): the Screen Time lock with the physical key.
# It embeds the DeviceActivity monitor and the two F1 shield extensions. There is no URL-filter
# extension, no Network Extension entitlement and no NSPIRConfiguration, and STILL_APP_STORE_V1
# switches the app's own network paths off. iPhone only.
files('storehost',sorted((root/'Sources/StillApp').rglob('*.swift')))
store_product=obj('storehostproduct','isa = PBXFileReference; explicitFileType = wrapper.application; path = Crossed.app; sourceTree = BUILT_PRODUCTS_DIR;');extra_products.append(store_product)
store_link=obj('storehostcorelink',f'isa = PBXBuildFile; fileRef = {core};')
obj('storehostframeworks',f'isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = ({store_link},); runOnlyForDeploymentPostprocessing = 0;')
# No CategoryData: v1 ships no blocklist. AppModel reports the missing pack and nothing in LockRoot reads it.
store_res=[obj('storehostresourcebuild'+str(j),f'isa = PBXBuildFile; fileRef = {ref};') for j,ref in enumerate([privacy,assets,activity_silence])]
obj('storehostresources',f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(store_res)},); runOnlyForDeploymentPostprocessing = 0;')
store_embed=obj('storehostembedbuild',f'isa = PBXBuildFile; fileRef = {monitor_product}; settings = {{ ATTRIBUTES = (RemoveHeadersOnCopy,); }};')
obj('storehostembedmonitor',f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 13; files = ({store_embed},{i("storehostshieldconfigurationembedbuild")},{i("storehostshieldactionembedbuild")},{i("storehostlockscreenembedbuild")},); name = "Embed app extensions"; runOnlyForDeploymentPostprocessing = 0;')
obj('storehostmonitordependency',f'isa = PBXTargetDependency; target = {i("monitortarget")};')
for mode in ['Debug','Release']:
 setting='PRODUCT_BUNDLE_IDENTIFIER = "$(STILL_PHONE_BUNDLE_ID)"; PRODUCT_NAME = Crossed; PRODUCT_MODULE_NAME = CrossedApp; ASSETCATALOG_COMPILER_APPICON_NAME = CrossedAppIcon; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_FILE = "Signing/AppStore-Info.plist"; INFOPLIST_KEY_CFBundleDisplayName = OpenBrick; INFOPLIST_KEY_LSApplicationCategoryType = "public.app-category.utilities"; INFOPLIST_KEY_UILaunchScreen_Generation = YES; INFOPLIST_KEY_UISupportedInterfaceOrientations = UIInterfaceOrientationPortrait; INFOPLIST_KEY_NSSupportsLiveActivities = YES; CODE_SIGN_ENTITLEMENTS = "Signing/AppStore-iOS.entitlements"; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 26.0; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) STILL_PROTECTION_BUILD STILL_APP_STORE_V1"; TARGETED_DEVICE_FAMILY = 1; PROVISIONING_PROFILE_SPECIFIER = "$(STILL_PHONE_HOST_PROFILE)"; CODE_SIGN_IDENTITY = "$(STILL_PHONE_SIGN_IDENTITY)";'
 obj('storehost'+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {setting} }}; name = {mode};')
obj('storehostconfig',f'isa = XCConfigurationList; buildConfigurations = ({i("storehostDebug")},{i("storehostRelease")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
obj('storehosttarget',f'isa = PBXNativeTarget; buildConfigurationList = {i("storehostconfig")}; buildPhases = ({i("storehostsources")},{i("storehostframeworks")},{i("storehostresources")},{i("storehostembedmonitor")},); buildRules = (); dependencies = ({i("coredependency")},{i("storehostmonitordependency")},{i("storehostshieldconfigurationdependency")},{i("storehostshieldactiondependency")},{i("storehostlockscreendependency")},); name = Crossed; productName = Crossed; productReference = {store_product}; productType = "com.apple.product-type.application";')
extra_targets.append(i('storehosttarget'))

products=obj('products',f'isa = PBXGroup; children = ({app},{core},{",".join(extra_products)},); name = Products; sourceTree = "<group>";')
obj('group',f'isa = PBXGroup; children = ({",".join(refs+[privacy,resources,products])},); sourceTree = "<group>";')
common='CLANG_ENABLE_MODULES = YES; SWIFT_VERSION = 5.0; MACOSX_DEPLOYMENT_TARGET = 14.0; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator macosx";'
for mode in ['Debug','Release']:
 # STILL_DEVELOPER_TOOLS: developer and spike screens (and the component gallery) exist only in Debug builds.
 development = 'SWIFT_ACTIVE_COMPILATION_CONDITIONS = "STILL_LOCAL_PIR_DEVELOPMENT STILL_DEVELOPER_TOOLS";' if mode == 'Debug' else ''
 obj('project'+mode,f'isa = XCBuildConfiguration; baseConfigurationReference = {signing}; buildSettings = {{ {common} {development} }}; name = {mode};')
 settings={
 'app':'"CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]" = Signing/Still-iOS.entitlements; "CODE_SIGN_ENTITLEMENTS[sdk=iphonesimulator*]" = Signing/Still-iOS.entitlements; PRODUCT_BUNDLE_IDENTIFIER = "$(STILL_BUNDLE_ID)"; PRODUCT_NAME = Still; ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_CFBundleDisplayName = OpenBrick; INFOPLIST_KEY_LSApplicationCategoryType = "public.app-category.lifestyle"; INFOPLIST_KEY_UILaunchScreen_Generation = YES; TARGETED_DEVICE_FAMILY = "1,2"; SUPPORTS_MACCATALYST = NO; ENABLE_APP_SANDBOX = NO;',
 'core':'PRODUCT_BUNDLE_IDENTIFIER = "$(STILL_BUNDLE_ID).core"; PRODUCT_NAME = StillCore; GENERATE_INFOPLIST_FILE = YES; MACH_O_TYPE = staticlib; DEFINES_MODULE = YES; SKIP_INSTALL = YES;'
 }
 for name,setting in settings.items(): obj(name+mode,f'isa = XCBuildConfiguration; buildSettings = {{ {setting} }}; name = {mode};')
for owner in ['project','app','core']:
 obj(owner+'config',f'isa = XCConfigurationList; buildConfigurations = ({i(owner+"Debug")},{i(owner+"Release")},); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
obj('coreproxy',f'isa = PBXContainerItemProxy; containerPortal = {i("project")}; proxyType = 1; remoteGlobalIDString = {i("coretarget")}; remoteInfo = StillCore;')
obj('coredependency',f'isa = PBXTargetDependency; target = {i("coretarget")}; targetProxy = {i("coreproxy")};')
obj('coretarget',f'isa = PBXNativeTarget; buildConfigurationList = {i("coreconfig")}; buildPhases = ({i("coresources")},{i("coreframeworks")},); buildRules = (); dependencies = (); name = StillCore; productName = StillCore; productReference = {core}; productType = "com.apple.product-type.framework";')
obj('apptarget',f'isa = PBXNativeTarget; buildConfigurationList = {i("appconfig")}; buildPhases = ({i("appsources")},{i("appframeworks")},{i("appresources")},); buildRules = (); dependencies = ({i("coredependency")},); name = Still; productName = Still; productReference = {app}; productType = "com.apple.product-type.application";')
team_attr = f'DevelopmentTeam = {chosen_team}; ' if chosen_team else ''
target_attributes = ' '.join(f'{i(key)} = {{ {team_attr}ProvisioningStyle = Automatic; ' + ('SystemCapabilities = { com.apple.FamilyControls = { enabled = 1; }; }; ' if key in ['apptarget', 'urlfilterhosttarget', 'monitortarget', 'shieldconfigurationtarget', 'shieldactiontarget', 'storehosttarget'] else '') + '};' for key in ['apptarget', 'coretarget', 'macfiltertarget', 'macfilterhosttarget', 'urlfiltertarget', 'urlfilterhosttarget', 'monitortarget', 'shieldconfigurationtarget', 'shieldactiontarget', 'mediatunneltarget', 'lockscreentarget', 'controlstarget', 'storehosttarget'])
obj('project',f'isa = PBXProject; attributes = {{ BuildIndependentTargetsInParallel = YES; LastUpgradeCheck = 2710; TargetAttributes = {{ {target_attributes} }}; }}; buildConfigurationList = {i("projectconfig")}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; hasScannedForEncodings = 0; knownRegions = (en, Base,); mainGroup = {i("group")}; packageReferences = ({package_ref},); productRefGroup = {products}; projectDirPath = ""; projectRoot = ""; targets = ({i("apptarget")},{i("coretarget")},{",".join(extra_targets)},);')
write_if_changed(project/'project.pbxproj', '// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 60; objects = {\n'+'\n'.join(objects)+'\n}; rootObject = '+i('project')+'; }\n')
schemes=project/'xcshareddata/xcschemes'; schemes.mkdir(parents=True,exist_ok=True)
container=escape(project.name, {'"': '&quot;'})
ref=f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{i("apptarget")}" BuildableName="Still.app" BlueprintName="Still" ReferencedContainer="container:{container}"/>'
write_if_changed(schemes/'Still.xcscheme', f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2710" version="1.3"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref}</BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="NO"><BuildableProductRunnable runnableDebuggingMode="0">{ref}</BuildableProductRunnable></LaunchAction><ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref}</BuildableProductRunnable></ProfileAction><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>''')
print(project)

for key,name,buildable in [('macfilterhost','StillMacProtection','StillMacProtection.app'),('urlfilterhost','StillPhoneProtection','StillPhoneProtection.app'),('storehost','Crossed','Crossed.app')]:
 reference=f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{i(key+"target")}" BuildableName="{buildable}" BlueprintName="{name}" ReferencedContainer="container:{container}"/>'
 write_if_changed(schemes/(name+'.xcscheme'), f'<?xml version="1.0" encoding="UTF-8"?><Scheme version="1.3"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForRunning="YES" buildForArchiving="YES" buildForAnalyzing="YES">{reference}</BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB"><BuildableProductRunnable runnableDebuggingMode="0">{reference}</BuildableProductRunnable></LaunchAction><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>')
