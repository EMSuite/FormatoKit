#!/bin/zsh
# Build libhdf5 from source for the Mac, the iPad and the iPad Simulator on Apple silicon: one dynamic-framework XCFramework,
# FormatoLibHDF5, with the slices macos-arm64, ios-arm64 and ios-arm64-simulator. HDF5 2.1.1 and libaec 1.1.7 with the options NOTICE
# lists, and every patch in patches/ on top (EMSuite/FormatoKit#214: a damaged file must not crash or hang the app that opens it).
#
#   tools/xcframework/build-hdf5.sh [workdir] [outdir]   default workdir: /private/tmp/formato-hdf5; outdir: Frameworks
#
# The result is committed (Frameworks/FormatoLibHDF5.xcframework) and Package.swift takes it by path: no release asset is needed, and a
# tag carries its own library. HDF5 writes its build folder, the day and the system it was built on into the library, so all are fixed here:
# the same Xcode gives the same bytes again. NOTICE has their sha256, which the script prints at the end.
#
# iPad and Simulator: libaec and libsz are linked in statically, and nothing is signed here (the linker ad-hoc signs the Simulator slice).
# PrivacyInfo.xcprivacy: libhdf5 calls stat, lstat and fstat, which Apple counts as file-timestamp APIs (required reasons C617.1, files
# in the app's own container, and 3B52.1, files the user picked). It collects nothing and calls no other API of that list.
# Mac: libhdf5 loads the frameworks FormatoLibSZ and FormatoLibAEC beside it (build.sh), which the apps' release checks name, and the
# framework is signed ad hoc, without an identity, as build.sh signs those two: Xcode copies it into an unsigned build as it is.
# In an app every framework is signed with the app's own identity.
#
# It needs CMake and Xcode, downloads the two source archives once, and removes nothing.
set -euo pipefail
here=${0:A:h}
root=${here:h:h}
work=${1:-/private/tmp/formato-hdf5}
mkdir -p $work
work=${work:A}
out=${2:-$root/Frameworks}
out=${out:A}
jobs=4   # one slice after the other, so never more than four compilers
version=2.1.1
name=FormatoLibHDF5
typeset -A minos=( macosx 15.0 iphoneos 18.0 iphonesimulator 18.0 )
typeset -A platform=( macosx MacOSX iphoneos iPhoneOS iphonesimulator iPhoneSimulator )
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

