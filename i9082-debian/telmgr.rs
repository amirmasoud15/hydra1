// telmgr.rs - Milestone 1: read-only SIM queries over Broadcom CAPI2 RPC (BCM28155).
//
// Rust port of telmgr.c (same CLI, same queries, same safety steps).
// No external crates: the few libc calls the tool needs (open/ioctl/
// mmap/munmap/close) are declared directly as extern "C".
//
// Build for the phone (static ARMv7 musl binary, runs on the GT-I9082):
//   rustup target add arm-unknown-linux-musleabihf
//   rustc --edition 2021 -O --target arm-unknown-linux-musleabihf -o telmgr telmgr.rs
// Build for the host (e.g. to test --dry-run):
//   rustc --edition 2021 -O -o telmgr-rs telmgr.rs
//
// The ioctl structs below use only u8/u16/u32 fields with #[repr(C)],
// so their layout is the phone kernel's 32-bit ABI layout on any host,
// and the _IOWR request numbers computed from them match telmgr.c.

use std::ffi::{c_int, c_ulong, c_void, CString};
use std::io;
use std::os::raw::c_char;
use std::time::{Duration, Instant};
use std::sync::OnceLock;

const DEV: &str = "/dev/bcm_irpc";
const O_RDWR: c_int = 2;
const O_CLOEXEC: c_int = 0o2000000;

const ERR_EINTR: i32 = 4;
const ERR_EAGAIN: i32 = 11;
const ERR_EBUSY: i32 = 16;

const CMD_GET_MAX_IPC_SIZE: u32 = 11;
const IF_CAPI2: u32 = 0;
const TXSZ: u32 = 2048;
const RXMAX: usize = 65536;

// Query kinds, same numbering as telmgr.c.
const Q_PIN_REQUIRED: usize = 0;
const Q_PRESENT: usize = 1;
const Q_PIN_STATUS: usize = 2;
const Q_IMSI: usize = 3;
const Q_ICCID: usize = 4;
const NQUERY: usize = 5;

const QNAMES: [&str; NQUERY] = [
    "SIM_PIN_REQUIRED",
    "SIM_PRESENT",
    "SIM_PIN_STATUS",
    "SIM_IMSI",
    "SIM_ICCID",
];
const QREQ: [u32; NQUERY] = [0x405A, 0x4060, 0x408C, 0x4090, 0x40D4];
const QRSP: [u32; NQUERY] = [0x405B, 0x4061, 0x408D, 0x4091, 0x40D5];

extern "C" {
    fn open(path: *const c_char, flags: c_int) -> c_int;
    fn ioctl(fd: c_int, request: c_ulong, ...) -> c_int;
    fn mmap(addr: *mut c_void, len: usize, prot: c_int, flags: c_int, fd: c_int, offset: i64) -> *mut c_void;
    fn munmap(addr: *mut c_void, len: usize) -> c_int;
    fn close(fd: c_int) -> c_int;
}

// ---- 32-bit ioctl ABI structures (identical layouts to telmgr.c) ----

#[repr(C)]
struct RegT { id: u8, iftype: u32, data_cb: u32, flow_cb: u32, notify_cb: u32 }

#[repr(C)]
struct DeregT { id: u8, iftype: u32 }

#[repr(C)]
struct PollT { id: u8, wait_ms: u32, empty: u8 }

#[repr(C)]
struct RxT {
    iftype: u32,
    channel: u8,
    handle: u32,
    len: u32,
    id: u8,
    ty: u32,
    event: u32,
    data_cb: u32,
    flow_cb: u32,
    notify_cb: u32,
}

#[repr(C)]
struct UbufT { id: u8, buf: u32, len: u32, handle: u32, ret: u32, iftype: u32, channel: u8 }

#[repr(C)]
struct FreeT { handle: u32, ret: u32, id: u8 }

#[repr(C)]
struct CmdT { ty: u32, iftype: u32, handle: u32, in1: u32, in2: u32, out: u32, result: u32 }

#[repr(C)]
struct AptrT { iftype: u32, size: u32, channel: u8, wait: u32, handle: u32, offset: u32, alloc: u32 }

#[repr(C)]
struct TxT {
    id: u8,
    iftype: u32,
    channel: u8,
    handle: u32,
    ctx1: u8,
    ctx2: u16,
    buf: u32,
    len: u16,
}

