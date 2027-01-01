#!/usr/bin/env python3
import os
import hashlib
import json
import pathlib
import plistlib
import struct
import zlib

root = pathlib.Path(__file__).resolve().parents[1]
project = root / "RezkaLT.xcodeproj"
project.mkdir(exist_ok=True)
objects = {}

def identifier(name):
    return hashlib.sha256(name.encode()).hexdigest()[:24].upper()

def add(kind, key, **values):
    oid = identifier(key)
    objects[oid] = dict(isa=kind, **values)
    return oid

def icon():
    directory = root / "App/Assets.xcassets/AppIcon.appiconset"
    directory.mkdir(exist_ok=True, parents=True)
    metadata = dict(info=dict(author="xcode", version=1))
    (directory.parent / "Contents.json").write_text(json.dumps(metadata))
    metadata["images"] = [dict(filename="Icon.png", idiom="universal", platform="ios", size="1024x1024")]
    (directory / "Contents.json").write_text(json.dumps(metadata))
    def chunk(tag, content):
        return struct.pack(">I",len(content)) + tag + content + struct.pack(">I",zlib.crc32(tag+content))
    image = bytearray()
    for y in range(1024):
        image.append(0)
        for x in range(1024):
            edge = min(x - 414, 696 - x - abs(y-512)*1.74)
            ring = 26 - abs(((x-512)**2 + (y-512)**2)**0.5 - 315)
            weight = max(0,min(1,max(ring,edge)+0.5))
            v = int(10 + 242*weight)
            image.extend((v,v,v))
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR",struct.pack(">IIBBBBB",1024,1024,8,2,0,0,0)) + chunk(b"IDAT", zlib.compress(image,9)) + chunk(b"IEND",b"")
    (directory / "Icon.png").write_bytes(png)

