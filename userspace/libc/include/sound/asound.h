#ifndef _SOUND_ASOUND_H
#define _SOUND_ASOUND_H

#include <linux/ioctl.h>
#include <linux/types.h>
#include <asm/byteorder.h>
#include <endian.h>
#include <stdlib.h>
#include <time.h>

typedef int __bitwise snd_ctl_elem_type_t;
#define SNDRV_CTL_ELEM_TYPE_NONE       ((snd_ctl_elem_type_t)0)
#define SNDRV_CTL_ELEM_TYPE_BOOLEAN    ((snd_ctl_elem_type_t)1)
#define SNDRV_CTL_ELEM_TYPE_INTEGER    ((snd_ctl_elem_type_t)2)
#define SNDRV_CTL_ELEM_TYPE_ENUMERATED ((snd_ctl_elem_type_t)3)
#define SNDRV_CTL_ELEM_TYPE_BYTES      ((snd_ctl_elem_type_t)4)
#define SNDRV_CTL_ELEM_TYPE_IEC958     ((snd_ctl_elem_type_t)5)
#define SNDRV_CTL_ELEM_TYPE_INTEGER64  ((snd_ctl_elem_type_t)6)

typedef int __bitwise snd_ctl_elem_iface_t;
#define SNDRV_CTL_ELEM_IFACE_CARD      ((snd_ctl_elem_iface_t)0)
#define SNDRV_CTL_ELEM_IFACE_HWDEP     ((snd_ctl_elem_iface_t)1)
#define SNDRV_CTL_ELEM_IFACE_MIXER     ((snd_ctl_elem_iface_t)2)
#define SNDRV_CTL_ELEM_IFACE_PCM       ((snd_ctl_elem_iface_t)3)
#define SNDRV_CTL_ELEM_IFACE_RAWMIDI   ((snd_ctl_elem_iface_t)4)
#define SNDRV_CTL_ELEM_IFACE_TIMER     ((snd_ctl_elem_iface_t)5)
#define SNDRV_CTL_ELEM_IFACE_SEQUENCER ((snd_ctl_elem_iface_t)6)

#define SNDRV_CTL_ELEM_ID_NAME_MAXLEN 44

struct snd_aes_iec958 {
    unsigned char status[24];
    unsigned char subcode[147];
    unsigned char pad;
    unsigned char dig_subframe[4];
};

struct snd_ctl_elem_id {
    unsigned int numid;
    snd_ctl_elem_iface_t iface;
    unsigned int device;
    unsigned int subdevice;
    unsigned char name[SNDRV_CTL_ELEM_ID_NAME_MAXLEN];
    unsigned int index;
};

struct snd_ctl_elem_list {
    unsigned int offset;
    unsigned int space;
    unsigned int used;
    unsigned int count;
    struct snd_ctl_elem_id *pids;
    unsigned char reserved[50];
};

struct snd_ctl_elem_info {
    struct snd_ctl_elem_id id;
    snd_ctl_elem_type_t type;
    unsigned int access;
    unsigned int count;
    __kernel_pid_t owner;
    union {
        struct {
            long min;
            long max;
            long step;
        } integer;
        struct {
            long long min;
            long long max;
            long long step;
        } integer64;
        struct {
            unsigned int items;
            unsigned int item;
            char name[64];
            __u64 names_ptr;
            unsigned int names_length;
        } enumerated;
        unsigned char reserved[128];
    } value;
    unsigned char reserved[64];
};

struct snd_ctl_elem_value {
    struct snd_ctl_elem_id id;
    unsigned int indirect : 1;
    union {
        union {
            long value[128];
            long *value_ptr;
        } integer;
        union {
            long long value[64];
            long long *value_ptr;
        } integer64;
        union {
            unsigned int item[128];
            unsigned int *item_ptr;
        } enumerated;
        union {
            unsigned char data[512];
            unsigned char *data_ptr;
        } bytes;
        struct snd_aes_iec958 iec958;
    } value;
    unsigned char reserved[128];
};

#define SNDRV_CTL_IOCTL_ELEM_LIST  _IOWR('U', 0x10, struct snd_ctl_elem_list)
#define SNDRV_CTL_IOCTL_ELEM_INFO  _IOWR('U', 0x11, struct snd_ctl_elem_info)
#define SNDRV_CTL_IOCTL_ELEM_READ    _IOWR('U', 0x12, struct snd_ctl_elem_value)
#define SNDRV_CTL_IOCTL_ELEM_WRITE   _IOWR('U', 0x13, struct snd_ctl_elem_value)
#define SNDRV_CTL_IOCTL_ELEM_LOCK    _IOW('U', 0x14, struct snd_ctl_elem_id)
#define SNDRV_CTL_IOCTL_ELEM_UNLOCK  _IOW('U', 0x15, struct snd_ctl_elem_id)
#define SNDRV_CTL_IOCTL_ELEM_ADD     _IOWR('U', 0x17, struct snd_ctl_elem_info)
#define SNDRV_CTL_IOCTL_ELEM_REPLACE _IOWR('U', 0x18, struct snd_ctl_elem_info)
#define SNDRV_CTL_IOCTL_ELEM_REMOVE  _IOWR('U', 0x19, struct snd_ctl_elem_id)

#endif
