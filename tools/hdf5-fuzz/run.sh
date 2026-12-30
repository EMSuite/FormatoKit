#!/bin/bash
# Damage HDF5 files at random and read them with the patched libhdf5 under AddressSanitizer (EMSuite/FormatoKit#214). Linux with clang and
# its libFuzzer, CMake, Ninja and zlib (Ubuntu: clang libclang-rt-18-dev cmake ninja-build zlib1g-dev), Python with h5py.
#
#   tools/hdf5-fuzz/run.sh <seconds> [workdir]      default workdir: /tmp/formato-hdf5-fuzz
#
# Run it for every new HDF5 version and every new patch. First closes.c: objects whose last write fails when they are closed, and two whole
# files that crash HDF5 as released. Then eight rounds of <seconds> each: read; change, as an app changes its own session file; delete
# everything; and copy, each once as the library is and once with every checksum accepted, so that damage behind a checksum is reached too.
# They start from the kit's own HDF5 fixtures, the small files of small-files.py and HDF5's own test files. A file that crashes the library,
# or takes it longer than 5 s, is kept in <workdir>/found-*, and the script then fails. Files that only need much memory under the sanitizer
# are kept as oom-* and named, without failing. Last, every byte of the small files and of HDF5's own test files under 8 KB is set to eight
# other values (every-byte.c), first under AddressSanitizer, then with the
# library built as it ships. That takes many hours on four processors whatever <seconds> is, nearly all of them under AddressSanitizer.
set -euo pipefail
seconds=${1:?seconds}
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
work=${2:-/tmp/formato-hdf5-fuzz}
sha=efff93b5a904d66e8f626d7da60b5eedc9faf544be27dbabbaa87967b8ad798b   # NOTICE: HDF5 2.1.1
mkdir -p "$work/corpus"
[ -f "$work/hdf5.tar.gz" ] || curl -fsSL -o "$work/hdf5.tar.gz" https://github.com/HDFGroup/hdf5/releases/download/2.1.1/hdf5-2.1.1.tar.gz
echo "$sha  $work/hdf5.tar.gz" | sha256sum -c - >&2
aecsha=cc7b93be9002e25a88b45d6b8d5f6120756cb5e1000613f91d803ce0beba24d9   # NOTICE: libaec 1.1.7 (1.1.2 of Ubuntu 24.04 crashes itself)
[ -f "$work/libaec.tar.gz" ] ||
  curl -fsSL -o "$work/libaec.tar.gz" https://github.com/MathisRosenhauer/libaec/releases/download/v1.1.7/libaec-1.1.7.tar.gz
echo "$aecsha  $work/libaec.tar.gz" | sha256sum -c - >&2
rm -rf "$work/libaec-source" "$work"/libaec{,-build,-shipped,-shipped-build} && mkdir "$work/libaec-source"
tar -xzf "$work/libaec.tar.gz" -C "$work/libaec-source" --strip-components 1
libaec() {   # folder, build type, flags
  { cmake -G Ninja -S "$work/libaec-source" -B "$1-build" "-DCMAKE_BUILD_TYPE=$2" -DCMAKE_C_COMPILER=clang "-DCMAKE_C_FLAGS=$3" \
      -DBUILD_SHARED_LIBS=OFF -DCMAKE_INSTALL_LIBDIR=lib "-DCMAKE_INSTALL_PREFIX=$1" && ninja -C "$1-build" install; } > "$1.log" 2>&1 ||
    { tail -30 "$1.log" >&2; exit 1; }
}
libaec "$work/libaec" RelWithDebInfo "-fsanitize=address -fno-omit-frame-pointer"
libaec "$work/libaec-shipped" Release ""
libraries=("$work/libaec/lib/libsz.a" "$work/libaec/lib/libaec.a" -lz -lm -ldl -lpthread)

