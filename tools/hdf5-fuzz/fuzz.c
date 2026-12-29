// fuzz.c: read a damaged HDF5 file as FormatoKit's readers do, for libFuzzer (run.sh builds and runs it).
//
// Every link, object, attribute and dataset is visited and read in its own type, numbers also as Float32. With FUZZ_MODE=w the file is
// opened for writing and changed too, as an app changes its own session file; with FUZZ_MODE=d every attribute and link is deleted, with
// FUZZ_MODE=c every object is copied into another file. Nothing touches the disk.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "hdf5.h"

#ifndef MOST_BYTES
#define MOST_BYTES (8u << 20) // of one dataset: a larger one is read in part, from its middle
#endif
#define MOST_LINKS 400

// The part of a large dataset to read: as many whole rows from its middle as fit. Returns the number of elements, 0 for none.
static hsize_t selectPart(hid_t space, size_t size, hid_t *memory) {
    hsize_t extent[H5S_MAX_RANK], start[H5S_MAX_RANK], count[H5S_MAX_RANK], total = 1;
    int rank = H5Sget_simple_extent_dims(space, extent, NULL);
    if (rank <= 0 || size > MOST_BYTES) return 0;
    for (int i = 0; i < rank; i++) count[i] = 1;
    for (int i = rank - 1; i >= 0; i--) {
        hsize_t room = MOST_BYTES / size / total;
        count[i] = extent[i] < room ? extent[i] : room;
        if (count[i] == 0) count[i] = 1;
        total *= count[i];
        if (count[i] < extent[i]) break;
    }
    for (int i = 0; i < rank; i++) start[i] = (extent[i] - count[i]) / 2;
    if (total > MOST_BYTES / size || H5Sselect_hyperslab(space, H5S_SELECT_SET, start, NULL, count, NULL) < 0) return 0;
    *memory = H5Screate_simple(rank, count, NULL);
    return total;
}

static void readValues(hid_t object, int isAttribute) {
    hid_t space = isAttribute ? H5Aget_space(object) : H5Dget_space(object);
    hid_t type = isAttribute ? H5Aget_type(object) : H5Dget_type(object);
    hid_t native = H5Tget_native_type(type, H5T_DIR_DEFAULT), memory = H5S_ALL, file = H5S_ALL;
    hssize_t points = H5Sget_simple_extent_npoints(space);
    size_t size = native >= 0 ? H5Tget_size(native) : 0;
    hsize_t count = points > 0 && size > 0 ? (hsize_t)points : 0;
    if (count > 0 && count > MOST_BYTES / size) {
        count = isAttribute ? 0 : selectPart(space, size, &memory);
        file = space;
    }
    void *values = count > 0 ? calloc(count, size) : NULL;
    if (values) {
        herr_t read = isAttribute ? H5Aread(object, native, values) : H5Dread(object, native, memory, file, H5P_DEFAULT, values);
        if (read >= 0) H5Treclaim(native, memory == H5S_ALL ? space : memory, H5P_DEFAULT, values);
        free(values);
    }
    H5T_class_t class = type >= 0 ? H5Tget_class(type) : H5T_NO_CLASS;
    if (!isAttribute && (class == H5T_INTEGER || class == H5T_FLOAT) && points > 0 && (hsize_t)points <= MOST_BYTES / 4) {
        float *numbers = calloc((size_t)points, 4);
        if (numbers) H5Dread(object, H5T_NATIVE_FLOAT, H5S_ALL, H5S_ALL, H5P_DEFAULT, numbers);
        free(numbers);
    }
    if (memory != H5S_ALL) H5Sclose(memory);
    if (native >= 0) H5Tclose(native);
    if (type >= 0) H5Tclose(type);
    if (space >= 0) H5Sclose(space);
}

static herr_t onAttribute(hid_t object, const char *name, const H5A_info_t *info, void *context) {
    hid_t attribute = H5Aopen(object, name, H5P_DEFAULT);
    if (attribute >= 0) {
        readValues(attribute, 1);
        H5Aclose(attribute);
    }
    return 0;
}

static void readAttributes(hid_t object) {
    hsize_t next = 0;
    H5Aiterate2(object, H5_INDEX_NAME, H5_ITER_NATIVE, &next, onAttribute, NULL);
}

static herr_t onChild(hid_t group, const char *name, const H5L_info2_t *info, void *context) {
    H5O_info2_t object;
    if (info->type == H5L_TYPE_HARD) H5Oget_info_by_name3(group, name, &object, H5O_INFO_ALL, H5P_DEFAULT);
    return 0;
}

static herr_t onLink(hid_t root, const char *name, const H5L_info2_t *info, void *links) {
    if (++*(int *)links > MOST_LINKS) return 1;
    char target[512];
    H5Lget_val(root, name, target, sizeof target, H5P_DEFAULT);
    // Never a link to another file.
    if (info->type != H5L_TYPE_HARD && info->type != H5L_TYPE_SOFT) return 0;
    hid_t object = H5Oopen(root, name, H5P_DEFAULT);
    if (object < 0) return 0;
    readAttributes(object);
    H5I_type_t kind = H5Iget_type(object);
    if (kind == H5I_DATASET) {
        hid_t creation = H5Dget_create_plist(object);
        hsize_t chunk[H5S_MAX_RANK];
        if (creation >= 0 && H5Pget_layout(creation) == H5D_CHUNKED) H5Pget_chunk(creation, H5S_MAX_RANK, chunk);
        if (creation >= 0) H5Pclose(creation);
        H5Dget_storage_size(object);
        readValues(object, 0);
    } else if (kind == H5I_GROUP) {
        hsize_t next = 0;
        H5Literate2(object, H5_INDEX_NAME, H5_ITER_INC, &next, onChild, NULL);
    }
    H5Oclose(object);
    return 0;
}

