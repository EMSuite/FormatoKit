#!/bin/zsh
# Build libhdf5 for iPadOS from source: one dynamic-framework XCFramework (ios-arm64 and ios-arm64-simulator), FormatoLibHDF5iOS,
# with libaec and libsz linked in statically. HDF5 2.1.1 and libaec 1.1.7, the sources and options of the macOS build (NOTICE).
#
#   tools/xcframework/build-ios.sh [workdir] [outdir]   default workdir: /private/tmp/formato-hdf5-ios; outdir: Frameworks
#
# HDF5 writes its build folder and the day into the library, so both are fixed here: the same Xcode and macOS give the same bytes again.
# NOTICE has their sha256, which the script prints at the end.
#
# The result is committed (Frameworks/FormatoLibHDF5iOS.xcframework) and Package.swift takes it by path, so no release asset is
# needed and the three macOS XCFrameworks stay the files every tag pins. The macOS slices cannot be reused: a dylib is built for one
# platform. Nothing is signed here: the linker ad-hoc signs the simulator slice, and Xcode signs the framework with the app's own
# identity when it embeds it.
#
# The framework inside is called FormatoLibHDF5, as on macOS, so FormatoHDF5Library finds it by the same name.
# PrivacyInfo.xcprivacy: libhdf5 calls stat, lstat and fstat, which Apple counts as file-timestamp APIs (required reasons C617.1, files
# in the app's own container, and 3B52.1, files the user picked). It collects nothing and calls no other API of that list.
set -euo pipefail
here=${0:A:h}
root=${here:h:h}
work=${1:-/private/tmp/formato-hdf5-ios}
mkdir -p $work
work=${work:A}
out=${2:-$root/Frameworks}
out=${out:A}
jobs=4   # per slice; the two slices build at the same time
minos=18.0
version=2.1.1
name=FormatoLibHDF5
export SOURCE_DATE_EPOCH=1798416000   # 2026-12-28, the day HDF5 says it was configured on
mkdir -p $work/src $out

fetch() {   # url sha256 file
  [[ -f $work/src/$3 ]] || curl -fsSL --retry 3 -o $work/src/$3 $1
  print "$2  $work/src/$3" | shasum -a 256 -c - >&2
}
fetch https://github.com/HDFGroup/hdf5/releases/download/2.1.1/hdf5-2.1.1.tar.gz \
  efff93b5a904d66e8f626d7da60b5eedc9faf544be27dbabbaa87967b8ad798b hdf5.tar.gz
fetch https://github.com/MathisRosenhauer/libaec/releases/download/v1.1.7/libaec-1.1.7.tar.gz \
  cc7b93be9002e25a88b45d6b8d5f6120756cb5e1000613f91d803ce0beba24d9 libaec.tar.gz
for a in hdf5 libaec; do
  [[ -d $work/src/$a ]] || { mkdir $work/src/$a && tar -xzf $work/src/$a.tar.gz -C $work/src/$a }
done
hdf5src=$work/src/hdf5/hdf5-2.1.1
aecsrc=$work/src/libaec/libaec-1.1.7

