#ifndef PIKPAK_LOCAL_CATALOG_H
#define PIKPAK_LOCAL_CATALOG_H
// The caller owns the NUL-terminated response. Free it with free().
char *queryMetadata(char *utf8, int length);
#endif
