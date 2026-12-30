/* telmgr.c - Milestone 1: read-only SIM queries over Broadcom CAPI2 RPC (BCM28155).
 *
 * Sources for the protocol:
 *  - ioctl ABI, send/receive path: GT-I9082 kernel, rpc_ipc_kernel.{c,h}, rpc_CIB/arpc
 *  - message IDs: include/linux/broadcom/taskmsgs.h (matches libcapi2.so)
 *  - request envelope, ClientInfo, response payloads: disassembly of the stock
 *    libcapi2.so / librpc.so / libbrcm_ril.so for GT-I9082
 *
 * Build: zig cc -target arm-linux-musleabihf -O2 -static -o telmgr telmgr.c
 */
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define DEV "/dev/bcm_irpc"
#define IF_CAPI2 0u
#define TXSZ 2048u
#define RXMAX 65536u

/* All kernel pointers/enums are 32 bit on this ABI. */
typedef struct { uint8_t id; uint32_t iftype, data_cb, flow_cb, notify_cb; } reg_t;
typedef struct { uint8_t id; uint32_t iftype; } dereg_t;
typedef struct { uint8_t id; uint32_t wait_ms; uint8_t empty; } poll_t;
typedef struct { uint32_t iftype; uint8_t channel; uint32_t handle, len; uint8_t id;
                 uint32_t type, event, data_cb, flow_cb, notify_cb; } rx_t;
typedef struct { uint8_t id; uint32_t buf, len, handle, ret, iftype; uint8_t channel; } ubuf_t;
typedef struct { uint32_t handle, ret; uint8_t id; } free_t;
typedef struct { uint32_t type, iftype, handle, in1, in2, out, result; } cmd_t;
typedef struct { uint32_t iftype, size; uint8_t channel; uint32_t wait, handle, offset, alloc; } aptr_t;
typedef struct { uint8_t id; uint32_t iftype; uint8_t channel; uint32_t handle;
                 uint8_t ctx1; uint16_t ctx2; uint32_t buf; uint16_t len; } tx_t;

_Static_assert(sizeof(reg_t) == 20, "reg");
_Static_assert(sizeof(dereg_t) == 8, "dereg");
_Static_assert(sizeof(poll_t) == 12, "poll");
_Static_assert(sizeof(rx_t) == 40, "rx");
_Static_assert(sizeof(ubuf_t) == 28, "ubuf");
_Static_assert(sizeof(free_t) == 12, "free");
_Static_assert(sizeof(cmd_t) == 28, "cmd");
_Static_assert(sizeof(aptr_t) == 28, "aptr");
_Static_assert(sizeof(tx_t) == 28, "tx");

#define IOC_REGISTER   _IOWR(0xFA, 1, reg_t)
#define IOC_FREE       _IOWR(0xFA, 3, free_t)
#define IOC_RX         _IOWR(0xFA, 4, rx_t)
#define IOC_READ       _IOWR(0xFA, 5, ubuf_t)
#define IOC_CMD        _IOWR(0xFA, 9, cmd_t)
#define IOC_POLL       _IOWR(0xFA, 10, poll_t)
#define IOC_DEREGISTER _IOWR(0xFA, 11, dereg_t)
#define IOC_ALLOC_PTR  _IOWR(0xFA, 14, aptr_t)
#define IOC_TX         _IOWR(0xFA, 15, tx_t)
#define CMD_GET_MAX_IPC_SIZE 11u

enum { PIN_REQUIRED, PRESENT, PIN_STATUS, IMSI, ICCID, NQUERY };
static const struct { const char *name; uint32_t req, rsp; } Q[NQUERY] = {
    { "SIM_PIN_REQUIRED", 0x405A, 0x405B },
    { "SIM_PRESENT",      0x4060, 0x4061 },
    { "SIM_PIN_STATUS",   0x408C, 0x408D },
    { "SIM_IMSI",         0x4090, 0x4091 },
    { "SIM_ICCID",        0x40D4, 0x40D5 },
};

static int fd = -1;
static uint8_t cid;
static uint8_t *shm;
static uint32_t shm_size;
static uint8_t rxbuf[RXMAX];

