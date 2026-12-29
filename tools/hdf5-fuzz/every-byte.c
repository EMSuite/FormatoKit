// Every byte of a small HDF5 file set to eight other values, one at a time, each file given to fuzz.c (EMSuite/FormatoKit#214).
//
//   FUZZ_MODE is the first argument:  every-byte <r|w|d|c> <file>            all cases
//                                     every-byte <r|w|d|c> <file> <case>     one of them, to look at a fault
//
// What random damage seldom hits is hit here for certain: each field of each kind of index, with the values that go wrong most often. The
// cases run 400 to a child process, so that a crash costs one case. DEAD is a crash, HANG more than 40 s; the script fails on both.
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

#define VALUES 8

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);
int LLVMFuzzerInitialize(int *count, char ***arguments) __attribute__((weak));
size_t LLVMFuzzerMutate(uint8_t *data, size_t size, size_t most) { return size; }   // fuzz.c may ask for it

static uint8_t valueOf(long number, uint8_t was) {
    const uint8_t values[VALUES] = {0, 1, 0xff, 0x7f, was ^ 0x80, was + 1, was - 1, was ^ 0x10};
    return values[number];
}

// In the middle of a run of zeros, which is unused space: only its edges are changed.
static int isUnused(const uint8_t *file, long size, long at) {
    if (at < 8 || at >= size - 8) return 0;
    for (long i = at - 7; i <= at + 7; i++)
        if (file[i]) return 0;
    return 1;
}

int main(int count, char **arguments) {
    if (count < 3) return 2;
    setenv("FUZZ_MODE", arguments[1], 1);
    if (LLVMFuzzerInitialize) LLVMFuzzerInitialize(&count, &arguments);
    FILE *stream = fopen(arguments[2], "rb");
    if (!stream) return 2;
    fseek(stream, 0, SEEK_END);
    long size = ftell(stream);
    rewind(stream);
    uint8_t *whole = malloc(size), *changed = malloc(size);
    if (fread(whole, 1, size, stream) != (size_t)size) return 2;
    fclose(stream);
    // Shared with the children: the case that is running, and how many ran.
    volatile long *shared = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    long first = count > 3 ? atol(arguments[3]) : 0, end = count > 3 ? first + 1 : size * VALUES, dead = 0, hang = 0;
    for (long next = first; next < end; next = shared[0] + 1) {
        shared[0] = next;
        fflush(stdout);
        pid_t child = fork();
        if (!child) {
            for (long number = next, ran = 0; number < end && ran < 400; number++) {
                long at = number / VALUES;
                shared[0] = number;
                if (isUnused(whole, size, at) || valueOf(number % VALUES, whole[at]) == whole[at]) continue;
                memcpy(changed, whole, size);
                changed[at] = valueOf(number % VALUES, whole[at]);
                ran++;
                shared[1]++;
                alarm(40);
                LLVMFuzzerTestOneInput(changed, size);
            }
            _exit(0);
        }
        int status;
        waitpid(child, &status, 0);
        if (WIFEXITED(status) && WEXITSTATUS(status) == 0) continue;
        int isHang = WIFSIGNALED(status) && WTERMSIG(status) == SIGALRM;
        isHang ? hang++ : dead++;
        printf("%s %s %s case %ld, byte %ld\n", isHang ? "HANG" : "DEAD", arguments[1], arguments[2], (long)shared[0], (long)shared[0] / VALUES);
    }
    const char *name = strrchr(arguments[2], '/');
    printf("%s %s: %ld cases, %ld dead, %ld hang\n", arguments[1], name ? name + 1 : arguments[2], (long)shared[1], dead, hang);
    return dead || hang;
}
