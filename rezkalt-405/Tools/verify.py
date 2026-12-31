#!/usr/bin/env python3
import pathlib
import plistlib
import struct
import sys
import zipfile

def verify(file, compat=False):
    def require(value,label):
        if not value:
            raise ValueError(label)
    with zipfile.ZipFile(file) as ipa:
        require(ipa.testzip() is None,"IPA CRC")
        root = "Payload/RezkaLT.app/"
        data = plistlib.loads(ipa.read(root+"Info.plist"))
        require(data["CFBundleDisplayName"]=="Rezka LT" and data["CFBundleName"]=="Rezka LT" and data["RezkaLTRelease"]=="131","Wrong release")
        require(data.get("UIBackgroundModes")==["audio"] and data.get("LSSupportsOpeningDocumentsInPlace"),"Wrong background or document modes")
        require(data.get("CADisableMinimumFrameDurationOnPhone") is True,"Missing ProMotion opt-in")
        require(data["CFBundleShortVersionString"]=="4.0.10" and str(data["CFBundleVersion"])=="131","Unexpected build")
        require(data["CFBundleIdentifier"]=="lt.matas.RezkaLT" and data["MinimumOSVersion"]=="26.0","Bundle or target")
        require("public.movie" in data["CFBundleDocumentTypes"][0]["LSItemContentTypes"],"Missing file association")
        require(all(k in data["CFBundleDocumentTypes"][0]["LSItemContentTypes"] for k in ["org.matroska.mkv","org.webmproject.webm","public.avi","public.mpeg-2-transport-stream"]),"Missing mkv webm avi ts document types")
        require(all(k in [d.get("UTTypeIdentifier") for d in data.get("UTImportedTypeDeclarations",[])] for k in ["org.matroska.mkv","org.webmproject.webm","public.avi","public.mpeg-2-transport-stream"]),"Missing imported type declarations")
        require(not any("/_CodeSignature/" in p or p.endswith("embedded.mobileprovision") for p in ipa.namelist()),"Unexpected signature")
        exe = ipa.read(root+data["CFBundleExecutable"])
        require(all(k in exe for k in [b"ReadyVideo",b"SeasonTitle",b"CategoryLinks",b"BrowseIndex",b"MovieExtras",b"TrailerPlayer",b"TrailerStream",b"ImportCenter",b"PlaybackSession",b"MPRemoteCommandCenter",b"MPNowPlayingInfoCenter",b"EmbeddedTrailer",b"AVPlayerViewController",b"CinemaHost"]),"Wrong binary")
        require(not any(k in exe for k in [b"SceneInput",b"SampleHome",b"SampleProfile"]),"Contains test code")
        require(b"adserver" in exe and b"video-ads?" in exe and b"blob:opaque" not in exe,"Wrong media selection code")
        require(b"SevenPlayer" not in exe and b"FullPlayerPage" not in exe,"Unexpected embedded player")
        require(all(k in exe for k in [b"lookmovie.bz",b"lookmovie2.to",b"hurawatch.ws",b"movy.sc",b"7movies.la",b"push2play.st",b"imdbapi.dev",b"VirtualMovie"]),"Missing catalog hosts in binary")
        require(not any(k in exe.lower() for k in [b"tinyzone.is",b"8filmai.org",b"176.97.124.32"]),"Obsolete host in binary")
        require(len(exe)>4096 and exe[:4]==bytes.fromhex("cffaedfe"),"Mach-O")
        require(struct.unpack_from("<I",exe,4)[0]==0x100000c,"arm64")
        name = data["DTSDKName"]
        if compat:
            require(name.startswith("iphoneos26.") and data["DTXcode"].startswith("26"),"Wrong SDK for compatibility build")
        else:
            require(name=="iphoneos27.2" and data["DTXcode"].startswith("27"),"Wrong SDK")
        version = tuple(map(int,name.removeprefix("iphoneos").split(".")))
        packed = version[0]<<16 | version[1]<<8 | (version[2] if len(version)>2 else 0)
        validated = False
        offset = 32
        for _ in range(struct.unpack_from("<I",exe,16)[0]):
            cmd,size = struct.unpack_from("<II",exe,offset)
            require(size >= 8 and offset+size <= len(exe),"Malformed Mach-O")
            require(cmd != 0x1d,"Executable has a code signature")
            if cmd == 0x32:
                platform,minimum,sdk = struct.unpack_from("<III",exe,offset+8)
                require(platform == 2 and minimum == (26<<16) and sdk == packed,"Wrong SDK or platform in executable")
                validated = True
            offset += size
        require(validated,"Missing LC_BUILD_VERSION")
        print("IPA_OK 4.0.10/131",name,"arm64 unsigned")

if __name__ == "__main__":
    verify(pathlib.Path(sys.argv[1]),sys.argv[2:]==["--sdk26"])
