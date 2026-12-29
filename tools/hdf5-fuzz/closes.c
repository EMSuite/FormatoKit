// A dataset, a group, an attribute or a named datatype whose last write fails when it is closed (EMSuite/FormatoKit#214). HDF5 2.1.1 as
// released keeps the ID of what it has just let go of, and ends the process at the next flush, the next close or when it quits. Each case
// runs in a process of its own, because the fault can wait for the process to end. The last two crash the library as released with whole files.
#include "hdf5.h"

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

enum { GROUP, ATTRIBUTE, DATATYPE, DATASET, OBJECT, KINDS };
static const char *const names[KINDS] = {"group", "attribute", "named datatype", "dataset", "group closed as an object"};
static int refuses;

static size_t refusingFilter(unsigned flags, size_t count, const unsigned values[], size_t bytes, size_t *size, void **buffer) {
    return refuses ? 0 : bytes;
}

// Another file, created, flushed and closed: the walk over all open objects.
static int anotherFile(void) {
    hid_t access = H5Pcreate(H5P_FILE_ACCESS);
    H5Pset_fapl_core(access, 1 << 16, 0);
    hid_t file = H5Fcreate("another", H5F_ACC_TRUNC, H5P_DEFAULT, access);
    H5Pclose(access);
    return H5Fflush(file, H5F_SCOPE_GLOBAL) >= 0 && H5Fclose(file) >= 0;
}

// The disk is full when the file closes, and the object is closed after it (or, with a strong close, by it).
static int fullDisk(int kind, int strong) {
    int seven = 7;
    char path[] = "/tmp/formato-hdf5-closes-XXXXXX";
    close(mkstemp(path));
    hid_t access = H5Pcreate(H5P_FILE_ACCESS), space = H5Screate(H5S_SCALAR), object = H5I_INVALID_HID;
    if (strong) H5Pset_fclose_degree(access, H5F_CLOSE_STRONG);
    hid_t file = H5Fcreate(path, H5F_ACC_TRUNC, H5P_DEFAULT, access);
    unlink(path);
    if (kind == GROUP || kind == OBJECT) object = H5Gcreate2(file, "group", H5P_DEFAULT, H5P_DEFAULT, H5P_DEFAULT);
    if (kind == ATTRIBUTE) {
        object = H5Acreate2(file, "attribute", H5T_NATIVE_INT, space, H5P_DEFAULT, H5P_DEFAULT);
        H5Awrite(object, H5T_NATIVE_INT, &seven);
    }
    if (kind == DATATYPE) {
        object = H5Tcopy(H5T_NATIVE_INT);
        H5Tcommit2(file, "type", object, H5P_DEFAULT, H5P_DEFAULT, H5P_DEFAULT);
    }
    if (kind == DATASET) {
        object = H5Dcreate2(file, "dataset", H5T_NATIVE_INT, space, H5P_DEFAULT, H5P_DEFAULT, H5P_DEFAULT);
        H5Dwrite(object, H5T_NATIVE_INT, H5S_ALL, H5S_ALL, H5P_DEFAULT, &seven);
    }
    if (object < 0) return 0;
    struct rlimit nothing = {0, 0};
    signal(SIGXFSZ, SIG_IGN);
    setrlimit(RLIMIT_FSIZE, &nothing);
    herr_t closed = H5Fclose(file);
    herr_t last = kind == GROUP ? H5Gclose(object) : kind == ATTRIBUTE ? H5Aclose(object) : kind == DATATYPE ? H5Tclose(object)
                : kind == DATASET ? H5Dclose(object) : H5Oclose(object);
    // The failure is told, by the one or the other.
    return (closed < 0 || last < 0) && anotherFile();
}

// A chunk that its filter refuses to write.
static int refusedChunk(int strong) {
    static const int numbers[100];
    const hsize_t extent = 100;
    const H5Z_class2_t refusing = {H5Z_CLASS_T_VERS, 300, 1, 1, "refusing", NULL, NULL, refusingFilter};
    H5Zregister(&refusing);
    hid_t access = H5Pcreate(H5P_FILE_ACCESS), creation = H5Pcreate(H5P_DATASET_CREATE), space = H5Screate_simple(1, &extent, NULL);
    H5Pset_fapl_core(access, 1 << 16, 0);
    if (strong) H5Pset_fclose_degree(access, H5F_CLOSE_STRONG);
    H5Pset_chunk(creation, 1, &extent);
    H5Pset_filter(creation, 300, H5Z_FLAG_MANDATORY, 0, NULL);
    hid_t file = H5Fcreate("refused", H5F_ACC_TRUNC, H5P_DEFAULT, access);
    hid_t dataset = H5Dcreate2(file, "dataset", H5T_NATIVE_INT, space, H5P_DEFAULT, creation, H5P_DEFAULT);
    if (H5Dwrite(dataset, H5T_NATIVE_INT, H5S_ALL, H5S_ALL, H5P_DEFAULT, numbers) < 0) return 0;
    refuses = 1;
    herr_t closed = strong ? H5Fclose(file) : H5Oclose(dataset);
    return closed < 0 && anotherFile() && (strong || H5Fclose(file) >= 0);
}