slice() {   # sdk
  local sdk=$1 b prefix sysroot common lib f platform
  b=$work/$sdk
  prefix=$b/prefix
  sysroot=$(xcrun --sdk $sdk --show-sdk-path)
  common=(
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$sdk -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=$minos
    -DCMAKE_BUILD_TYPE=Release "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local" -DBUILD_TESTING=OFF
    "-DCMAKE_C_FLAGS=-ffile-prefix-map=$work=."
  )
  cmake --fresh -S $aecsrc -B $b/libaec $common -DCMAKE_INSTALL_PREFIX=$prefix -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON > $b.libaec.log 2>&1 || { tail -40 $b.libaec.log >&2; exit 1 }
  cmake --build $b/libaec -j $jobs --target install >> $b.libaec.log 2>&1 || { tail -40 $b.libaec.log >&2; exit 1 }
  # H5_HAVE_DARWIN: HDF5 sets it only when the system is called Darwin, and CMake calls this one iOS. Without it HDF5 hands Darwin's
  # qsort_r its arguments in GNU's order, and asks for more than 2 GB in one read, which Darwin refuses.
  cmake --fresh -S $hdf5src -B $b/hdf5 $common -DH5_HAVE_DARWIN=1 -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_PREFIX_PATH=$prefix \
    -DCMAKE_FIND_ROOT_PATH=$prefix -Dlibaec_DIR=$prefix/lib/cmake/libaec -DZLIB_LIBRARY=$sysroot/usr/lib/libz.tbd \
    -DZLIB_INCLUDE_DIR=$sysroot/usr/include -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF -DHDF5_USE_GNU_DIRS=ON \
    -DHDF5_BUILD_FORTRAN=OFF -DHDF5_BUILD_CPP_LIB=OFF -DHDF5_BUILD_HL_LIB=OFF -DHDF5_BUILD_EXAMPLES=OFF -DHDF5_BUILD_TOOLS=OFF \
    -DHDF5_ENABLE_SZIP_SUPPORT=ON -DHDF5_USE_LIBAEC_STATIC=ON -DHDF5_ENABLE_ZLIB_SUPPORT=ON -DHDF5_ENABLE_NONSTANDARD_FEATURE_FLOAT16=OFF \
    "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-x" > $b.hdf5.log 2>&1 || { tail -60 $b.hdf5.log >&2; exit 1 }
  cmake --build $b/hdf5 -j $jobs >> $b.hdf5.log 2>&1 || { tail -60 $b.hdf5.log >&2; exit 1 }
  lib=$(find $b/hdf5 -name 'libhdf5.*.dylib' -type f | head -1)
  [[ -n $lib ]] || { print -u2 "build-ios.sh: no libhdf5 dylib in $b/hdf5"; exit 1 }

  f=$b/$name.framework
  mkdir -p $f
  cp $lib $f/$name
  install_name_tool -id @rpath/$name.framework/$name $f/$name 2>/dev/null
  cp $here/PrivacyInfo.xcprivacy $f/PrivacyInfo.xcprivacy
  platform=${${sdk/iphoneos/iPhoneOS}/iphonesimulator/iPhoneSimulator}
  cat > $f/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>com.mac4dstem.$name</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleSupportedPlatforms</key><array><string>$platform</string></array>
<key>CFBundleVersion</key><string>$version</string>
<key>MinimumOSVersion</key><string>$minos</string>
</dict></plist>
PL
  plutil -lint -s $f/Info.plist $f/PrivacyInfo.xcprivacy
  # HDqsort_context is in the library only when HDF5 knows it is on Darwin
  nm -gU $f/$name | grep _HDqsort_context > /dev/null || { print -u2 "build-ios.sh: the $sdk slice was not configured for Darwin"; exit 1 }
  # nothing outside the system may remain in a load command: libaec and libsz are inside
  if otool -L $f/$name | tail -n +2 | awk '{print $1}' | grep -vE "^(@rpath/$name\.framework/$name|/usr/lib/|/System/)"; then
    print -u2 "build-ios.sh: the $sdk slice has a load command outside /usr/lib and /System"; exit 1
  fi
}
pids=()
for sdk in iphoneos iphonesimulator; do slice $sdk & pids+=($!); done
for pid in $pids; do wait $pid || { print -u2 "build-ios.sh: a slice failed"; exit 1 }; done
new=$(mktemp -d $work/new.XXXXXX)
xcodebuild -create-xcframework -framework $work/iphoneos/$name.framework -framework $work/iphonesimulator/$name.framework \
  -output $new/FormatoLibHDF5iOS.xcframework > /dev/null
ditto $new/FormatoLibHDF5iOS.xcframework $out/FormatoLibHDF5iOS.xcframework   # the same files, so none is left over
find $out/FormatoLibHDF5iOS.xcframework -type f -exec shasum -a 256 {} +