static void logf_(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void logf_(const char *fmt, ...)
{
    struct timespec t;
    va_list ap;
    clock_gettime(CLOCK_MONOTONIC, &t);
    fprintf(stderr, "[%ld.%03ld] ", (long)t.tv_sec, t.tv_nsec / 1000000);
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fputc('\n', stderr);
}

static void hexdump(const char *tag, const uint8_t *p, uint32_t n)
{
    fprintf(stderr, "  %s (%u bytes)\n", tag, n);
    for (uint32_t i = 0; i < n; i += 16) {
        fprintf(stderr, "    %04x:", i);
        for (uint32_t j = i; j < i + 16 && j < n; j++)
            fprintf(stderr, " %02x", p[j]);
        fputc('\n', stderr);
    }
}

static int xioctl(unsigned long req, void *arg, const char *name)
{
    int r = ioctl(fd, req, arg);
    int e = errno;
    if (r < 0)
        logf_("ioctl %s (0x%08lx) FAILED: %s (%d)", name, req, strerror(e), e);
    else if (req != IOC_POLL)
        logf_("ioctl %s (0x%08lx) ok", name, req);
    errno = e;
    return r;
}

/* ---- XDR: every integer, enum and uint8 is one big-endian 32-bit word ---- */
typedef struct { uint8_t *p; uint32_t len, pos; int bad; } xdr_t;

static void put32(xdr_t *x, uint32_t v)
{
    if (x->pos + 4 > x->len) { x->bad = 1; return; }
    x->p[x->pos++] = v >> 24;
    x->p[x->pos++] = v >> 16;
    x->p[x->pos++] = v >> 8;
    x->p[x->pos++] = v;
}

static uint32_t get32(xdr_t *x)
{
    if (x->pos + 4 > x->len) { x->bad = 1; return 0; }
    uint32_t v = (uint32_t)x->p[x->pos] << 24 | (uint32_t)x->p[x->pos + 1] << 16 |
                 (uint32_t)x->p[x->pos + 2] << 8 | x->p[x->pos + 3];
    x->pos += 4;
    return v;
}

static void get_opaque(xdr_t *x, uint8_t *out, uint32_t n)
{
    uint32_t padded = (n + 3) & ~3u;
    if (x->pos + padded > x->len) { x->bad = 1; memset(out, 0, n); return; }
    memcpy(out, x->p + x->pos, n);
    x->pos += padded;
}

/* RPC_InternalMsg_t { msgType, clientIndex, tid, clientID, msgId,
 *   ptr -> CAPI2_ReqRep_t { clientId, reqId, rspId, result,
 *                           ClientInfo{clientId, tid, ref, simId, tid}, args },
 *   reqXdrClientId }.  The Milestone 1 queries take no args. */
static uint32_t build_request(uint8_t *out, uint32_t cap, int q, unsigned sim,
                              uint32_t tid, uint32_t ref)
{
    xdr_t x = { out, cap, 0, 0 };
    put32(&x, 0);           /* msgType = REQUEST */
    put32(&x, 1);           /* clientIndex (local table slot, echoed) */
    put32(&x, tid);
    put32(&x, cid);
    put32(&x, Q[q].req);
    put32(&x, 1);           /* payload pointer present */
    put32(&x, cid);
    put32(&x, Q[q].req);
    put32(&x, Q[q].rsp);
    put32(&x, 0);           /* result */
    put32(&x, cid);         /* ClientInfo */
    put32(&x, tid);
    put32(&x, ref);
    put32(&x, sim);         /* 1 = SIM1, 2 = SIM2 */
    put32(&x, tid);
    put32(&x, cid);         /* reqXdrClientId */
    return x.bad ? 0 : x.pos;
}

/* ---- transport ---- */
static int send_request(int q, unsigned sim, uint32_t tid)
{
    uint8_t msg[256], back[256];
    uint32_t len = build_request(msg, sizeof msg, q, sim, tid, tid | 0x80000000u);
    if (!len)
        return -1;

    logf_("TX %s msgId=0x%04x tid=%u sim=%u", Q[q].name, Q[q].req, tid, sim);
    hexdump("request", msg, len);

    aptr_t a = { .iftype = IF_CAPI2, .size = TXSZ, .channel = 0, .wait = 0 };
    if (xioctl(IOC_ALLOC_PTR, &a, "ALLOC_BUFFER_PTR") < 0)
        return -1;
    logf_("  handle=0x%08x offset=0x%x alloc=%u", a.handle, a.offset, a.alloc);
    if (!a.handle || a.offset >= shm_size || len > shm_size - a.offset) {
        logf_("bad buffer from kernel, not sending");
        return -1;
    }

    /* Uncached mapping: copy byte-wise to avoid unaligned access faults. */
    volatile uint8_t *dst = shm + a.offset;
    for (uint32_t i = 0; i < len; i++)
        dst[i] = msg[i];
    __sync_synchronize();

    /* Verify through the kernel that we wrote into the right buffer. */
    ubuf_t rd = { .id = cid, .buf = (uint32_t)(uintptr_t)back, .len = len,
                  .handle = a.handle };
    if (xioctl(IOC_READ, &rd, "READ_BUFFER(verify)") < 0)
        return -1;
    if (memcmp(msg, back, len)) {
        hexdump("kernel view differs", back, len);
        logf_("mmap offset is wrong for this kernel; not sending");
        return -1;
    }

    tx_t t = { .id = cid, .iftype = IF_CAPI2, .channel = cid, .handle = a.handle,
               .ctx1 = cid, .ctx2 = (uint16_t)Q[q].req,
               .buf = (uint32_t)(uintptr_t)msg, .len = (uint16_t)len };
    return xioctl(IOC_TX, &t, "TX_BUFFER");
}

/* returns >0 length of a data packet, 0 nothing, -1 fatal */
static int receive(uint32_t wait_ms)
{
    poll_t p = { .id = cid, .wait_ms = wait_ms };
    if (xioctl(IOC_POLL, &p, "POLL") < 0)
        return errno == EINTR ? 0 : -1;
    if (p.empty)
        return 0;

    rx_t r = { .id = cid };
    if (xioctl(IOC_RX, &r, "RX_BUFFER") < 0)
        return errno == EAGAIN ? 0 : -1;
    logf_("RX handle=0x%08x len=%u type=%u if=%u ch=%u", r.handle, r.len, r.type,
          r.iftype, r.channel);
    if (r.type == 2) {
        logf_("CP RESET notification, exiting");
        return -1;
    }
    if (r.type != 0 || !r.handle)
        return 0;

    uint32_t n = r.len > RXMAX ? RXMAX : r.len;
    ubuf_t rd = { .id = cid, .buf = (uint32_t)(uintptr_t)rxbuf, .len = n,
                  .handle = r.handle };
    int ok = xioctl(IOC_READ, &rd, "READ_BUFFER") == 0;
    free_t f = { .handle = r.handle, .id = cid };
    xioctl(IOC_FREE, &f, "FREE_BUFFER");
    if (!ok)
        return 0;
    hexdump("response", rxbuf, n);
    return (int)n;
}

/* ---- decoding ---- */
struct sim { int have[NQUERY]; uint32_t val[NQUERY]; char imsi[17], iccid[22]; };

static void clean_string(char *d, const uint8_t *s, int n)
{
    int i = 0;
    for (; i < n && s[i]; i++)
        d[i] = (s[i] >= 0x20 && s[i] < 0x7f) ? (char)s[i] : '?';
    d[i] = 0;
}

/* returns 1 if this packet is the answer to (q, tid) */
static int decode(uint32_t n, int q, uint32_t tid, struct sim *s)
{
    xdr_t x = { rxbuf, n, 0, 0 };
    uint32_t type = get32(&x), index = get32(&x), htid = get32(&x),
             hcid = get32(&x), id = get32(&x), present = get32(&x);
    if (x.bad) { logf_("  short packet"); return 0; }
    logf_("  msgType=%u clientIndex=%u tid=%u clientID=%u msgId=0x%04x payload=%u",
          type, index, htid, hcid, id, present);

    if (q < 0 || htid != tid || id != Q[q].rsp) {
        logf_("  not the awaited response (ACK or unsolicited); left undecoded");
        return 0;
    }
    if (!present) { logf_("  %s: empty payload", Q[q].name); return 1; }

    uint32_t ecid = get32(&x), ereq = get32(&x), ersp = get32(&x), result = get32(&x);
    uint32_t cc = get32(&x), ctid = get32(&x), ref = get32(&x), sim = get32(&x),
             ctid2 = get32(&x);
    logf_("  envelope clientId=%u req=0x%x rsp=0x%x result=%u; ClientInfo id=%u "
          "tid=%u ref=0x%x sim=%u tid=%u",
          ecid, ereq, ersp, result, cc, ctid, ref, sim, ctid2);
    if (x.bad) { logf_("  truncated envelope"); return 1; }
    if (result != 0) {
        logf_("  %s: CP returned error result %u", Q[q].name, result);
        return 1;
    }

    uint8_t raw[24];
    switch (q) {
    case IMSI:
        if (!get32(&x)) { logf_("  IMSI: null"); return 1; }
        get_opaque(&x, raw, 16);
        if (!x.bad) clean_string(s->imsi, raw, 16);
        break;
    case ICCID:
        get_opaque(&x, raw, 21);
        if (!x.bad) clean_string(s->iccid, raw, 21);
        break;
    default:
        s->val[q] = get32(&x);
        break;
    }
    if (x.bad) { logf_("  truncated payload"); return 1; }
    s->have[q] = 1;
    return 1;
}

static int query(int q, unsigned sim, struct sim *s)
{
    static uint32_t tid;
    if (!tid)
        tid = (uint32_t)(getpid() & 0x7fff) << 8;
    tid++;
    if (send_request(q, sim, tid) < 0)
        return -1;

    struct timespec a, b;
    clock_gettime(CLOCK_MONOTONIC, &a);
    do {
        int n = receive(500);
        if (n < 0)
            return -1;
        if (n > 0 && decode((uint32_t)n, q, tid, s))
            return 0;
        clock_gettime(CLOCK_MONOTONIC, &b);
    } while (b.tv_sec - a.tv_sec < 6);
    logf_("%s: TIMEOUT, no response", Q[q].name);
    return 0;
}

static void report(unsigned sim, const struct sim *s)
{
    printf("\n=== SIM%u ===\n", sim);
    if (s->have[PRESENT])
        printf("present (raw SIMPresent_t): %u\n", s->val[PRESENT]);
    else
        printf("present: no answer\n");
    if (s->have[PIN_REQUIRED])
        printf("PIN required: %s\n", s->val[PIN_REQUIRED] ? "YES" : "no");
    else
        printf("PIN required: no answer\n");
    if (s->have[PIN_STATUS])
        printf("PIN status (raw SIM_PIN_Status_t): %u%s\n", s->val[PIN_STATUS],
               s->val[PIN_STATUS] == 0 ? " (ready)" : " (not ready)");
    else
        printf("PIN status: no answer\n");
    printf("IMSI: %s\n", s->have[IMSI] ? s->imsi : "not available");
    printf("ICCID: %s\n", s->have[ICCID] ? s->iccid : "not available");
}

int main(int argc, char **argv)
{
    unsigned sim = 1, listen_s = 0;
    int dry = 0, rc = 1;

    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--sim") && i + 1 < argc)
            sim = (unsigned)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--listen") && i + 1 < argc)
            listen_s = (unsigned)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--dry-run"))
            dry = 1;
        else {
            fprintf(stderr, "usage: %s [--sim 1|2] [--listen SECONDS] [--dry-run]\n",
                    argv[0]);
            return 2;
        }
    }
    if (sim != 1 && sim != 2) {
        fprintf(stderr, "--sim must be 1 or 2\n");
        return 2;
    }

    if (dry) {
        uint8_t m[256];
        cid = 70;
        for (int q = 0; q < NQUERY; q++) {
            uint32_t n = build_request(m, sizeof m, q, sim, 0x100 + q,
                                       0x80000100u + q);
            logf_("dry-run %s", Q[q].name);
            hexdump("request", m, n);
        }
        return 0;
    }

    fd = open(DEV, O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        logf_("open %s: %s", DEV, strerror(errno));
        return 1;
    }

    cmd_t c = { .type = CMD_GET_MAX_IPC_SIZE };
    if (xioctl(IOC_CMD, &c, "PKT_CMD(GET_MAX_IPC_SIZE)") < 0)
        goto out;
    shm_size = c.out;
    logf_("IPC shared memory size: 0x%x", shm_size);
    if (shm_size < 0x10000 || shm_size > 0x2000000) {
        logf_("implausible IPC size, refusing to mmap");
        goto out;
    }
    shm = mmap(NULL, shm_size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (shm == MAP_FAILED) {
        logf_("mmap: %s", strerror(errno));
        shm = NULL;
        goto out;
    }

    /* 60..91 is the only range REG_MSGS accepts; we do not call REG_MSGS,
     * so unsolicited messages reach us unfiltered. */
    for (cid = 70; cid <= 91; cid++) {
        reg_t r = { .id = cid, .iftype = IF_CAPI2 };
        if (xioctl(IOC_REGISTER, &r, "REGISTER_DATA_IND") == 0)
            break;
        if (errno != EBUSY)
            goto out;
    }
    if (cid > 91) {
        logf_("no free client id");
        goto out;
    }
    logf_("registered clientId=%u on INTERFACE_CAPI2", cid);

    struct sim s;
    memset(&s, 0, sizeof s);
    static const int order[] = { PRESENT, PIN_REQUIRED, PIN_STATUS, ICCID, IMSI };
    for (unsigned i = 0; i < NQUERY; i++) {
        int q = order[i];
        if (q == IMSI && s.have[PIN_REQUIRED] && s.val[PIN_REQUIRED]) {
            logf_("PIN required: skipping IMSI (no PIN is ever sent)");
            continue;
        }
        if (query(q, sim, &s) < 0)
            goto dereg;
    }
    report(sim, &s);
    rc = 0;
    for (int q = 0; q < NQUERY; q++)
        if (s.have[q])
            goto listen;
    rc = 3; /* transport worked but the CP answered nothing */

listen:
    if (listen_s) {
        logf_("listening %u s for unsolicited messages", listen_s);
        time_t end = time(NULL) + listen_s;
        while (time(NULL) < end) {
            int n = receive(1000);
            if (n < 0)
                break;
            if (n > 0)
                decode((uint32_t)n, -1, 0, &s);
        }
    }
dereg: {
        dereg_t d = { .id = cid, .iftype = IF_CAPI2 };
        xioctl(IOC_DEREGISTER, &d, "DEREGISTER_DATA_IND");
    }
out:
    if (shm)
        munmap(shm, shm_size);
    close(fd);
    return rc;
}
