#ifndef AKAOS_LIBC_ASM_BYTEORDER_H
#define AKAOS_LIBC_ASM_BYTEORDER_H

#include <endian.h>

#ifndef __LITTLE_ENDIAN
#define __LITTLE_ENDIAN 1234
#endif
#ifndef __BIG_ENDIAN
#define __BIG_ENDIAN 4321
#endif
#ifndef __BYTE_ORDER
#define __BYTE_ORDER __LITTLE_ENDIAN
#endif

#endif