def configs(key, settings):
    ids = []
    for name in ("Debug","Release"):
        extra = {}
        if key == "project":
            extra = dict(SWIFT_OPTIMIZATION_LEVEL="-Onone" if name == "Debug" else "-O", DEBUG_INFORMATION_FORMAT="dwarf")
            if name == "Debug":
                extra["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "DEBUG"
        ids.append(add("XCBuildConfiguration",key+name,name=name,buildSettings={**settings,**extra}))
    return add("XCConfigurationList",key+"configs",buildConfigurations=ids,defaultConfigurationIsVisible=0,defaultConfigurationName="Release")

def phase(name, entries):
    return add("PBX"+name+"BuildPhase",name,buildActionMask=2147483647,files=entries,runOnlyForDeploymentPostprocessing=0)

def output(value):
    if isinstance(value,dict):
        return "{\n" + "".join(str(k)+" = "+output(v)+";\n" for k,v in value.items())+"}"
    if isinstance(value,list):
        return "("+",".join(output(v) for v in value)+")"
    if isinstance(value,str):
        return json.dumps(value)
    return str(value)

def generate():
    if not (root/"App/Assets.xcassets/AppIcon.appiconset/Icon.png").exists(): icon()
    orientations = ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeRight", "UIInterfaceOrientationLandscapeLeft"]
    info = dict(CFBundleName="Rezka LT",CFBundleDisplayName="Rezka LT",RezkaLTRelease="144",CADisableMinimumFrameDurationOnPhone=True,CFBundleVersion="$(CURRENT_PROJECT_VERSION)",
        CFBundleIdentifier="$(PRODUCT_BUNDLE_IDENTIFIER)",CFBundleExecutable="$(EXECUTABLE_NAME)",
        CFBundleShortVersionString="$(MARKETING_VERSION)",CFBundleInfoDictionaryVersion="6.0",
        CFBundlePackageType="APPL",CFBundleDevelopmentRegion="lt",CFBundleLocalizations=["lt","en"],
        LSRequiresIPhoneOS=True,UIFileSharingEnabled=True,LSSupportsOpeningDocumentsInPlace=True,UILaunchScreen={},UISupportedInterfaceOrientations=orientations,
        CFBundleDocumentTypes=[dict(CFBundleTypeName="Video",CFBundleTypeRole="Viewer",LSHandlerRank="Alternate",LSItemContentTypes=["public.movie","public.video","public.mpeg-4","com.apple.quicktime-movie","com.apple.m4v-video","org.matroska.mkv","org.webmproject.webm","public.avi","public.mpeg-2-transport-stream"])],
        UTImportedTypeDeclarations=[dict(UTTypeIdentifier=ident,UTTypeDescription=label,UTTypeConformsTo=["public.movie","public.video","public.data"],UTTypeTagSpecification={"public.filename-extension":[ext]}) for ident,label,ext in [("org.matroska.mkv","MKV video","mkv"),("org.webmproject.webm","WEBM video","webm"),("public.avi","AVI video","avi"),("public.mpeg-2-transport-stream","TS video","ts")]],
        UIApplicationSceneManifest=dict(UIApplicationSupportsMultipleScenes=False),
        UIBackgroundModes=["audio"],NSAppTransportSecurity=dict(NSAllowsLocalNetworking=True),
        NSLocalNetworkUsageDescription="AirPlay imtuvui per telefoną perduodamas vaizdo srautas ir subtitrai.")
    info["UISupportedInterfaceOrientations~ipad"] = orientations + ["UIInterfaceOrientationPortraitUpsideDown"]
    target_info=root/"App/Info.plist"
    if target_info.exists():
        previous=plistlib.loads(target_info.read_bytes())
        for key in ["UTImportedTypeDeclarations", "CFBundleDocumentTypes", "NSLocalNetworkUsageDescription"]:
            if key in previous: info[key]=previous[key]
    target_info.write_bytes(plistlib.dumps(info))
    sources, resources, refs = [], [], []
    for folder in ("Core","App"):
        for file in sorted((root/folder).glob("*.swift")):
            path = file.relative_to(root).as_posix()
            ref = add("PBXFileReference",path,lastKnownFileType="sourcecode.swift",path=path,sourceTree="<group>")
            refs.append(ref)
            sources.append(add("PBXBuildFile","build"+path,fileRef=ref))
    for file,kind in [("App/Assets.xcassets","folder.assetcatalog"),("App/Info.plist","text.plist.xml")]:
        ref = add("PBXFileReference",file,lastKnownFileType=kind,path=file,sourceTree="<group>")
        refs.append(ref)
        if file.endswith("xcassets"):
            resources.append(add("PBXBuildFile","build"+file,fileRef=ref))
    product = add("PBXFileReference","app",explicitFileType="wrapper.application",includeInIndex=0,path="RezkaLT.app",sourceTree="BUILT_PRODUCTS_DIR")
    products = add("PBXGroup","products",name="Products",children=[product],sourceTree="<group>")
    top = add("PBXGroup","top",children=refs+[products],sourceTree="<group>")
    settings = dict(PRODUCT_BUNDLE_IDENTIFIER="lt.matas.RezkaLT",PRODUCT_NAME="RezkaLT",INFOPLIST_FILE="App/Info.plist",
        GENERATE_INFOPLIST_FILE="NO",MARKETING_VERSION="4.0.23",CURRENT_PROJECT_VERSION="144",TARGETED_DEVICE_FAMILY="1,2",
        ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon",SUPPORTS_MACCATALYST="NO",SWIFT_VERSION="5.0",SDKROOT="iphoneos",
        SWIFT_STRICT_CONCURRENCY="minimal",SWIFT_DEFAULT_ACTOR_ISOLATION="nonisolated",SWIFT_EMIT_LOC_STRINGS="NO",
        IPHONEOS_DEPLOYMENT_TARGET="26.0",LD_RUNPATH_SEARCH_PATHS=["$(inherited)","@executable_path/Frameworks"])
    if os.environ.get("REZKALT_SDK26") == "1":
        settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"]="REZKALT_SDK26"
    target = add("PBXNativeTarget","target",name="RezkaLT",productName="RezkaLT",productType="com.apple.product-type.application",
        buildConfigurationList=configs("app",settings),productReference=product,dependencies=[],buildRules=[],
        buildPhases=[phase("Sources",sources),phase("Frameworks",[]),phase("Resources",resources)])
    pbx = add("PBXProject","main",buildConfigurationList=configs("project",dict(CLANG_ENABLE_MODULES="YES",IPHONEOS_DEPLOYMENT_TARGET="26.0",SDKROOT="iphoneos")),
        compatibilityVersion="Xcode 14.0",developmentRegion="lt",knownRegions=["lt","en","Base"],hasScannedForEncodings=0,
        mainGroup=top,productRefGroup=products,projectDirPath="",projectRoot="",targets=[target])
    (project/"project.pbxproj").write_text(output(dict(archiveVersion=1,classes={},objectVersion=56,objects=objects,rootObject=pbx))+"\n")

if __name__ == "__main__":
    generate()