// Copying a dataset that is open, with a filter that makes its chunks small and the chunks still in the cache. The file is whole.
static int copyOfOpen(void) {
    enum { COUNT = 4 * 65536 };
    static int numbers[COUNT], read[COUNT];
    const hsize_t extent = COUNT, chunk = 65536;
    for (int i = 0; i < COUNT; i++) numbers[i] = i % 3;
    hid_t access = H5Pcreate(H5P_FILE_ACCESS), creation = H5Pcreate(H5P_DATASET_CREATE), space = H5Screate_simple(1, &extent, NULL);
    H5Pset_fapl_core(access, 1 << 16, 0);
    H5Pset_chunk(creation, 1, &chunk);
    H5Pset_scaleoffset(creation, H5Z_SO_INT, 0);
    hid_t file = H5Fcreate("copy", H5F_ACC_TRUNC, H5P_DEFAULT, access);
    hid_t dataset = H5Dcreate2(file, "dataset", H5T_NATIVE_INT, space, H5P_DEFAULT, creation, H5P_DEFAULT);
    if (H5Dwrite(dataset, H5T_NATIVE_INT, H5S_ALL, H5S_ALL, H5P_DEFAULT, numbers) < 0 || H5Fflush(file, H5F_SCOPE_GLOBAL) < 0) return 0;
    if (H5Ocopy(file, "dataset", file, "copy", H5P_DEFAULT, H5P_DEFAULT) < 0) return 0;
    hid_t copy = H5Dopen2(file, "copy", H5P_DEFAULT);
    return H5Dread(copy, H5T_NATIVE_INT, H5S_ALL, H5S_ALL, H5P_DEFAULT, read) >= 0 && memcmp(numbers, read, sizeof read) == 0
        && H5Dclose(copy) >= 0 && H5Dclose(dataset) >= 0 && H5Fclose(file) >= 0;
}

// 3 times 6148914691236517206 chunks are 2 when counted in 64 bits, and the index has room for those 2, not for number 1,000,000,000.
static int countThatWraps(void) {
    int seven = 7;
    const hsize_t extent[2] = {3, 6148914691236517206}, chunk[2] = {1, 1}, start[2] = {0, 1000000000}, one[2] = {1, 1};
    hid_t access = H5Pcreate(H5P_FILE_ACCESS), creation = H5Pcreate(H5P_DATASET_CREATE);
    H5Pset_fapl_core(access, 1 << 16, 0);
    H5Pset_libver_bounds(access, H5F_LIBVER_LATEST, H5F_LIBVER_LATEST);
    H5Pset_chunk(creation, 2, chunk);
    hid_t file = H5Fcreate("wraps", H5F_ACC_TRUNC, H5P_DEFAULT, access);
    hid_t space = H5Screate_simple(2, extent, NULL), memory = H5Screate(H5S_SCALAR);
    hid_t dataset = H5Dcreate2(file, "dataset", H5T_NATIVE_INT, space, H5P_DEFAULT, creation, H5P_DEFAULT);
    H5Sselect_hyperslab(space, H5S_SELECT_SET, start, NULL, one, NULL);
    // The chunk goes into the cache first, so that the failure is told at the latest on closing.
    herr_t wrote = H5Dwrite(dataset, H5T_NATIVE_INT, memory, space, H5P_DEFAULT, &seven);
    herr_t closed = H5Dclose(dataset);
    return (dataset < 0 || wrote < 0 || closed < 0) && anotherFile();
}

int main(void) {
    int bad = 0;
    for (int test = 0; test < 2 * KINDS + 2; test++) {
        const int strong = test % 2, kind = test / 2;
        fflush(stdout);
        pid_t child = fork();
        if (child == 0) {
            H5Eset_auto2(H5E_DEFAULT, NULL, NULL);
            return !(kind < KINDS ? fullDisk(kind, strong) : refusedChunk(strong));
        }
        int status = 1;
        waitpid(child, &status, 0);
        printf("closes: %s, %s%s\n", kind < KINDS ? names[kind] : "dataset with a refused chunk", strong ? "closed by the file" : "closed last",
               status ? ": FAILED" : "");
        bad |= status != 0;
    }
    int (*const others[])(void) = {copyOfOpen, countThatWraps};
    const char *const what[] = {"copy of a compressed dataset that is open", "more chunks than 64 bits can count"};
    for (int test = 0; test < 2; test++) {
        fflush(stdout);
        pid_t child = fork();
        if (child == 0) {
            H5Eset_auto2(H5E_DEFAULT, NULL, NULL);
            return !others[test]();
        }
        int status = 1;
        waitpid(child, &status, 0);
        printf("closes: %s%s\n", what[test], status ? ": FAILED" : "");
        bad |= status != 0;
    }
    return bad;
}
