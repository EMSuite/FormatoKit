// A dataset, a group, an attribute or a named datatype whose last write fails when it is closed (EMSuite/FormatoKit#214). HDF5 2.1.1 as
// released keeps the ID of what it has just let go of, and ends the process at the next flush, the next close or when it quits. Each case
// runs in a process of its own, because the fault can wait for the process to end.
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
    return bad;
}
