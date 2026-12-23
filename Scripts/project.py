from pathlib import Path
import hashlib,json
def uid(s):return hashlib.sha1(s.encode()).hexdigest()[:24].upper()
objects={}
def obj(key,isa,**values):
 objects[uid(key)]=dict(isa=isa,**values)
 return uid(key)
def ref(name,typ):
 return obj(name,'PBXFileReference',path=name,sourceTree='<group>',lastKnownFileType=typ)
def file(name,**kw):
 return obj('build'+name,'PBXBuildFile',fileRef=uid(name),**kw)
src=[str(p) for p in sorted(Path('Sources').rglob('*.swift'))]
src.append('Sources/Native/Shares.m')
res=['Resources/Localizable.xcstrings','Resources/InfoPlist.xcstrings','Resources/libsmb2-LICENSE.txt','Resources/AppIcon.icon','Resources/DockOnce-D2Template.png','Resources/DockOnce-D2Template@2x.png','Resources/Sparkle-LICENSE.txt']
smb='Vendor/libsmb2.dylib'
fw='Vendor/Sparkle.xcframework'
prod=obj('app','PBXFileReference',explicitFileType='wrapper.application',path='DockOnce.app',sourceTree='BUILT_PRODUCTS_DIR')
group=obj('main','PBXGroup',children=[ref(f,'sourcecode.c.objc' if f.endswith('.m') else 'sourcecode.swift') for f in src]+[ref('Sources/Native/Shares.h','sourcecode.c.h')]+[ref(f,'text.json.xcstrings' if f.endswith('.xcstrings') else 'folder.iconcomposer.icon' if f.endswith('.icon') else 'text' if f.endswith('txt') else 'image.png') for f in res]+[ref('Resources/Info.plist','text.plist.xml'),ref('Resources/DockOnce.entitlements','text.plist.entitlements'),ref(fw,'wrapper.xcframework'),ref(smb,'compiled.mach-o.dylib'),prod],sourceTree='<group>')
phases=[]
for key,files in [('Sources',src),('Resources',res),('Frameworks',[fw,smb])]:
 phases.append(obj(key,'PBX'+key+'BuildPhase',files=[file(f) for f in files],buildActionMask=2147483647,runOnlyForDeploymentPostprocessing=0))
embed=obj('embed','PBXBuildFile',fileRef=uid(fw),settings=dict(ATTRIBUTES=['CodeSignOnCopy','RemoveHeadersOnCopy']))
phases.append(obj('copy','PBXCopyFilesBuildPhase',name='Embed Frameworks',files=[embed,obj('embedSMB','PBXBuildFile',fileRef=uid(smb),settings=dict(ATTRIBUTES=['CodeSignOnCopy']))],buildActionMask=2147483647,dstPath='',dstSubfolderSpec=10,runOnlyForDeploymentPostprocessing=0))
for key in ['project','target']:
 configs=[]
 for name in ['Debug','Release']:
  b=dict(SDKROOT='macosx',MACOSX_DEPLOYMENT_TARGET='15.0',SWIFT_VERSION='6.0',SWIFT_TREAT_WARNINGS_AS_ERRORS='YES',ARCHS='arm64 x86_64',ONLY_ACTIVE_ARCH='NO',SWIFT_OPTIMIZATION_LEVEL='-Onone' if name=='Debug' else '-O',SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG' if name=='Debug' else '',ENABLE_USER_SCRIPT_SANDBOXING='YES',DEBUG_INFORMATION_FORMAT='dwarf-with-dsym',CLANG_ENABLE_MODULES='YES') if key=='project' else dict(ASSETCATALOG_COMPILER_APPICON_NAME='AppIcon',PRODUCT_NAME='DockOnce',PRODUCT_BUNDLE_IDENTIFIER='com.andreasvolz.DockOnce',DEVELOPMENT_TEAM='UY3CQ293MZ',CODE_SIGN_STYLE='Automatic',CODE_SIGN_ENTITLEMENTS='Resources/DockOnce.entitlements',ENABLE_HARDENED_RUNTIME='YES',INFOPLIST_FILE='Resources/Info.plist',LD_RUNPATH_SEARCH_PATHS='$(inherited) @executable_path/../Frameworks',HEADER_SEARCH_PATHS='$(PROJECT_DIR)/Vendor/MacSMBHeaders',LIBRARY_SEARCH_PATHS='$(PROJECT_DIR)/Vendor',MARKETING_VERSION='1.0.11',CURRENT_PROJECT_VERSION='55',CLANG_ENABLE_OBJC_ARC='YES',SWIFT_OBJC_BRIDGING_HEADER='Sources/Native/Shares.h')
  configs.append(obj(key+name,'XCBuildConfiguration',name=name,buildSettings=b))
 obj(key+'list','XCConfigurationList',buildConfigurations=configs,defaultConfigurationIsVisible=0,defaultConfigurationName='Release')
t=obj('target','PBXNativeTarget',buildConfigurationList=uid('targetlist'),buildPhases=phases,buildRules=[],dependencies=[],name='DockOnce',productName='DockOnce',productReference=prod,productType='com.apple.product-type.application')
root=obj('project','PBXProject',attributes=dict(BuildIndependentTargetsInParallel='YES'),buildConfigurationList=uid('projectlist'),compatibilityVersion='Xcode 14.0',developmentRegion='de',knownRegions=['de','en','Base'],mainGroup=group,projectDirPath='',projectRoot='',targets=[t])
def strings(v):return {k:strings(x) for k,x in v.items()} if isinstance(v,dict) else [strings(x) for x in v] if isinstance(v,list) else str(v)
Path('DockOnce.xcodeproj/project.pbxproj').write_text(json.dumps(strings(dict(archiveVersion=1,classes={},objectVersion=56,objects=objects,rootObject=root)),indent=2))
