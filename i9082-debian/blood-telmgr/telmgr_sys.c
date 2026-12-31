/* telmgr_sys.c - C shim for the two /dev/bcm_irpc ioctls whose argument
 * struct embeds a user pointer (READ_BUFFER.buf, TX_BUFFER.buf).
 *
 * Blood's public std has no "address of a Vec buffer" operation, so the
 * pointer is handed to C as a slice and packed here into the 32-bit ABI
 * layout the GT-I9082 kernel expects (the same layouts as telmgr.c).
 * Everything else (protocol, XDR, control flow) is pure Blood in
 * main.blood. On a 64-bit host the pointer is truncated to 32 bits,
 * exactly like the phone's 32-bit ABI; see README.md.
 */
#include <stddef.h>
#include <stdint.h>
#include <sys/ioctl.h>

struct ubuf32 {
    uint8_t id;
    uint32_t buf;
    uint32_t len;
    uint32_t handle;
    uint32_t ret;
    uint32_t iftype;
    uint8_t channel;
};

struct tx32 {
    uint8_t id;
    uint32_t iftype;
    uint8_t channel;
    uint32_t handle;
    uint8_t ctx1;
    uint16_t ctx2;
    uint32_t buf;
    uint16_t len;
};

_Static_assert(sizeof(struct ubuf32) == 28, "ubuf32 layout");
_Static_assert(sizeof(struct tx32) == 28, "tx32 layout");

int telmgr_read_buffer(int fd, unsigned long req, unsigned int id,
                       unsigned char *out, size_t out_len,
                       unsigned int len, unsigned int handle)
{
    struct ubuf32 a = {0};
    (void)out_len;
    a.id = (uint8_t)id;
    a.buf = (uint32_t)(uintptr_t)out;
    a.len = len;
    a.handle = handle;
    return ioctl(fd, req, &a);
}

int telmgr_tx_buffer(int fd, unsigned long req, unsigned int id,
                     unsigned int iftype, unsigned int channel,
                     unsigned int handle, unsigned int ctx1,
                     unsigned int ctx2, const unsigned char *msg,
                     size_t msg_len, unsigned int len)
{
    struct tx32 a = {0};
    (void)msg_len;
    a.id = (uint8_t)id;
    a.iftype = iftype;
    a.channel = (uint8_t)channel;
    a.handle = handle;
    a.ctx1 = (uint8_t)ctx1;
    a.ctx2 = (uint16_t)ctx2;
    a.buf = (uint32_t)(uintptr_t)msg;
    a.len = (uint16_t)len;
    return ioctl(fd, req, &a);
}
