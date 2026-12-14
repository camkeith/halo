#include <unistd.h>

// Loaded only by the credential-free runtime fixture, never linked into Halo.
__attribute__((constructor)) static void stop_before_main(void) {
    static const char marker[] = "halo lane probe: stopped before main\n";
    if (write(STDOUT_FILENO, marker, sizeof(marker) - 1) != sizeof(marker) - 1) {
        _exit(87);
    }
    _exit(86);
}