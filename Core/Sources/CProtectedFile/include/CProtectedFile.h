#ifndef CPROTECTEDFILE_H
#define CPROTECTEDFILE_H

/// Makes a new file of the given data protection class, for the owner alone, and returns it open for reading and
/// writing, or -1. For tests: macOS keeps a file of class 6 closed to every program but the one that made it.
/// Swift can't call open_dprotected_np itself, since its last argument is a variable one.
int resticbar_make_protected_file(const char *path, int protection_class);

#endif
