#include "CFileIcons.h"

static const unsigned char bytes[] = {
#embed "icons.bin"
};
const unsigned char *const file_icons = bytes;
const size_t file_icons_length = sizeof(bytes);
