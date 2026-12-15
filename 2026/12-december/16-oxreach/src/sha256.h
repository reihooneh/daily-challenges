#ifndef OXREACH_SHA256_H
#define OXREACH_SHA256_H
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
void sha256(const void *data, size_t len, uint8_t out[32]);
void base64(FILE *f, const uint8_t *p, size_t n);
#endif