build() {   # name; `shipped` as build-hdf5.sh makes it, with HDF5's own free lists and without AddressSanitizer
  local source=$work/$1-source out=$work/$1-build flags="-fsanitize=address,fuzzer-no-link -fno-omit-frame-pointer" address=-fsanitize=address
  local checked=(-DCMAKE_BUILD_TYPE=RelWithDebInfo -DHDF5_ENABLE_USING_MEMCHECKER=ON)
  local aec=$work/libaec libraries=("${libraries[@]}")
  if [ "$1" = shipped ]; then
    flags="" address="" checked=(-DCMAKE_BUILD_TYPE=Release) aec=$work/libaec-shipped
    libraries=("$aec/lib/libsz.a" "$aec/lib/libaec.a" -lz -lm -ldl -lpthread)
  fi
  rm -rf "$source" && mkdir "$source"
  tar -xzf "$work/hdf5.tar.gz" -C "$source" --strip-components 2   # ./hdf5-2.1.1/
  for patch in "$root"/tools/xcframework/patches/*.patch; do patch -s -d "$source" -p1 --fuzz=0 < "$patch"; done
  if [ "$1" != checked ]; then
    # the stored checksum is also the computed one
    sed -i 's/\*c_chksum = H5_checksum_metadata(buf, buf_size - H5_SIZEOF_CHKSUM, 0);/{ const uint8_t *q = buf + buf_size - H5_SIZEOF_CHKSUM; UINT32DECODE(q, *c_chksum); }/' "$source/src/H5Fio.c"
    grep -q 'UINT32DECODE(q, \*c_chksum)' "$source/src/H5Fio.c"
    sed -i 's/if (stored_chksum != computed_chksum)/if (0 \&\& stored_chksum != computed_chksum)/' "$source/src/H5Dvirtual.c"
    grep -q 'if (0 && stored_chksum' "$source/src/H5Dvirtual.c"
  fi
  cmake -G Ninja -S "$source" -B "$out" -DCMAKE_C_COMPILER=clang "-DCMAKE_C_FLAGS=$flags" "${checked[@]}" \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_TESTING=OFF -DHDF5_BUILD_TOOLS=OFF -DHDF5_BUILD_CPP_LIB=OFF -DHDF5_BUILD_HL_LIB=OFF \
    -DHDF5_BUILD_FORTRAN=OFF -DHDF5_BUILD_EXAMPLES=OFF -DHDF5_ENABLE_SZIP_SUPPORT=ON -DHDF5_USE_LIBAEC_STATIC=ON \
    "-Dlibaec_DIR=$aec/lib/cmake/libaec" -DHDF5_ENABLE_ZLIB_SUPPORT=ON \
    -DHDF5_ENABLE_NONSTANDARD_FEATURE_FLOAT16=OFF > "$work/$1.log" 2>&1 || { tail -30 "$work/$1.log" >&2; exit 1; }
  ninja -C "$out" >> "$work/$1.log" 2>&1 || { tail -30 "$work/$1.log" >&2; exit 1; }
  if [ "$1" != shipped ]; then clang -g -O1 -fsanitize=address,fuzzer "$here/fuzz.c" -I"$source/src" -I"$source/src/H5FDsubfiling" \
    -I"$(dirname "$(find "$out" -name H5pubconf.h | head -1)")" "$out/bin/libhdf5.a" "${libraries[@]}" -o "$work/$1"; fi
  # 64 KB of a dataset are enough to go through its index
  clang -g -O1 $address -DMOST_BYTES=65536u "$here/every-byte.c" "$here/fuzz.c" -I"$source/src" \
    -I"$source/src/H5FDsubfiling" -I"$(dirname "$(find "$out" -name H5pubconf.h | head -1)")" "$out/bin/libhdf5.a" \
    "${libraries[@]}" -o "$work/every-byte-$1"
}
build checked
build unchecked
build shipped

# Objects whose last write fails when they are closed, and two whole files (closes.c).
clang -g -O1 -fsanitize=address,fuzzer-no-link "$here/closes.c" -I"$work/checked-source/src" -I"$work/checked-source/src/H5FDsubfiling" \
  -I"$(dirname "$(find "$work/checked-build" -name H5pubconf.h | head -1)")" "$work/checked-build/bin/libhdf5.a" \
  "${libraries[@]}" -o "$work/closes"
ASAN_OPTIONS=detect_leaks=0 "$work/closes" 2> "$work/closes.log" || { tail -40 "$work/closes.log" >&2; exit 1; }

# Two whole files state 8 million chunks of one pixel and more: no reader of the kit reads them, and the library needs 20 s for them.
while IFS= read -r file; do
  if [ "$(head -c 8 "$file" | od -An -tx1 | tr -d ' \n')" = 894844460d0a1a0a ]; then cp "$file" "$work/corpus/$(sha256sum "$file" | cut -c1-16)"; fi
done < <(find "$root/Tests" -type f -size -400k ! -name 'most_data_*' ! -name 'sum_data_*')
python3 "$here/small-files.py" "$work/small"
# HDF5's own test files, each content once: old and new layouts, and filters and types that no other file here has.
while IFS= read -r file; do
  if [ "$(head -c 8 "$file" | od -An -tx1 | tr -d ' \n')" != 894844460d0a1a0a ]; then continue; fi
  name=$(sha256sum "$file" | cut -c1-16)
  cp "$file" "$work/corpus/$name"
  if [ "$(stat -c %s "$file")" -lt 8192 ]; then cp "$file" "$work/small/hdf5-$name.h5"; fi
done < <(find "$work/checked-source" -name '*.h5' -type f -size -40k)
cp "$work"/small/*.h5 "$work/corpus/"
echo "$(ls "$work/corpus" | wc -l) files to start from"

export ASAN_OPTIONS=detect_leaks=0:allocator_may_return_null=1
bad=0
round() {   # name binary mode
  mkdir -p "$work/found-$1" "$work/seen-$1"
  FUZZ_MODE=$3 "$work/$2" -fork="$(nproc)" -ignore_crashes=1 -ignore_ooms=1 -ignore_timeouts=1 -timeout=5 -rss_limit_mb=2000 \
    -malloc_limit_mb=8000 -max_len=360000 -max_total_time="$seconds" -artifact_prefix="$work/found-$1/" \
    "$work/seen-$1" "$work/corpus" > "$work/$1.run.log" 2>&1 || true
  local summary
  summary=$(grep -a 'oom/timeout/crash' "$work/$1.run.log" | tail -1 | sed 's/ dft_time.*//')
  if [ -z "$summary" ]; then tail -20 "$work/$1.run.log" >&2; echo "$1: the fuzzer did not run" >&2; bad=1; fi
  echo "$1: $summary"
  find "$work/found-$1" -type f
  if [ -n "$(find "$work/found-$1" -type f ! -name 'oom-*' -print -quit)" ]; then bad=1; fi
}
for library in checked unchecked; do
  round "read-$library" "$library" r
  round "change-$library" "$library" w
  round "delete-$library" "$library" d
  round "copy-$library" "$library" c
done

# AddressSanitizer finds what goes unnoticed; the library as it ships can end where that build doesn't (its free lists).
for library in unchecked shipped; do
  for file in "$work"/small/*.h5; do for mode in r w d c; do echo "$mode $file"; done; done |
    xargs -P "$(nproc)" -n 2 "$work/every-byte-$library" 2> "$work/every-byte-$library.log" | tee "$work/every-byte-$library.txt" || bad=1
done
if grep -qE '^(DEAD|HANG)' "$work"/every-byte-*.txt; then bad=1; fi
exit $bad