const fn iowr(nr: c_ulong, size: usize) -> c_ulong {
    0xC000_0000 | ((size as c_ulong) << 16) | (0xFA << 8) | nr
}

const IOC_REGISTER: c_ulong = iowr(1, std::mem::size_of::<RegT>());
const IOC_FREE: c_ulong = iowr(3, std::mem::size_of::<FreeT>());
const IOC_RX: c_ulong = iowr(4, std::mem::size_of::<RxT>());
const IOC_READ: c_ulong = iowr(5, std::mem::size_of::<UbufT>());
const IOC_CMD: c_ulong = iowr(9, std::mem::size_of::<CmdT>());
const IOC_POLL: c_ulong = iowr(10, std::mem::size_of::<PollT>());
const IOC_DEREGISTER: c_ulong = iowr(11, std::mem::size_of::<DeregT>());
const IOC_ALLOC_PTR: c_ulong = iowr(14, std::mem::size_of::<AptrT>());
const IOC_TX: c_ulong = iowr(15, std::mem::size_of::<TxT>());

// ---- small helpers ----

fn start_time() -> Instant {
    static START: OnceLock<Instant> = OnceLock::new();
    *START.get_or_init(Instant::now)
}

fn log_line(s: &str) {
    let e = start_time().elapsed();
    eprintln!("[{}.{:03}] {}", e.as_secs(), e.subsec_millis(), s);
}

fn hexdump(tag: &str, p: &[u8]) {
    log_line(&format!("  {} ({} bytes)", tag, p.len()));
    let mut i = 0;
    while i < p.len() {
        let mut line = format!("    {:04x}:", i);
        let mut j = 0;
        while j < 16 && i + j < p.len() {
            line.push_str(&format!(" {:02x}", p[i + j]));
            j += 1;
        }
        log_line(&line);
        i += 16;
    }
}

fn last_errno() -> i32 {
    io::Error::last_os_error().raw_os_error().unwrap_or(0)
}

/// One ioctl with the same logging as telmgr.c's xioctl (successful
/// polls stay silent). Returns the ioctl result (0 ok, -1 failed).
fn xioctl(fd: c_int, req: c_ulong, arg: *mut c_void, name: &str) -> c_int {
    let r = unsafe { ioctl(fd, req, arg) };
    if r < 0 {
        let e = io::Error::last_os_error();
        log_line(&format!("ioctl {} (0x{:08x}) FAILED: {} ({})", name, req, e, last_errno()));
    } else if req != IOC_POLL {
        log_line(&format!("ioctl {} (0x{:08x}) ok", name, req));
    }
    r
}

// ---- XDR: every integer, enum and uint8 is one big-endian 32-bit word ----

struct XdrW {
    buf: Vec<u8>,
}

impl XdrW {
    fn new() -> XdrW {
        XdrW { buf: Vec::new() }
    }
    fn put32(&mut self, v: u32) {
        self.buf.push((v >> 24) as u8);
        self.buf.push((v >> 16) as u8);
        self.buf.push((v >> 8) as u8);
        self.buf.push(v as u8);
    }
}

struct XdrR<'a> {
    buf: &'a [u8],
    pos: usize,
    bad: bool,
}

