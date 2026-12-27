#include "CProtectedFile.h"
#include <fcntl.h>

int resticbar_make_protected_file(const char *path, int protection_class) {
    return open_dprotected_np(path, O_RDWR | O_CREAT | O_EXCL, protection_class, 0, 0600);
}