// A group, a dataset and an attribute added, the first link removed.
static void change(hid_t file) {
    static const int numbers[1000];
    hsize_t extent = 1000;
    hid_t space = H5Screate_simple(1, &extent, NULL), scalar = H5Screate(H5S_SCALAR);
    hid_t group = H5Gcreate2(file, "fuzz_group", H5P_DEFAULT, H5P_DEFAULT, H5P_DEFAULT);
    if (group >= 0) H5Gclose(group);
    hid_t dataset = H5Dcreate2(file, "fuzz_dataset", H5T_NATIVE_INT, space, H5P_DEFAULT, H5P_DEFAULT, H5P_DEFAULT);
    if (dataset >= 0) {
        H5Dwrite(dataset, H5T_NATIVE_INT, H5S_ALL, H5S_ALL, H5P_DEFAULT, numbers);
        H5Dclose(dataset);
    }
    hid_t attribute = H5Acreate2(file, "fuzz_attribute", H5T_NATIVE_INT, scalar, H5P_DEFAULT, H5P_DEFAULT);
    if (attribute >= 0) {
        H5Awrite(attribute, H5T_NATIVE_INT, numbers);
        H5Aclose(attribute);
    }
    char name[256];
    if (H5Lget_name_by_idx(file, ".", H5_INDEX_NAME, H5_ITER_INC, 0, name, sizeof name, H5P_DEFAULT) > 0) H5Ldelete(file, name, H5P_DEFAULT);
    H5Sclose(scalar);
    H5Sclose(space);
}

#define MOST_NAMES 64
typedef struct {
    char name[MOST_NAMES][256];
    int count;
} Names;

static herr_t onHardLink(hid_t root, const char *name, const H5L_info2_t *info, void *context) {
    Names *names = context;
    if (info->type == H5L_TYPE_HARD && strlen(name) < sizeof names->name[0]) strcpy(names->name[names->count++], name);
    return names->count == MOST_NAMES;
}

// Every attribute, then every link, the last ones first, so that objects are deleted in groups and with their groups.
static void deleteAll(hid_t file, const Names *names) {
    for (int i = -1; i < names->count; i++) {
        hid_t object = H5Oopen(file, i < 0 ? "/" : names->name[i], H5P_DEFAULT);
        if (object < 0) continue;
        for (int k = 0; k < 12; k++) {
            char name[256];
            hid_t attribute = H5Aopen_by_idx(object, ".", H5_INDEX_NAME, H5_ITER_INC, 0, H5P_DEFAULT, H5P_DEFAULT);
            if (attribute < 0) break;
            ssize_t length = H5Aget_name(attribute, sizeof name, name);
            H5Aclose(attribute);
            if (length <= 0 || length >= (ssize_t)sizeof name || H5Adelete(object, name) < 0) break;
        }
        H5Oclose(object);
    }
    for (int i = names->count - 1; i >= 0; i--) H5Ldelete(file, names->name[i], H5P_DEFAULT);
}

// The whole file, then objects one by one.
static void copyAll(hid_t file, const Names *names) {
    hid_t access = H5Pcreate(H5P_FILE_ACCESS);
    H5Pset_fapl_core(access, 1 << 16, 0);
    hid_t copy = H5Fcreate("copy", H5F_ACC_TRUNC, H5P_DEFAULT, access);
    H5Pclose(access);
    H5Ocopy(file, "/", copy, "all", H5P_DEFAULT, H5P_DEFAULT);
    for (int i = 0; i < names->count && i < 20; i++) {
        const char name[] = {'o', (char)('a' + i), 0};
        H5Ocopy(file, names->name[i], copy, name, H5P_DEFAULT, H5P_DEFAULT);
    }
    H5Fclose(copy);
}

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    static int quiet;
    if (!quiet) quiet = H5Eset_auto2(H5E_DEFAULT, NULL, NULL) >= 0;
    if (size < 64) return 0;
    const char *setting = getenv("FUZZ_MODE");
    const char mode = setting ? setting[0] : 'r';
    int links = 0;
    hid_t access = H5Pcreate(H5P_FILE_ACCESS);
    H5Pset_fapl_core(access, 1 << 16, 0);
    H5Pset_file_image(access, (void *)data, size);
    hid_t file = H5Fopen("fuzz", mode == 'w' || mode == 'd' ? H5F_ACC_RDWR : H5F_ACC_RDONLY, access);
    H5Pclose(access);
    if (file >= 0) {
        if (mode == 'd' || mode == 'c') {
            static Names names;
            names.count = 0;
            H5Lvisit2(file, H5_INDEX_NAME, H5_ITER_NATIVE, onHardLink, &names);
            if (mode == 'd') deleteAll(file, &names);
            if (mode == 'c') copyAll(file, &names);
        } else {
            readAttributes(file);
            H5Lvisit2(file, H5_INDEX_NAME, H5_ITER_NATIVE, onLink, &links);
            if (mode == 'w') change(file);
        }
        H5Fclose(file);
    }
    H5garbage_collect();
    return 0;
}