# A folder of sources belongs to one set of patches (its name says which) and appears only once it is complete.
patches=($here/patches/*.patch)
patched=$(cat $patches | shasum -a 256 | cut -c1-12)
unpack() {   # archive folder [patch...]
  local archive=$1 folder=$2 fresh inner p; shift 2
  [[ -d $folder ]] && return
  fresh=$(mktemp -d $work/src/new.XXXXXX)
  tar -xzf $archive -C $fresh
  inner=($fresh/*(/))   # each archive holds one folder
  for p in $@; do patch -d $inner[1] -p1 --fuzz=0 < $p >&2; done
  mv $inner[1] $folder
}
hdf5src=$work/src/hdf5-$version-$patched
aecsrc=$work/src/libaec-1.1.7
unpack $work/src/hdf5.tar.gz $hdf5src $patches
unpack $work/src/libaec.tar.gz $aecsrc

run() {   # log command...
  local log=$1; shift
  "$@" >> $log 2>&1 || { tail -60 $log >&2; print -u2 "build-hdf5.sh: failed, the whole log is $log"; exit 1 }
}

slice() {   # sdk
  local sdk=$1 b=$work/$1-$patched prefix sysroot common aec f bin lib
  mkdir -p $b
  prefix=$b/prefix
  sysroot=$(xcrun --sdk $sdk --show-sdk-path)
  common=(
    -DCMAKE_OSX_SYSROOT=$sdk -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=${minos[$sdk]}
    -DCMAKE_BUILD_TYPE=Release "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local" -DBUILD_TESTING=OFF
    "-DCMAKE_C_FLAGS=-ffile-prefix-map=$work=."
  )
  if [[ $sdk == macosx ]]; then
    aec=(-DBUILD_SHARED_LIBS=ON)
  else
    common+=(-DCMAKE_SYSTEM_NAME=iOS)
    aec=(-DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON)
  fi
  : > $b/build.log
  run $b/build.log cmake --fresh -S $aecsrc -B $b/libaec $common $aec -DCMAKE_INSTALL_PREFIX=$prefix
  run $b/build.log cmake --build $b/libaec -j $jobs --target install
  # H5_HAVE_DARWIN: HDF5 sets it only when the system is called Darwin, and CMake calls the iPad's iOS. Without it HDF5 hands Darwin's
  # qsort_r its arguments in GNU's order, and asks for more than 2 GB in one read, which Darwin refuses.
  run $b/build.log cmake --fresh -S $hdf5src -B $b/hdf5 $common -DH5_HAVE_DARWIN=1 -DCMAKE_INSTALL_PREFIX=/usr/local \
    -DCMAKE_PREFIX_PATH=$prefix -DCMAKE_FIND_ROOT_PATH=$prefix -Dlibaec_DIR=$prefix/lib/cmake/libaec \
    -DZLIB_LIBRARY=$sysroot/usr/lib/libz.tbd -DZLIB_INCLUDE_DIR=$sysroot/usr/include \
    -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF -DHDF5_USE_GNU_DIRS=ON \
    -DHDF5_BUILD_FORTRAN=OFF -DHDF5_BUILD_CPP_LIB=OFF -DHDF5_BUILD_HL_LIB=OFF -DHDF5_BUILD_EXAMPLES=OFF -DHDF5_BUILD_TOOLS=OFF \
    -DHDF5_ENABLE_SZIP_SUPPORT=ON -DHDF5_USE_LIBAEC_STATIC=$([[ $sdk == macosx ]] && print OFF || print ON) \
    -DHDF5_ENABLE_ZLIB_SUPPORT=ON -DHDF5_ENABLE_NONSTANDARD_FEATURE_FLOAT16=OFF "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-x"
  # The text that H5get_libinfo and the like show: without this Mac's folders and system version.
  sed -i '' -e "s|$sysroot|SDK|g" -e "s|$work|.|g" -e 's|Host system: [^\\]*|Host system: Darwin|' $b/hdf5/src/H5build_settings.c
  run $b/build.log cmake --build $b/hdf5 -j $jobs
  lib=$(find $b/hdf5 -name 'libhdf5.*.dylib' -type f | head -1)
  [[ -n $lib ]] || { print -u2 "build-hdf5.sh: no libhdf5 dylib in $b/hdf5"; exit 1 }

  f=$b/$name.framework
  if [[ $sdk == macosx ]]; then
    mkdir -p $f/Versions/A/Resources
    ln -sfn A $f/Versions/Current
    ln -sfn Versions/Current/$name $f/$name
    ln -sfn Versions/Current/Resources $f/Resources
    bin=$f/Versions/A/$name
    cp $lib $bin
    macLoadCommands $bin
    plist $sdk > $f/Versions/A/Resources/Info.plist
    plutil -lint -s $f/Versions/A/Resources/Info.plist
    codesign --force -s - --timestamp=none $f
    codesign --verify --strict $f
  else
    mkdir -p $f
    bin=$f/$name
    cp $lib $bin
    install_name_tool -id @rpath/$name.framework/$name $bin 2>/dev/null
    cp $here/PrivacyInfo.xcprivacy $f/PrivacyInfo.xcprivacy
    plist $sdk > $f/Info.plist
    plutil -lint -s $f/Info.plist $f/PrivacyInfo.xcprivacy
  fi
  check $sdk $bin
}

# The names the release zips of 0.4.0 have: the three frameworks lie next to each other in an app, a tool or a test.
macLoadCommands() {   # binary
  local dep rp
  install_name_tool -id @rpath/$name.framework/Versions/A/$name $1 2>/dev/null
  for dep in $(otool -L $1 | tail -n +2 | awk '{print $1}'); do
    case ${dep:t} in
      libsz.*) install_name_tool -change $dep @rpath/FormatoLibSZ.framework/Versions/A/FormatoLibSZ $1 2>/dev/null ;;
      libaec.*) install_name_tool -change $dep @rpath/FormatoLibAEC.framework/Versions/A/FormatoLibAEC $1 2>/dev/null ;;
    esac
  done
  for rp in $(otool -l $1 | awk '/LC_RPATH/{getline;getline;print $2}'); do install_name_tool -delete_rpath $rp $1 2>/dev/null; done
  install_name_tool -add_rpath @loader_path/../../.. $1 2>/dev/null
}

plist() {   # sdk
  cat <<PL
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
<key>CFBundleSupportedPlatforms</key><array><string>${platform[$1]}</string></array>
<key>CFBundleVersion</key><string>$version</string>
<key>$([[ $1 == macosx ]] && print LSMinimumSystemVersion || print MinimumOSVersion)</key><string>${minos[$1]}</string>
</dict></plist>
PL
}

# What a wrong build would lack: our patches, HDF5's Darwin code (HDqsort_context is there only then), the deployment target; and a load
# command that names a file of this Mac.
check() {   # sdk binary
  local symbols=$work/$1.symbols foreign
  nm -gU $2 > $symbols
  grep -q ' _H5_formatokit_patches$' $symbols || { print -u2 "build-hdf5.sh: the $1 slice lacks the patches"; exit 1 }
  grep -q ' _HDqsort_context$' $symbols || { print -u2 "build-hdf5.sh: the $1 slice was not configured for Darwin"; exit 1 }
  otool -l $2 | grep -A3 LC_BUILD_VERSION | grep -q "minos ${minos[$1]}" || { print -u2 "build-hdf5.sh: the $1 slice has another deployment target"; exit 1 }
  foreign=$(otool -L $2 | tail -n +2 | awk '{print $1}' | grep -vE '^(@rpath/FormatoLib(HDF5|SZ|AEC)\.framework/|/usr/lib/|/System/)' || true)
  [[ -z $foreign ]] || { print -u2 "build-hdf5.sh: the $1 slice loads $foreign"; exit 1 }
  ! grep -qF $work $2 || { print -u2 "build-hdf5.sh: the $1 slice names the build folder"; exit 1 }
}

for sdk in macosx iphoneos iphonesimulator; do slice $sdk; done
new=$(mktemp -d $work/new.XXXXXX)
xcodebuild -create-xcframework -framework $work/macosx-$patched/$name.framework -framework $work/iphoneos-$patched/$name.framework \
  -framework $work/iphonesimulator-$patched/$name.framework -output $new/$name.xcframework > /dev/null
# xcodebuild lists the slices in any order
python3 -I - $new/$name.xcframework/Info.plist <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as f: info = plistlib.load(f)
info['AvailableLibraries'].sort(key=lambda library: library['LibraryIdentifier'])
with open(sys.argv[1], 'wb') as f: plistlib.dump(info, f)
PY
ditto $new/$name.xcframework $out/$name.xcframework   # the same files as before, so none is left over
find $out/$name.xcframework -type f -name $name -exec shasum -a 256 {} +