impl<'a> XdrR<'a> {
    fn new(buf: &'a [u8]) -> XdrR<'a> {
        XdrR { buf, pos: 0, bad: false }
    }
    fn get32(&mut self) -> u32 {
        if self.pos + 4 > self.buf.len() {
            self.bad = true;
            return 0;
        }
        let p = self.pos;
        self.pos += 4;
        ((self.buf[p] as u32) << 24)
            | ((self.buf[p + 1] as u32) << 16)
            | ((self.buf[p + 2] as u32) << 8)
            | (self.buf[p + 3] as u32)
    }
    fn get_opaque(&mut self, out: &mut [u8]) {
        let n = out.len();
        let padded = (n + 3) & !3;
        if self.pos + padded > self.buf.len() {
            self.bad = true;
            for b in out.iter_mut() {
                *b = 0;
            }
            return;
        }
        out.copy_from_slice(&self.buf[self.pos..self.pos + n]);
        self.pos += padded;
    }
}

/// RPC_InternalMsg_t { msgType, clientIndex, tid, clientID, msgId,
///   ptr -> CAPI2_ReqRep_t { clientId, reqId, rspId, result,
///                           ClientInfo{clientId, tid, ref, simId, tid}, args },
///   reqXdrClientId }.  The Milestone 1 queries take no args.
fn build_request(cid: u8, q: usize, sim: u32, tid: u32, refv: u32) -> Vec<u8> {
    let mut w = XdrW::new();
    w.put32(0); // msgType = REQUEST
    w.put32(1); // clientIndex (local table slot, echoed)
    w.put32(tid);
    w.put32(cid as u32);
    w.put32(QREQ[q]);
    w.put32(1); // payload pointer present
    w.put32(cid as u32);
    w.put32(QREQ[q]);
    w.put32(QRSP[q]);
    w.put32(0); // result
    w.put32(cid as u32); // ClientInfo
    w.put32(tid);
    w.put32(refv);
    w.put32(sim); // 1 = SIM1, 2 = SIM2
    w.put32(tid);
    w.put32(cid as u32); // reqXdrClientId
    w.buf
}

// ---- transport ----

struct State {
    fd: c_int,
    cid: u8,
    tid: u32,
    shm: *mut u8,
    shm_len: usize,
    rxbuf: Vec<u8>,
}

struct Sim {
    have: [bool; NQUERY],
    val: [u32; NQUERY],
    imsi: [u8; 17],
    iccid: [u8; 22],
}

impl Sim {
    fn new() -> Sim {
        Sim { have: [false; NQUERY], val: [0; NQUERY], imsi: [0; 17], iccid: [0; 22] }
    }
}

/// Sends one query request. Before anything reaches the CP, the bytes
/// written into the mmap window are read back through the kernel and
/// compared; a mismatch aborts the send (telmgr.c's verify step).
fn send_request(st: &mut State, q: usize, sim: u32, tid: u32) -> bool {
    let msg = build_request(st.cid, q, sim, tid, tid | 0x8000_0000);
    let len = msg.len();
    log_line(&format!("TX {} msgId=0x{:04x} tid={} sim={}", QNAMES[q], QREQ[q], tid, sim));
    hexdump("request", &msg);

    let mut a = AptrT { iftype: IF_CAPI2, size: TXSZ, channel: 0, wait: 0, handle: 0, offset: 0, alloc: 0 };
    if xioctl(st.fd, IOC_ALLOC_PTR, &mut a as *mut AptrT as *mut c_void, "ALLOC_BUFFER_PTR") < 0 {
        return false;
    }
    log_line(&format!("  handle=0x{:08x} offset=0x{:x} alloc={}", a.handle, a.offset, a.alloc));
    if a.handle == 0 || (a.offset as usize) >= st.shm_len || len > st.shm_len - (a.offset as usize) {
        log_line("bad buffer from kernel, not sending");
        return false;
    }
    let dst = unsafe { std::slice::from_raw_parts_mut(st.shm.add(a.offset as usize), len) };
    dst.copy_from_slice(&msg);

    let mut back = vec![0u8; len];
    let mut rd = UbufT {
        id: st.cid,
        buf: back.as_mut_ptr() as u32,
        len: len as u32,
        handle: a.handle,
        ret: 0,
        iftype: 0,
        channel: 0,
    };
    if xioctl(st.fd, IOC_READ, &mut rd as *mut UbufT as *mut c_void, "READ_BUFFER(verify)") < 0 {
        return false;
    }
    if back != msg {
        hexdump("kernel view differs", &back);
        log_line("mmap offset is wrong for this kernel; not sending");
        return false;
    }

    let mut t = TxT {
        id: st.cid,
        iftype: IF_CAPI2,
        channel: st.cid,
        handle: a.handle,
        ctx1: st.cid,
        ctx2: QREQ[q] as u16,
        buf: msg.as_ptr() as u32,
        len: len as u16,
    };
    xioctl(st.fd, IOC_TX, &mut t as *mut TxT as *mut c_void, "TX_BUFFER") >= 0
}

enum Rx {
    Empty,
    Packet(usize),
    Fatal,
}

/// Waits for one packet; a data packet's bytes land in st.rxbuf.
fn receive(st: &mut State, wait_ms: u32) -> Rx {
    let mut p = PollT { id: st.cid, wait_ms, empty: 0 };
    if xioctl(st.fd, IOC_POLL, &mut p as *mut PollT as *mut c_void, "POLL") < 0 {
        return if last_errno() == ERR_EINTR { Rx::Empty } else { Rx::Fatal };
    }
    if p.empty != 0 {
        return Rx::Empty;
    }
    let mut r = RxT {
        iftype: 0, channel: 0, handle: 0, len: 0, id: st.cid,
        ty: 0, event: 0, data_cb: 0, flow_cb: 0, notify_cb: 0,
    };
    if xioctl(st.fd, IOC_RX, &mut r as *mut RxT as *mut c_void, "RX_BUFFER") < 0 {
        return if last_errno() == ERR_EAGAIN { Rx::Empty } else { Rx::Fatal };
    }
    log_line(&format!(
        "RX handle=0x{:08x} len={} type={} if={} ch={}",
        r.handle, r.len, r.ty, r.iftype, r.channel
    ));
    if r.ty == 2 {
        log_line("CP RESET notification, exiting");
        return Rx::Fatal;
    }
    if r.ty != 0 || r.handle == 0 {
        return Rx::Empty;
    }
    let n = std::cmp::min(r.len as usize, RXMAX);
    let mut rd = UbufT {
        id: st.cid,
        buf: st.rxbuf.as_mut_ptr() as u32,
        len: n as u32,
        handle: r.handle,
        ret: 0,
        iftype: 0,
        channel: 0,
    };
    let ok = xioctl(st.fd, IOC_READ, &mut rd as *mut UbufT as *mut c_void, "READ_BUFFER") >= 0;
    let mut f = FreeT { handle: r.handle, ret: 0, id: st.cid };
    xioctl(st.fd, IOC_FREE, &mut f as *mut FreeT as *mut c_void, "FREE_BUFFER");
    if !ok {
        return Rx::Empty;
    }
    hexdump("response", &st.rxbuf[..n]);
    Rx::Packet(n)
}

// ---- decoding ----

fn clean_string(d: &mut [u8], s: &[u8]) {
    for i in 0..d.len().min(s.len()) {
        let b = s[i];
        if b == 0 {
            break;
        }
        d[i] = if (0x20..0x7f).contains(&b) { b } else { b'?' };
    }
}

fn cstr_of(a: &[u8]) -> String {
    let end = a.iter().position(|&b| b == 0).unwrap_or(a.len());
    String::from_utf8_lossy(&a[..end]).into_owned()
}

/// True if the packet answers query (q, tid). q=None is unsolicited.
fn decode(st: &State, n: usize, q: Option<usize>, tid: u32, s: &mut Sim) -> bool {
    let mut x = XdrR::new(&st.rxbuf[..n]);
    let mtype = x.get32();
    let index = x.get32();
    let htid = x.get32();
    let hcid = x.get32();
    let mid = x.get32();
    let present = x.get32();
    if x.bad {
        log_line("  short packet");
        return false;
    }
    log_line(&format!(
        "  msgType={} clientIndex={} tid={} clientID={} msgId=0x{:04x} payload={}",
        mtype, index, htid, hcid, mid, present
    ));
    let matched = match q {
        Some(qi) => htid == tid && mid == QRSP[qi],
        None => false,
    };
    if !matched {
        log_line("  not the awaited response (ACK or unsolicited); left undecoded");
        return false;
    }
    let qi = q.unwrap();
    if present == 0 {
        log_line(&format!("  {}: empty payload", QNAMES[qi]));
        return true;
    }
    let ecid = x.get32();
    let ereq = x.get32();
    let ersp = x.get32();
    let result = x.get32();
    let cc = x.get32();
    let ctid = x.get32();
    let refv = x.get32();
    let simv = x.get32();
    let ctid2 = x.get32();
    log_line(&format!(
        "  envelope clientId={} req=0x{:x} rsp=0x{:x} result={}; ClientInfo id={} tid={} ref=0x{:x} sim={} tid={}",
        ecid, ereq, ersp, result, cc, ctid, refv, simv, ctid2
    ));
    if x.bad {
        log_line("  truncated envelope");
        return true;
    }
    if result != 0 {
        log_line(&format!("  {}: CP returned error result {}", QNAMES[qi], result));
        return true;
    }
    let mut raw = [0u8; 24];
    match qi {
        Q_IMSI => {
            let ptr = x.get32();
            if ptr == 0 {
                log_line("  IMSI: null");
                return true;
            }
            x.get_opaque(&mut raw[..16]);
            if !x.bad {
                clean_string(&mut s.imsi, &raw[..16]);
            }
        }
        Q_ICCID => {
            x.get_opaque(&mut raw[..21]);
            if !x.bad {
                clean_string(&mut s.iccid, &raw[..21]);
            }
        }
        _ => {
            let val = x.get32();
            if !x.bad {
                s.val[qi] = val;
            }
        }
    }
    if x.bad {
        log_line("  truncated payload");
        return true;
    }
    s.have[qi] = true;
    true
}

/// 0 when the query finished (answered or timed out), -1 on a fatal
/// transport error, like telmgr.c's query().
fn query(st: &mut State, q: usize, sim: u32, s: &mut Sim) -> i32 {
    st.tid += 1;
    let tid = st.tid;
    if !send_request(st, q, sim, tid) {
        return -1;
    }
    let start = Instant::now();
    loop {
        match receive(st, 500) {
            Rx::Fatal => return -1,
            Rx::Packet(n) => {
                if decode(st, n, Some(q), tid, s) {
                    return 0;
                }
            }
            Rx::Empty => {}
        }
        if start.elapsed() >= Duration::from_secs(6) {
            break;
        }
    }
    log_line(&format!("{}: TIMEOUT, no response", QNAMES[q]));
    0
}

fn report(sim: u32, s: &Sim) {
    println!("\n=== SIM{} ===", sim);
    if s.have[Q_PRESENT] {
        println!("present (raw SIMPresent_t): {}", s.val[Q_PRESENT]);
    } else {
        println!("present: no answer");
    }
    if s.have[Q_PIN_REQUIRED] {
        println!("PIN required: {}", if s.val[Q_PIN_REQUIRED] != 0 { "YES" } else { "no" });
    } else {
        println!("PIN required: no answer");
    }
    if s.have[Q_PIN_STATUS] {
        let v = s.val[Q_PIN_STATUS];
        println!(
            "PIN status (raw SIM_PIN_Status_t): {}{}",
            v,
            if v == 0 { " (ready)" } else { " (not ready)" }
        );
    } else {
        println!("PIN status: no answer");
    }
    println!("IMSI: {}", if s.have[Q_IMSI] { cstr_of(&s.imsi) } else { "not available".to_string() });
    println!("ICCID: {}", if s.have[Q_ICCID] { cstr_of(&s.iccid) } else { "not available".to_string() });
}

/// Deregisters (when registered), unmaps and closes, in telmgr.c's order.
fn finish(st: &mut State, registered: bool) {
    if registered {
        let mut d = DeregT { id: st.cid, iftype: IF_CAPI2 };
        xioctl(st.fd, IOC_DEREGISTER, &mut d as *mut DeregT as *mut c_void, "DEREGISTER_DATA_IND");
    }
    if !st.shm.is_null() {
        unsafe {
            munmap(st.shm as *mut c_void, st.shm_len);
        }
        st.shm = std::ptr::null_mut();
    }
    if st.fd >= 0 {
        unsafe {
            close(st.fd);
        }
        st.fd = -1;
    }
}

fn real_main() -> i32 {
    let args: Vec<String> = std::env::args().collect();
    let mut sim: u32 = 1;
    let mut listen_s: u64 = 0;
    let mut dry = false;
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--sim" => {
                if i + 1 < args.len() {
                    sim = args[i + 1].parse().unwrap_or(0);
                    i += 1;
                }
            }
            "--listen" => {
                if i + 1 < args.len() {
                    listen_s = args[i + 1].parse().unwrap_or(0);
                    i += 1;
                }
            }
            "--dry-run" => dry = true,
            _ => {
                eprintln!("usage: {} [--sim 1|2] [--listen SECONDS] [--dry-run]", args[0]);
                return 2;
            }
        }
        i += 1;
    }
    if sim != 1 && sim != 2 {
        eprintln!("--sim must be 1 or 2");
        return 2;
    }

    if dry {
        for q in 0..NQUERY {
            let m = build_request(70, q, sim, 0x100 + q as u32, 0x8000_0100 + q as u32);
            log_line(&format!("dry-run {}", QNAMES[q]));
            hexdump("request", &m);
        }
        return 0;
    }

    let mut st = State {
        fd: -1,
        cid: 0,
        tid: ((std::process::id() & 0x7fff) << 8) as u32,
        shm: std::ptr::null_mut(),
        shm_len: 0,
        rxbuf: vec![0u8; RXMAX],
    };

    let path = CString::new(DEV).unwrap();
    st.fd = unsafe { open(path.as_ptr(), O_RDWR | O_CLOEXEC) };
    if st.fd < 0 {
        let e = io::Error::last_os_error();
        log_line(&format!("open {}: {} ({})", DEV, e, last_errno()));
        return 1;
    }

    let mut c = CmdT { ty: CMD_GET_MAX_IPC_SIZE, iftype: 0, handle: 0, in1: 0, in2: 0, out: 0, result: 0 };
    if xioctl(st.fd, IOC_CMD, &mut c as *mut CmdT as *mut c_void, "PKT_CMD(GET_MAX_IPC_SIZE)") < 0 {
        finish(&mut st, false);
        return 1;
    }
    let shm_size = c.out as usize;
    log_line(&format!("IPC shared memory size: 0x{:x}", shm_size));
    if shm_size < 0x10000 || shm_size > 0x2000000 {
        log_line("implausible IPC size, refusing to mmap");
        finish(&mut st, false);
        return 1;
    }
    st.shm_len = shm_size;
    let mapped = unsafe { mmap(std::ptr::null_mut(), shm_size, 3, 1, st.fd, 0) };
    // PROT_READ|PROT_WRITE = 3, MAP_SHARED = 1; MAP_FAILED = -1.
    if mapped.is_null() || mapped as usize == usize::MAX {
        let e = io::Error::last_os_error();
        log_line(&format!("mmap: {} ({})", e, last_errno()));
        finish(&mut st, false);
        return 1;
    }
    st.shm = mapped as *mut u8;

    // 60..91 is the only range REG_MSGS accepts; we do not call REG_MSGS,
    // so unsolicited messages reach us unfiltered.
    let mut registered = false;
    for cand in 70u8..=91u8 {
        let mut r = RegT { id: cand, iftype: IF_CAPI2, data_cb: 0, flow_cb: 0, notify_cb: 0 };
        if xioctl(st.fd, IOC_REGISTER, &mut r as *mut RegT as *mut c_void, "REGISTER_DATA_IND") >= 0 {
            st.cid = cand;
            registered = true;
            break;
        }
        if last_errno() != ERR_EBUSY {
            finish(&mut st, false);
            return 1;
        }
    }
    if !registered {
        log_line("no free client id");
        finish(&mut st, false);
        return 1;
    }
    log_line(&format!("registered clientId={} on INTERFACE_CAPI2", st.cid));

    let mut s = Sim::new();
    let order: [usize; NQUERY] = [Q_PRESENT, Q_PIN_REQUIRED, Q_PIN_STATUS, Q_ICCID, Q_IMSI];
    for &q in order.iter() {
        if q == Q_IMSI && s.have[Q_PIN_REQUIRED] && s.val[Q_PIN_REQUIRED] != 0 {
            log_line("PIN required: skipping IMSI (no PIN is ever sent)");
            continue;
        }
        if query(&mut st, q, sim, &mut s) < 0 {
            finish(&mut st, true);
            return 1;
        }
    }
    report(sim, &s);
    let mut rc: i32 = 0;
    if !s.have.iter().any(|&h| h) {
        rc = 3; // transport worked but the CP answered nothing
    }

    if listen_s > 0 {
        log_line(&format!("listening {} s for unsolicited messages", listen_s));
        let deadline = Instant::now() + Duration::from_secs(listen_s);
        loop {
            let now = Instant::now();
            if now >= deadline {
                break;
            }
            let remain_ms = deadline.duration_since(now).as_millis();
            let wait_ms = std::cmp::min(1000u128, remain_ms) as u32;
            match receive(&mut st, wait_ms) {
                Rx::Fatal => break,
                Rx::Packet(n) => {
                    decode(&st, n, None, 0, &mut s);
                }
                Rx::Empty => {}
            }
        }
    }
    finish(&mut st, true);
    rc
}

fn main() {
    std::process::exit(real_main());
}
