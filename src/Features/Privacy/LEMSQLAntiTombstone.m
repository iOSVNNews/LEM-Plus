// LEMSQLAntiTombstone.m — MessFlow-style anti-unsend, own implementation (v1.4.3).
// Hush capture/bind/overlay removed entirely at user order; this is the
// only anti-recall mechanism in LEM now.
//
// Why v1.3.0 fishhook failed on device: LightSpeedEngine statically
// links and exports its own sqlite3_prepare_v2 (verified in Messenger
// IPA: LightSpeedCore imports it from LightSpeedEngine), and its
// internal calls go straight to that copy, bypassing PLT rebinding.
// MessFlow's working approach, reimplemented here from scratch:
//   1. Hardware breakpoint (ARM debug registers, BCR=0x1e5) on
//      LightSpeedEngine's sqlite3_prepare_v2, Mach exception port
//      (EXC_STATE) redirecting PC to our replacement.
//   2. SQL rewrite at prepare time: tombstone UPDATE keeps row visible
//      (is_hidden/is_tombstoned stay 0, text kept + [Đã thu hồi]),
//      attachment DELETE becomes no-op (AND 0) so Messenger renders
//      the original image/sticker/voice itself.
//   3. Model getters isTombstoned/isMediaGapTombstoned/
//      isNoteTombstoned/isSpectraTombstoned return NO as second layer.
//
// Crash avoidance vs MessFlow (crashed on unsend): its replacement
// jumped to orig+4, skipping `mov x6, x4` (x6 = tail out-param, later
// stored to x27) — losing the tail pointer. Our trampoline executes
// that instruction first, then jumps orig+4. We also re-apply debug
// state to all threads periodically (threads created after install
// have no breakpoint in MessFlow) and reply KERN_FAILURE for any
// breakpoint that is not ours so the system still handles it.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <mach/exception_types.h>
#import <mach-o/loader.h>
#import <mach/vm_map.h>
#import <objc/runtime.h>
#import <pthread.h>
#import <stdatomic.h>
#import <string.h>
#import <unistd.h>
#import <sys/sysctl.h>
#import "MSGPTrace.h"
#ifndef EXC_STATE
#define EXC_STATE 2
#endif

typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;
typedef int (*PrepareV2Fn)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);

static PrepareV2Fn gOrigPrepare;          // LightSpeed copy, entry point
static void *gOrigPreparePlus4;           // trampoline target
static atomic_int gRewrites, gAttachKeeps, gBpHits;
static mach_port_t gExcPort = MACH_PORT_NULL;
static atomic_bool gInstalled;
static atomic_bool gHandlerReady;
static atomic_bool gApplyArmed; // breakpoint applied only after startup

// Trampoline: execute the skipped first instruction (mov x6, x4 —
// verified at LightSpeed sqlite3_prepare_v2 entry in current IPA),
// then jump to orig+4 with all argument registers intact.
__asm__(
    ".text\n"
    ".globl _lemOrigPrepareTrampoline\n"
    ".p2align 2\n"
    "_lemOrigPrepareTrampoline:\n"
    "    mov x6, x4\n"
    "    adrp x16, _gOrigPreparePlus4@PAGE\n"
    "    ldr x16, [x16, _gOrigPreparePlus4@PAGEOFF]\n"
    "    br x16\n");
extern int lemOrigPrepareTrampoline(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);

// Cached toggle: v1.3.5 allocated a suite NSUserDefaults on EVERY
// sqlite3_prepare_v2 breakpoint hit and every tombstone getter call
// (per cell render) -- a major lag source. Read prefs only on
// refresh (install, defaults-change notification, slow timer).
static atomic_bool gAntiUnsendCached = true;
static int lemApplyStringPatches(BOOL apply); // defined below
static BOOL lemAntiUnsendOn(void);
static atomic_bool gPatchAppliedFwd;
static atomic_bool gPatchModeFwd;
static void lemRefreshAntiUnsend(void) {
    NSUserDefaults *lem = [[NSUserDefaults alloc] initWithSuiteName:@"com.shajon.msgplus"];
    BOOL on = ![lem boolForKey:@"lem.pauseAll"] &&
        ([lem objectForKey:@"lem.antiUnsend"] ? [lem boolForKey:@"lem.antiUnsend"] : YES);
    atomic_store(&gAntiUnsendCached, on);
    // String-patch mode: toggle flips the SQL in place (rare, cheap).
    if (atomic_load(&gPatchModeFwd) &&
        atomic_load(&gPatchAppliedFwd) != (BOOL)on) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
            lemApplyStringPatches(lemAntiUnsendOn());
        });
    }
}
static BOOL lemAntiUnsendOn(void) { return atomic_load(&gAntiUnsendCached); }

static const char *skipSpace(const char *s) {
    while (*s==' '||*s=='\t'||*s=='\n'||*s=='\r') s++;
    return s;
}
static BOOL startsWith(const char *s, const char *p) { return strncmp(s,p,strlen(p))==0; }
static int countParams(const char *s) { int n=0; for(;*s;s++) if(*s=='?') n++; return n; }

// 1-based index of the bind parameter used by "WHERE pk = ?", and the
// statement's total parameter count. v1.4.4 assumed pk was always the
// LAST '?'; when it is not, the rewrite matched the wrong row.
static int lemPkParam(const char *s, int *total) {
    if (total) *total = countParams(s);
    const char *w = strstr(s, "WHERE pk = ?");
    if (!w) return 0;
    const char *q = w + strlen("WHERE pk = ");          // points at '?'
    if (q[1] >= '1' && q[1] <= '9') return atoi(q + 1);  // numbered ?N
    int n = 0;
    for (const char *p = s; p <= q; p++) if (*p == '?') n++;
    return n;
}

// Single-row tombstone UPDATE replacement. Tiers, richest first; the
// first one that fits maxLen wins. v1.4.4 had only the 243-byte tier,
// which is longer than Messenger's own tombstone UPDATE, so in string-
// patch mode the main recall statement was never patched at all while
// patch mode still reported success -- recalled text kept vanishing.
//   tier 0: keep row visible, clear purge schedule, append marker
//   tier 1: append marker only (is_tombstoned/is_hidden are never set
//           because the original statement no longer runs)
//   tier 2: pure no-op, row kept without marker
// If the original binds parameters after pk, "AND ?K IS ?K" (always
// true) keeps the highest index referenced so Messenger's later binds
// do not fail with SQLITE_RANGE.
static BOOL lemSinglePkReplacement(const char *sql, char *out, size_t outCap,
                                   size_t maxLen, int *tierOut) {
    int total = 0, pk = lemPkParam(sql, &total);
    if (pk < 1) return NO;
    char keep[40] = "";
    if (total > pk) snprintf(keep, sizeof(keep), " AND ?%d IS ?%d", total, total);
    static const char *tiers[] = {
        "UPDATE client_messages SET is_hidden=0,is_tombstoned=0,"
        "message_expire_authoritative_ts_ms=NULL,"
        "message_delete_authoritative_ts_ms=NULL,"
        "message_deletion_reason=NULL,"
        "text=CASE WHEN text LIKE '%%[Đã thu hồi]%%' THEN text "
        "ELSE coalesce(text||' ','')||'[Đã thu hồi]' END WHERE pk=?%d%s",
        "UPDATE client_messages SET text=coalesce(text||' ','')||'[Đã thu hồi]'"
        " WHERE pk=?%d%s AND ifnull(text,'')NOT LIKE'%%[Đã thu hồi]%%'",
        "UPDATE client_messages SET text=text WHERE pk=?%d%s",
    };
    for (int t = 0; t < 3; t++) {
        int n = snprintf(out, outCap, tiers[t], pk, keep);
        if (n > 0 && (size_t)n < outCap && (size_t)n <= maxLen) {
            if (tierOut) *tierOut = t;
            return YES;
        }
    }
    return NO;
}

// Thread-local rewritten SQL or NULL to pass through unchanged.
//
// v1.4.6: MessFlow's exact rule set (verified by disassembling its
// MessFlowJailed.dylib against Messenger 578.1.0). Only TWO kinds of
// statement are touched, and each by the smallest edit that works:
//   1. the recall UPDATE (prefix "...SET is_hidden = 1, is_tombstoned = 1"
//      AND containing "text = NULL WHERE pk = ?"): the two flags flip to 0
//      and the text is kept with a marker appended. Every bind parameter
//      of the original statement stays exactly where it was.
//   2. the attachment DELETEs: " AND 0" appended, so media survives.
// Everything else passes through. v1.4.5 rebuilt whole statements and
// also rewrote the bulk / thread-level / reversed-order tombstones, one
// of them into a query with different binds.
static BOOL lemReplaceOnce(char *buf, size_t cap, const char *find, const char *repl) {
    char *hit = strstr(buf, find);
    if (!hit) return NO;
    size_t fl = strlen(find), rl = strlen(repl), tl = strlen(hit + fl);
    if ((size_t)(hit - buf) + rl + tl + 1 > cap) return NO;
    memmove(hit + rl, hit + fl, tl + 1);
    memcpy(hit, repl, rl);
    return YES;
}

static const char *lemSQLRewrite(const char *sql) {
    if (!sql) return NULL;
    const char *s = skipSpace(sql);
    // Fast path: SELECT/INSERT/PRAGMA bail on one byte compare.
    if (s[0] != 'U' && s[0] != 'D') return NULL;
    if (!lemAntiUnsendOn()) return NULL;
    static _Thread_local char buf[4096];

    if (startsWith(s, "DELETE FROM attachments WHERE") ||
        startsWith(s, "DELETE FROM client_attachments WHERE message_pk")) {
        size_t n = strlen(s);
        while (n && (s[n-1] == ';' || s[n-1] == ' ' || s[n-1] == '\n')) n--;
        if (n + 8 > sizeof(buf)) return NULL;
        memcpy(buf, s, n);
        memcpy(buf + n, " AND 0", 7);
        atomic_fetch_add(&gAttachKeeps, 1);
        return buf;
    }

    if (!startsWith(s, "UPDATE client_messages SET is_hidden = 1, is_tombstoned = 1")) return NULL;
    if (!strstr(s, "text = NULL WHERE pk = ?")) return NULL;
    size_t n = strlen(s);
    if (n + 1 > sizeof(buf)) return NULL;
    memcpy(buf, s, n + 1);
    if (!lemReplaceOnce(buf, sizeof(buf), "is_hidden = 1, is_tombstoned = 1",
                        "is_hidden = 0, is_tombstoned = 0")) return NULL;
    if (!lemReplaceOnce(buf, sizeof(buf), "text = NULL WHERE pk = ?",
            "text = (IFNULL(text || char(10), '') || '[Đã thu hồi]') WHERE pk = ? "
            "AND (text IS NULL OR text NOT LIKE '%[Đã thu hồi]%')")) return NULL;
    int c = atomic_fetch_add(&gRewrites, 1) + 1;
    if (c <= 20 || c % 50 == 0)
        MSGPDiag(@"recall-sql", @"sql anti-tombstone rewrite v146 n=%d attachKeeps=%d bpHits=%d",
                 c, atomic_load(&gAttachKeeps), atomic_load(&gBpHits));
    return buf;
}

static int lemPrepareV2(sqlite3 *db, const char *sql, int nByte,
                        sqlite3_stmt **stmt, const char **tail) {
    const char *rewritten = lemSQLRewrite(sql);
    if (rewritten) return lemOrigPrepareTrampoline(db, rewritten, -1, stmt, tail);
    return lemOrigPrepareTrampoline(db, sql, nByte, stmt, tail);
}

#pragma mark - Hardware breakpoint engine (own implementation)

// Exact MIG server path, own implementation following the standard
// mach_exc subsystem layout (as MessFlow uses): libSystem
// mach_msg_server owns receive/reply-header construction, our server
// routine unmarshals mach_exception_raise_state (2406) and our catch
// function returns the new state. Manual mach_msg reply construction
// (v1.3.1-v1.3.4) never survived on device.

static kern_return_t lemCatchRaiseState(mach_port_t port,
                                        exception_type_t exception,
                                        int64_t *code, mach_msg_type_number_t codeCnt,
                                        int *flavor,
                                        natural_t *oldState, mach_msg_type_number_t oldCnt,
                                        natural_t *newState, mach_msg_type_number_t *newCnt) {
    (void)port; (void)flavor;
    if (exception != EXC_BREAKPOINT || !gOrigPrepare) return KERN_FAILURE;
    arm_thread_state64_t *oldSt = (arm_thread_state64_t *)oldState;
    uintptr_t pc = (uintptr_t)arm_thread_state64_get_pc(*oldSt) & 0x0000ffffffffffffULL;
    uintptr_t target = (uintptr_t)(void *)gOrigPrepare & 0x0000ffffffffffffULL;
    uintptr_t fault = codeCnt > 1 ? (uintptr_t)code[1] & 0x0000ffffffffffffULL : 0;
    if (pc != target && fault != target) return KERN_FAILURE;
    // MessFlow copies the full 272-byte ARM_THREAD_STATE64 and reports
    // new_stateCnt = old_stateCnt; flavor is left untouched.
    memcpy(newState, oldState, sizeof(arm_thread_state64_t));
    arm_thread_state64_t *newSt = (arm_thread_state64_t *)newState;
    arm_thread_state64_set_pc_fptr(*newSt, (void *)lemPrepareV2);
    *newCnt = oldCnt;
    atomic_fetch_add(&gBpHits,1);
    return KERN_SUCCESS;
}

// Generated-style MIG unmarshalling for 2406 only. Request layout:
// Head(24) NDR(8) exception(4) codeCnt(4) code[codeCnt] int64
// flavor(4) old_stateCnt(4) old_state[oldCnt] natural_t.
// Reply layout: Head(24) NDR(8) RetCode(4) flavor(4)
// new_stateCnt(4) new_state[newCnt].
static kern_return_t lemRaiseStateRoutine(mach_msg_header_t *reqH,
                                          mach_msg_header_t *repH) {
    uint8_t *req = (uint8_t *)reqH;
    uint8_t *rep = (uint8_t *)repH;
    kern_return_t *retCode = (kern_return_t *)(rep + 32);
    *retCode = -304; // MIG_BAD_ARGUMENTS, as generated server
    mach_msg_type_number_t codeCnt = *(mach_msg_type_number_t *)(req + 36);
    if (codeCnt > 2) return KERN_SUCCESS;
    uint8_t *tail = req + 40 + codeCnt * sizeof(int64_t);
    int *flavor = (int *)tail;
    mach_msg_type_number_t oldCnt = *(mach_msg_type_number_t *)(tail + 4);
    if (oldCnt > 1296) return KERN_SUCCESS;
    if (reqH->msgh_size != 48 + codeCnt * 8 + oldCnt * 4) return KERN_SUCCESS;
    natural_t *newState = (natural_t *)(rep + 44);
    mach_msg_type_number_t *newCnt = (mach_msg_type_number_t *)(rep + 40);
    *newCnt = 1296;
    kern_return_t kr = lemCatchRaiseState(reqH->msgh_remote_port,
        *(exception_type_t *)(req + 32),
        (int64_t *)(req + 40), codeCnt, flavor,
        (natural_t *)(tail + 8), oldCnt, newState, newCnt);
    *retCode = kr;
    *(NDR_record_t *)(rep + 24) = NDR_record;
    if (kr == KERN_SUCCESS) {
        *(int *)(rep + 36) = *flavor;
        repH->msgh_size = 44 + *newCnt * sizeof(natural_t);
    }
    return KERN_SUCCESS;
}
// MIG demux: boolean_t (*)(request, reply), as mach_msg_server expects.
static boolean_t lemExcServer(mach_msg_header_t *req, mach_msg_header_t *rep) {
    // libsyscall's mach_msg_server does NOT build the reply header: it
    // calls demux, then sends only if reply msgh_remote_port != NULL.
    // v1.4.4 never filled it, so no reply was ever sent and the thread
    // that hit the breakpoint stayed suspended forever. Same header a
    // MIG-generated mach_exc_server writes.
    rep->msgh_bits = MACH_MSGH_BITS(MACH_MSGH_BITS_REMOTE(req->msgh_bits), 0);
    rep->msgh_remote_port = req->msgh_remote_port; // reply port after receive
    rep->msgh_size = (mach_msg_size_t)sizeof(mig_reply_error_t);
    rep->msgh_local_port = MACH_PORT_NULL;
    rep->msgh_id = req->msgh_id + 100;
    rep->msgh_voucher_port = MACH_PORT_NULL;
    if (req->msgh_id != 2406) {
        ((mig_reply_error_t *)rep)->NDR = NDR_record;
        ((mig_reply_error_t *)rep)->RetCode = MIG_BAD_ID;
        return FALSE;
    }
    lemRaiseStateRoutine(req, rep);
    return TRUE;
}
static void *lemExcHandlerThread(void *arg) {
    (void)arg;
    // Every prepare waits on this thread; run it at top QoS so the
    // exception round-trip does not queue behind background work.
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    atomic_store(&gHandlerReady, true);
    mach_msg_server(lemExcServer, 5276, gExcPort, 0);
    return NULL;
}
static kern_return_t lemAssertExcPort(void) {
    return task_set_exception_ports(mach_task_self(), EXC_MASK_BREAKPOINT,
        gExcPort, EXC_STATE|MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);
}

static BOOL lemApplyTaskDebugState(void) {
    if (!gOrigPrepare) return NO;
    arm_debug_state64_t dbg; memset(&dbg,0,sizeof(dbg));
    dbg.__bvr[0] = (uint64_t)(void *)((uintptr_t)gOrigPrepare & 0x0000ffffffffffffULL);
    dbg.__bcr[0] = 0x1e5;
    return task_set_state(mach_task_self(), ARM_DEBUG_STATE64,
            (thread_state_t)&dbg, ARM_DEBUG_STATE64_COUNT) == KERN_SUCCESS;
}
static BOOL lemApplyDebugState(void) {
    if (!gOrigPrepare) return NO;
    arm_debug_state64_t dbg; memset(&dbg,0,sizeof(dbg));
    dbg.__bvr[0] = (uint64_t)(void *)((uintptr_t)gOrigPrepare & 0x0000ffffffffffffULL);
    dbg.__bcr[0] = 0x1e5;   // enable, PMC=user, BAS=all bytes, execute
    // MessFlow also task_set_state: covers threads created after install.
    int taskOk = task_set_state(mach_task_self(), ARM_DEBUG_STATE64,
            (thread_state_t)&dbg, ARM_DEBUG_STATE64_COUNT) == KERN_SUCCESS;
    thread_act_array_t threads = NULL; mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) return NO;
    int ok = 0;
    for (mach_msg_type_number_t i=0;i<count;i++) {
        if (thread_set_state(threads[i], ARM_DEBUG_STATE64,
                (thread_state_t)&dbg, ARM_DEBUG_STATE64_COUNT) == KERN_SUCCESS) ok++;
        mach_port_deallocate(mach_task_self(), threads[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count*sizeof(thread_t));
    return ok > 0 || taskOk;
}

static BOOL lemResolveTarget(void) {
    if (gOrigPrepare) return YES;
    // LightSpeedEngine's own copy — not system libsqlite3.
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath
        stringByAppendingPathComponent:@"LightSpeedEngine.framework/LightSpeedEngine"];
    void *h = dlopen(path.UTF8String, RTLD_NOW|RTLD_LOCAL);
    if (!h) h = dlopen("LightSpeedEngine.framework/LightSpeedEngine", RTLD_NOW|RTLD_LOCAL);
    if (!h) return NO;
    void *fn = dlsym(h, "sqlite3_prepare_v2");
    if (!fn) return NO;
    gOrigPrepare = (PrepareV2Fn)fn;
    gOrigPreparePlus4 = (char *)fn + 4;
    uint32_t first = *(uint32_t *)fn;
    MSGPDiag(@"recall-sql",
        @"sql anti-tombstone target v144 addr=%p firstInsn=%08x movX6X4=%d",
        fn, first, first==0xaa0403e6);
    return YES;
}


#pragma mark - In-place SQL string patch (v1.3.8, zero-frequency)

// v1.3.5/v1.3.6 lag root cause: the hardware breakpoint sits on
// sqlite3_prepare_v2, which LightSpeed calls for EVERY statement --
// each hit is a Mach exception round-trip through our handler
// thread. Fast-pathing the rewrite cannot remove that cost.
// v1.3.8 instead patches the tombstone SQL strings themselves in
// LightSpeedEngine's __cstring, in place, once at install:
// replacements are shorter than (or exactly) the originals, padded
// with spaces, same bind-parameter contract (pk stays ?N, gaps are
// legal SQLite). After that Messenger prepares the rewritten SQL
// natively -- no breakpoint, no per-statement cost at all.
// The breakpoint engine below remains only as fallback if the
// string patch finds nothing or vm_protect refuses.

#define LEM_MAX_PATCHES 16
typedef struct { char *addr; char *orig; char *repl; size_t len; } LEMPatch;
static LEMPatch gPatches[LEM_MAX_PATCHES];
static int gPatchCount;
static int gUnpatchable; // tombstone UPDATEs found but too short to rewrite
#define gPatchMode gPatchModeFwd // string patch active: no breakpoint
#define gPatchApplied gPatchAppliedFwd // strings currently rewritten

static BOOL lemMakeReplacement(const char *sql, char *out, size_t outCap) {
    size_t len = strlen(sql);
    if (strcmp(sql,"DELETE FROM client_attachments WHERE message_pk = ?")==0) {
        // Same length (51): message_pk = ?*0 never matches (pk >= 1),
        // bind count unchanged, attachment rows survive.
        snprintf(out,outCap,"DELETE FROM client_attachments WHERE message_pk=?*0");
        return strlen(out) <= len;
    }
    if (!startsWith(sql,"UPDATE client_messages SET")) return NO;
    if (!strstr(sql,"is_tombstoned = 1")) return NO;
    if (strstr(sql,"WHERE pk IN (SELECT value FROM list_series_long_int(?))")) {
        snprintf(out,outCap,
            "UPDATE client_messages SET is_hidden=0,is_tombstoned=0 "
            "WHERE pk IN (SELECT value FROM list_series_long_int(?))");
        return strlen(out) <= len;
    }
    // Single-pk variants only; thread/bulk cleanup untouched.
    if (!strstr(sql,"WHERE pk = ?")) return NO;
    int tier = -1;
    if (!lemSinglePkReplacement(sql, out, outCap, len, &tier)) return NO;
    MSGPDiag(@"recall-sql", @"string patch single-pk origLen=%zu tier=%d replLen=%zu",
             len, tier, strlen(out));
    return YES;
}

static BOOL lemWritePatch(LEMPatch *patch, BOOL apply) {
    vm_address_t page = (vm_address_t)patch->addr & ~(vm_address_t)(vm_page_size - 1);
    vm_size_t span = (vm_address_t)(patch->addr + patch->len) - page;
    kern_return_t kr = vm_protect(mach_task_self(), page, span, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE);
    if (kr != KERN_SUCCESS) return NO;
    if (apply) {
        size_t rl = strlen(patch->repl);
        memcpy(patch->addr, patch->repl, rl);
        if (rl < patch->len) memset(patch->addr + rl, ' ', patch->len - rl);
    } else {
        memcpy(patch->addr, patch->orig, patch->len);
    }
    vm_protect(mach_task_self(), page, span, FALSE,
               VM_PROT_READ | VM_PROT_EXECUTE);
    return YES;
}

static int lemApplyStringPatches(BOOL apply) {
    int ok = 0;
    for (int i=0;i<gPatchCount;i++) if (lemWritePatch(&gPatches[i], apply)) ok++;
    if (ok == gPatchCount && gPatchCount > 0) atomic_store(&gPatchApplied, apply);
    return ok;
}

// Scan LightSpeedEngine __cstring for tombstone SQL and record
// patches. Returns number recorded (0 = fall back to breakpoint).
static int lemScanStringPatches(void) {
    if (gPatchCount > 0) return gPatchCount;
    if (!gOrigPrepare) return 0;
    Dl_info info; memset(&info,0,sizeof(info));
    if (!dladdr((void *)gOrigPrepare, &info) || !info.dli_fbase) return 0;
    const struct mach_header_64 *mh = info.dli_fbase;
    if (mh->magic != MH_MAGIC_64) return 0;
    const uint8_t *cmd = (const uint8_t *)(mh + 1);
    const char *cstr = NULL; size_t cstrSize = 0; intptr_t slide = 0;
    for (uint32_t i=0;i<mh->ncmds;i++) {
        const struct load_command *lc = (const struct load_command *)cmd;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg =
                (const struct segment_command_64 *)cmd;
            if (strcmp(seg->segname,"__TEXT")==0)
                slide = (intptr_t)info.dli_fbase - (intptr_t)seg->vmaddr;
            const struct section_64 *sec =
                (const struct section_64 *)(seg + 1);
            for (uint32_t j=0;j<seg->nsects;j++,sec++) {
                if (strcmp(sec->segname,"__TEXT")==0 &&
                    strcmp(sec->sectname,"__cstring")==0) {
                    cstr = (const char *)(sec->addr + slide);
                    cstrSize = (size_t)sec->size;
                }
            }
        }
        cmd += lc->cmdsize;
    }
    if (!cstr || !cstrSize) return 0;
    static const char *needles[] = {
        "UPDATE client_messages SET",
        "DELETE FROM client_attachments WHERE message_pk = ?",
    };
    for (unsigned n=0;n<sizeof(needles)/sizeof(*needles);n++) {
        size_t nlen = strlen(needles[n]);
        const char *cur = cstr, *end = cstr + cstrSize;
        while (cur + nlen < end && gPatchCount < LEM_MAX_PATCHES) {
            const char *hit = memmem(cur, end - cur, needles[n], nlen);
            if (!hit) break;
            // Must be a whole string start, not a substring.
            if (hit > cstr && hit[-1] != '\0') { cur = hit + 1; continue; }
            char repl[512];
            if (lemMakeReplacement(hit, repl, sizeof(repl))) {
                LEMPatch *patch = &gPatches[gPatchCount];
                patch->addr = (char *)hit;
                patch->len = strlen(hit);
                patch->orig = strdup(hit);
                patch->repl = strdup(repl);
                if (patch->orig && patch->repl) gPatchCount++;
            } else if (startsWith(hit, "UPDATE client_messages SET") &&
                       strstr(hit, "is_tombstoned = 1")) {
                // A recall statement we could not rewrite in place:
                // patch mode alone would silently miss it.
                gUnpatchable++;
                MSGPDiag(@"recall-sql",
                    @"string patch SKIPPED tombstone stmt len=%zu params=%d",
                    strlen(hit), countParams(hit));
            }
            cur = hit + strlen(hit) + 1;
        }
    }
    return gPatchCount;
}

static void lemInstallOnce(void) {
    lemRefreshAntiUnsend();
    [[NSNotificationCenter defaultCenter] addObserverForName:NSUserDefaultsDidChangeNotification
        object:nil queue:nil usingBlock:^(NSNotification *n){ lemRefreshAntiUnsend(); }];
    if (atomic_exchange(&gInstalled, true)) {
        if (atomic_load(&gPatchMode)) return;
        if (atomic_load(&gApplyArmed)) lemApplyDebugState();
        return;
    }
    // v1.3.8: patch tombstone SQL strings in place first. If that
    // works there is NO breakpoint at all -- zero per-statement cost,
    // which is what made v1.3.5/v1.3.6 lag. Patching in the
    // constructor also beats LightSpeed's prepared-statement cache.
    // v1.4.6: no in-place __cstring patching. Restoring R-X on a page we
    // wrote is a code-signing hazard on stock iOS, and MessFlow, which
    // works, never does it: the prepare-time breakpoint is the only path.
    static const BOOL kLemStringPatch = NO;
    if (kLemStringPatch && lemResolveTarget()) {
        int found = lemScanStringPatches();
        int applied = found > 0 ? lemApplyStringPatches(lemAntiUnsendOn()) : 0;
        BOOL complete = found > 0 && applied == found && gUnpatchable == 0;
        MSGPDiag(@"recall-sql",
            @"sql anti-tombstone installed v145 patchMode=%d patches=%d applied=%d unpatchable=%d keep=%d",
            complete, found, applied, gUnpatchable, lemAntiUnsendOn());
        // Patch mode only when EVERY tombstone statement was rewritten;
        // otherwise keep the patches that did apply and let the
        // breakpoint rewrite the rest at prepare time.
        if (complete) {
            atomic_store(&gPatchMode, true);
            // Re-scan once at 6s in case a second copy loaded late;
            // already-patched strings no longer match the needles.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6*NSEC_PER_SEC),
                dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
                    int before = gPatchCount;
                    lemScanStringPatches();
                    if (gPatchCount > before)
                        lemApplyStringPatches(lemAntiUnsendOn());
                    MSGPDiag(@"recall-sql",
                        @"sql anti-tombstone patch rescan v144 patches=%d applied=%d bpHits=%d",
                        gPatchCount, atomic_load(&gPatchApplied),
                        atomic_load(&gBpHits));
                });
            return;
        }
        MSGPDiag(@"recall-sql",
            @"sql anti-tombstone v144 string patch failed, breakpoint fallback");
    }
    int bpCount = 0; size_t sz = sizeof(bpCount);
    sysctlbyname("hw.optional.breakpoint", &bpCount, &sz, NULL, 0);
    if (bpCount < 1) { MSGPDiag(@"recall-sql",@"sql anti-tombstone v144 no hw breakpoint"); return; }
    if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &gExcPort) != KERN_SUCCESS) return;
    mach_port_insert_right(mach_task_self(), gExcPort, gExcPort, MACH_MSG_TYPE_MAKE_SEND);
    kern_return_t kr = task_set_exception_ports(mach_task_self(),
        EXC_MASK_BREAKPOINT, gExcPort, EXC_STATE|MACH_EXCEPTION_CODES, ARM_THREAD_STATE64);
    if (kr != KERN_SUCCESS) {
        MSGPDiag(@"recall-sql",@"sql anti-tombstone v144 exc port kr=%d",kr); return;
    }
    pthread_t th; pthread_create(&th, NULL, lemExcHandlerThread, NULL);
    pthread_detach(th);
    for (int i=0;i<1000 && !atomic_load(&gHandlerReady);i++) usleep(1000);
    BOOL resolved = lemResolveTarget();
    // CRASH ROOT CAUSE v1.3.1-v1.3.4 (16:45 .ips: EXC_BREAKPOINT at
    // sqlite3_prepare_v2 during LightSpeed DB open, ~1s after launch):
    // applying the breakpoint in constructor(102) races Messenger
    // startup, which installs its own task exception ports after us
    // and overwrites ours -- the breakpoint then fires with no LEM
    // handler. MessFlow installs its hook via dispatch_after 6s,
    // after startup, so its port wins and DB-open prepares never hit
    // a breakpoint. Mirror that: port+handler now, breakpoint at 6s,
    // then re-assert port+debug state periodically.
    MSGPDiag(@"recall-sql",
        @"sql anti-tombstone installed v144 inLem144=1 resolved=%d applied=0 bp=%d keep=%d migServer=1 delayApply=6",
        resolved, bpCount, lemAntiUnsendOn());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6*NSEC_PER_SEC),
        dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
            atomic_store(&gApplyArmed, true);
            kern_return_t akr = lemAssertExcPort();
            BOOL applied = lemResolveTarget() && lemApplyDebugState();
            MSGPDiag(@"recall-sql",
                @"sql anti-tombstone armed v144 excKr=%d applied=%d bpHits=%d",
                akr, applied, atomic_load(&gBpHits));
        });
    // Threads created later have no debug state: re-assert exception
    // port and re-apply periodically once armed.
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,0,0,
        dispatch_get_global_queue(QOS_CLASS_UTILITY,0));
    // v1.3.5 re-applied debug state to EVERY thread every 1.5s;
    // thread_set_state on ~100 threads is periodic jank. Task-level
    // debug state is inherited by new threads, so the slow tick only
    // re-asserts port + task state; full per-thread sweep every 30s
    // as belt-and-braces.
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC),
                              10*NSEC_PER_SEC, 1*NSEC_PER_SEC);
    __block int tick = 0;
    dispatch_source_set_event_handler(timer, ^{
        lemRefreshAntiUnsend();
        if (!atomic_load(&gApplyArmed)) return;
        lemAssertExcPort();
        if (!lemResolveTarget()) return;
        if (++tick % 3 == 0) lemApplyDebugState();
        else lemApplyTaskDebugState();
    });
    dispatch_resume(timer);
}

#pragma mark - Model getter second layer

static BOOL lemTombstoneGetter(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return lemAntiUnsendOn() ? NO : YES;
}
static void lemInstallModelGetters(void) {
    static const char *names[] = {"MSGTempMessageListItemModel"};
    static const char *sels[] = {"isTombstoned","isMediaGapTombstoned",
                                 "isNoteTombstoned","isSpectraTombstoned"};
    for (unsigned i=0;i<sizeof(names)/sizeof(*names);i++) {
        Class c = NSClassFromString(@(names[i]));
        if (!c) continue;
        for (unsigned j=0;j<sizeof(sels)/sizeof(*sels);j++) {
            SEL sel = sel_registerName(sels[j]);
            Method m = class_getInstanceMethod(c, sel);
            if (!m) continue;
            // Only override on the exact class, once.
            if (class_addMethod(c, sel, (IMP)lemTombstoneGetter,
                                method_getTypeEncoding(m)) ||
                method_getImplementation(m) != (IMP)lemTombstoneGetter) {
                // class_addMethod fails if defined here: replace directly.
                // (Superclass-defined: addMethod above already shadowed.)
                Method own = class_getInstanceMethod(c, sel);
                if (own && method_getImplementation(own) != (IMP)lemTombstoneGetter) {
                    // Guard: only replace if this class defines it.
                    unsigned n=0; Method *list = class_copyMethodList(c,&n);
                    for (unsigned k=0;k<n;k++)
                        if (method_getName(list[k])==sel)
                            method_setImplementation(list[k], (IMP)lemTombstoneGetter);
                    free(list);
                }
            }
        }
    }
}

#pragma mark - Recalled-media pill (v1.4.3)

// v1.3.9 device verdict: SQL patch applied=5, image kept, pill never
// showed. v1.3.9 detection was too narrow: it required a KVC model on
// the cell/subview whose text/caption was EXACTLY the marker and a
// UIImageView >=70pt. Messenger's media row keeps the marker in a
// nested model graph (MSGTempMessageListItemModel -> message/attachment
// objects, fields beyond text/body/caption) and renders media through
// MDSGeneratedImageView / component views that are not UIImageView.
// v1.4.0: deep object-graph search for any NSString containing the
// marker (ivars + KVC, depth-capped, cycle-safe), media view = largest
// image/media/sticker/photo/video-class view or any large non-label
// view, pill on any qualifying cell, plus a periodic census log
// (pill scan v144 cells= marker= media= pills= classes=) so a failure
// on device tells us exactly which stage missed.
static const NSInteger kLEMPillTag = 0x4C454D39; // "LEM9"
static NSString *const kLEMMarker = @"[Đã thu hồi]";
// Models/ids whose text getter returned the marker (v1.4.3).
static NSHashTable *lemMarkerModels = nil;
static NSMutableSet *lemMarkerIds = nil;

// v1.4.3 pill-by-id: v1.4.2 log media>0 marker=0 — the marker text
// lives in client_messages.text but never reaches the media cell's
// model graph. So read the LightSpeed DB directly (read-only, via
// LightSpeedEngine's own sqlite3 symbols): rows whose text carries
// the marker give message_id/authoritative_message_id/timestamp_ms
// (column names verified in IPA strings). Persist ids, poll every
// 5s for new recalls, and match cells by id/timestamp in the graph.
static NSMutableSet *lemRecalledIds = nil; // NSString message ids
static NSMutableSet *lemRecalledTs = nil;  // NSString timestamp_ms
static void lemLoadRecalledIds(void) {
    if (lemRecalledIds) return;
    lemRecalledIds = [NSMutableSet set];
    lemRecalledTs = [NSMutableSet set];
    NSUserDefaults *d = [[NSUserDefaults alloc]
        initWithSuiteName:@"com.shajon.msgplus"];
    for (id v in [d arrayForKey:@"lem.recalledIds.v143"])
        if ([v isKindOfClass:NSString.class]) [lemRecalledIds addObject:v];
    for (id v in [d arrayForKey:@"lem.recalledTs.v143"])
        if ([v isKindOfClass:NSString.class]) [lemRecalledTs addObject:v];
}
static void lemSaveRecalledIds(void) {
    NSUserDefaults *d = [[NSUserDefaults alloc]
        initWithSuiteName:@"com.shajon.msgplus"];
    [d setObject:lemRecalledIds.allObjects forKey:@"lem.recalledIds.v143"];
    [d setObject:lemRecalledTs.allObjects forKey:@"lem.recalledTs.v143"];
}
typedef int (*LemSqlOpenFn)(const char *, sqlite3 **, int, const char *);
typedef int (*LemSqlPrepareFn)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
typedef int (*LemSqlStepFn)(sqlite3_stmt *);
typedef const unsigned char *(*LemSqlTextFn)(sqlite3_stmt *, int);
typedef long long (*LemSqlInt64Fn)(sqlite3_stmt *, int);
typedef int (*LemSqlFinalizeFn)(sqlite3_stmt *);
typedef int (*LemSqlCloseFn)(sqlite3 *);
static void lemRefreshRecalledIds(void) {
    if (!lemAntiUnsendOn()) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *path = [NSBundle.mainBundle.privateFrameworksPath
            stringByAppendingPathComponent:
                @"LightSpeedEngine.framework/LightSpeedEngine"];
        void *h = dlopen(path.UTF8String, RTLD_NOW|RTLD_LOCAL);
        if (!h) return;
        LemSqlOpenFn sqlOpen = (LemSqlOpenFn)dlsym(h, "sqlite3_open_v2");
        LemSqlPrepareFn sqlPrepare =
            (LemSqlPrepareFn)dlsym(h, "sqlite3_prepare_v2");
        LemSqlStepFn sqlStep = (LemSqlStepFn)dlsym(h, "sqlite3_step");
        LemSqlTextFn sqlText = (LemSqlTextFn)dlsym(h, "sqlite3_column_text");
        LemSqlInt64Fn sqlInt = (LemSqlInt64Fn)dlsym(h, "sqlite3_column_int64");
        LemSqlFinalizeFn sqlFin =
            (LemSqlFinalizeFn)dlsym(h, "sqlite3_finalize");
        LemSqlCloseFn sqlClose = (LemSqlCloseFn)dlsym(h, "sqlite3_close");
        if (!sqlOpen || !sqlPrepare || !sqlStep || !sqlText || !sqlClose)
            return;
        // Candidate DB files inside the app container.
        NSMutableArray *files = [NSMutableArray array];
        NSFileManager *fm = NSFileManager.defaultManager;
        for (NSString *root in @[NSHomeDirectory(),
                [NSHomeDirectory() stringByAppendingPathComponent:@"Library"],
                [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"]]) {
            NSDirectoryEnumerator *en = [fm enumeratorAtPath:root];
            NSString *rel;
            while ((rel = en.nextObject) && files.count < 60) {
                if (en.level > 6) { [en skipDescendants]; continue; }
                NSString *low = rel.lowercaseString;
                if ([low hasSuffix:@".db"] || [low hasSuffix:@".sqlite"] ||
                    [low hasSuffix:@".sqlite3"])
                    [files addObject:[root stringByAppendingPathComponent:rel]];
            }
        }
        NSMutableSet *ids = [NSMutableSet set];
        NSMutableSet *tss = [NSMutableSet set];
        int rows = 0, opened = 0, cmDbs = 0;
        long long cmTotal = 0, cmTomb = 0, cmMarker = 0;
        // v1.4.4: v1.4.3 queried message_id/authoritative_message_id/
        // timestamp_ms on client_messages -- those are columns of the
        // custom_client_messages CTE, NOT the table (verified in IPA
        // strings), so prepare failed on every DB and rows stayed 0.
        // Real columns: pk, authoritative_ts_ms, display_ts_ms, text.
        const char *queries[] = {
            "SELECT pk, authoritative_ts_ms, display_ts_ms "
            "FROM client_messages WHERE text LIKE '%[Đã thu hồi]%'",
            "SELECT pk, authoritative_ts_ms, NULL "
            "FROM client_messages WHERE text LIKE '%[Đã thu hồi]%'",
        };
        for (NSString *file in files) {
            sqlite3 *db = NULL;
            // SQLITE_OPEN_READONLY=1; URI immutable off so WAL is read.
            if (sqlOpen(file.UTF8String, &db, 1 /*READONLY*/, NULL) != 0 || !db) {
                if (db) sqlClose(db);
                continue;
            }
            opened++;
            {   // Diagnostic: is this the LightSpeed DB, and does the
                // marker actually exist in it?
                sqlite3_stmt *cs = NULL;
                const char *cq = "SELECT count(*), "
                    "coalesce(sum(is_tombstoned),0), "
                    "coalesce(sum(text LIKE '%[Đã thu hồi]%'),0) "
                    "FROM client_messages";
                if (sqlPrepare(db, cq, -1, &cs, NULL) == 0 && cs) {
                    if (sqlStep(cs) == 100 && sqlInt) {
                        cmDbs++;
                        cmTotal += sqlInt(cs, 0);
                        cmTomb += sqlInt(cs, 1);
                        cmMarker += sqlInt(cs, 2);
                    }
                    if (sqlFin) sqlFin(cs);
                }
            }
            for (unsigned q = 0; q < 2; q++) {
                sqlite3_stmt *stmt = NULL;
                if (sqlPrepare(db, queries[q], -1, &stmt, NULL) != 0 || !stmt)
                    continue;
                while (sqlStep(stmt) == 100) { // SQLITE_ROW
                    rows++;
                    if (sqlInt) {
                        long long pk = sqlInt(stmt, 0);
                        if (pk > 0) [ids addObject:[@(pk) stringValue]];
                        for (int col = 1; col < 3; col++) {
                            long long ts = sqlInt(stmt, col);
                            if (ts > 0) [tss addObject:[@(ts) stringValue]];
                        }
                    }
                }
                if (sqlFin) sqlFin(stmt);
                break; // first query shape that prepares wins
            }
            sqlClose(db);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            lemLoadRecalledIds();
            NSUInteger before = lemRecalledIds.count;
            [lemRecalledIds unionSet:ids];
            [lemRecalledTs unionSet:tss];
            if (lemRecalledIds.count > 2000) {
                // Keep it bounded; newest recalls re-add on next poll.
                [lemRecalledIds removeAllObjects];
                [lemRecalledIds unionSet:ids];
            }
            if (lemRecalledIds.count != before) lemSaveRecalledIds();
            static int logTick = 0;
            if ((logTick++ % 6) == 0 || lemRecalledIds.count != before)
                MSGPDiag(@"recall-sql",
                    @"pill db v144 files=%d opened=%d cmDbs=%d cmTotal=%lld cmTomb=%lld cmMarker=%lld rows=%d ids=%d ts=%d",
                    (int)files.count, opened, cmDbs, cmTotal, cmTomb,
                    cmMarker, rows,
                    (int)lemRecalledIds.count, (int)lemRecalledTs.count);
        });
    });
}
static void lemRecordMarkerModel(id model) {
    if (!model) return;
    if (!lemMarkerModels)
        lemMarkerModels = [NSHashTable weakObjectsHashTable];
    [lemMarkerModels addObject:model];
    for (NSString *k in @[@"messageId", @"authoritativeMessageId"]) {
        if (![model respondsToSelector:NSSelectorFromString(k)]) continue;
        id v = nil;
        @try { v = [model valueForKey:k]; } @catch (__unused NSException *e) {}
        if ([v isKindOfClass:NSString.class] && [(NSString *)v length]) {
            if (!lemMarkerIds) lemMarkerIds = [NSMutableSet set];
            if (lemMarkerIds.count > 500) [lemMarkerIds removeAllObjects];
            [lemMarkerIds addObject:v];
        }
    }
}
static void lemInstallMarkerTextHook(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class c = NSClassFromString(@"MSGTempMessageListItemModel");
        if (!c) return;
        for (NSString *name in @[@"text", @"messageText", @"bodyText",
                @"captionText", @"displayText", @"contentText"]) {
            SEL sel = NSSelectorFromString(name);
            Method m = class_getInstanceMethod(c, sel);
            if (!m) continue;
            IMP orig = method_getImplementation(m);
            IMP repl = imp_implementationWithBlock(^id(id obj) {
                id v = ((id (*)(id, SEL))orig)(obj, sel);
                if ([v isKindOfClass:NSString.class] &&
                    [(NSString *)v containsString:kLEMMarker])
                    lemRecordMarkerModel(obj);
                return v;
            });
            if (!class_addMethod(c, sel, repl, method_getTypeEncoding(m)))
                class_replaceMethod(c, sel, repl, method_getTypeEncoding(m));
        }
    });
}

static BOOL lemGraphHasMarker(id obj, NSMutableSet *seen, int depth, int *budget) {
    if (!obj || depth > 4 || (*budget)-- <= 0) return NO;
    if ([obj isKindOfClass:NSString.class])
        return [(NSString *)obj containsString:kLEMMarker];
    if ([obj isKindOfClass:NSAttributedString.class])
        return [[(NSAttributedString *)obj string] containsString:kLEMMarker];
    if ([obj isKindOfClass:NSNumber.class] || [obj isKindOfClass:NSData.class] ||
        [obj isKindOfClass:NSDate.class] || [obj isKindOfClass:NSURL.class])
        return NO;
    NSValue *key = [NSValue valueWithPointer:(__bridge void *)obj];
    if ([seen containsObject:key]) return NO;
    [seen addObject:key];
    if ([obj isKindOfClass:NSArray.class] || [obj isKindOfClass:NSSet.class]) {
        for (id v in obj) if (lemGraphHasMarker(v, seen, depth+1, budget)) return YES;
        return NO;
    }
    if ([obj isKindOfClass:NSDictionary.class]) {
        for (id v in [(NSDictionary *)obj allValues])
            if (lemGraphHasMarker(v, seen, depth+1, budget)) return YES;
        return NO;
    }
    // v1.4.1 crashfix: v1.4.0 raw ivar traversal crashed on device
    // (EXC_BAD_ACCESS in object_getIvar/_class_lookUpIvar, 19:36 ips) —
    // Messenger's Swift/component objects are not safe to introspect by
    // ivar. KVC-only walk over known model keys, each guarded by
    // respondsToSelector + @try. No object_getIvar anywhere.
    if (lemMarkerModels && [lemMarkerModels containsObject:obj]) return YES;
    static NSArray *keys = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ keys = @[@"text", @"body", @"caption", @"messageText", @"bodyText",
        @"captionText", @"displayText", @"contentText", @"textBody",
        @"snippet", @"boundRow", @"boundModel", @"messageRow",
        @"generatedRow", @"source", @"generatedSource",
        @"messageId", @"authoritativeMessageId", @"message_id",
        @"authoritative_message_id", @"offlineThreadingId",
        @"actOfflineThreadingId", @"timestampMs", @"timestamp_ms",
        @"messageTimestampMs", @"sentTimestampMs",
        @"model", @"viewModel",
        @"pk", @"messagePk", @"clientMessagePk", @"messagePK",
        @"primarySortKey", @"authoritativeTsMs", @"displayTsMs",
        @"message", @"messageModel", @"item", @"itemModel", @"data",
        @"content", @"attachment", @"attachments", @"listItem",
        @"messageListItem", @"rowModel", @"cellModel"]; });
    for (NSString *k in keys) {
        if (![obj respondsToSelector:NSSelectorFromString(k)]) continue;
        id v = nil;
        @try { v = [obj valueForKey:k]; } @catch (__unused NSException *e) {}
        if (!v || v == obj) continue;
        if ([v isKindOfClass:NSString.class] &&
            ([(NSString *)v containsString:kLEMMarker] ||
             (lemMarkerIds && [lemMarkerIds containsObject:v])))
            return YES;
        // v1.4.3 pill-by-id: DB-recalled ids/timestamps.
        if (lemRecalledIds.count || lemRecalledTs.count) {
            NSString *sv = [v isKindOfClass:NSString.class] ? v :
                [v isKindOfClass:NSNumber.class] ?
                    [(NSNumber *)v stringValue] : nil;
            if (sv.length) {
                BOOL idKey = [k containsString:@"essageId"] ||
                    [k containsString:@"essage_id"] ||
                    [k containsString:@"fflineThreading"] ||
                    [k isEqualToString:@"pk"] ||
                    [k isEqualToString:@"messagePk"] ||
                    [k isEqualToString:@"clientMessagePk"] ||
                    [k isEqualToString:@"messagePK"];
                BOOL tsKey = [k containsString:@"imestamp"] ||
                    [k containsString:@"TsMs"] ||
                    [k isEqualToString:@"primarySortKey"];
                if (idKey && [lemRecalledIds containsObject:sv]) return YES;
                if (tsKey && [lemRecalledTs containsObject:sv]) return YES;
            }
        }
        if (depth < 3 && lemGraphHasMarker(v, seen, depth+1, budget))
            return YES;
    }
    return NO;
}
static const void *kLEMCellMarkerKey = &kLEMCellMarkerKey;
static BOOL lemCellHasMarker(UICollectionViewCell *cell) {
    if ([objc_getAssociatedObject(cell, kLEMCellMarkerKey) boolValue])
        return YES;
    // Fast path: any visible label/accessibility already showing marker.
    if ([cell.accessibilityLabel containsString:kLEMMarker]) return YES;
    NSMutableArray *stack = [NSMutableArray arrayWithObject:cell.contentView];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        if ([v.accessibilityLabel containsString:kLEMMarker]) return YES;
        if ([v isKindOfClass:UILabel.class] && v.tag != kLEMPillTag &&
            [((UILabel *)v).text containsString:kLEMMarker]) return YES;
        [stack addObjectsFromArray:v.subviews];
    }
    NSMutableSet *seen = [NSMutableSet set];
    int budget = 400;
    if (lemGraphHasMarker(cell, seen, 0, &budget)) return YES;
    // Models often hang off subviews/components, not the cell itself.
    stack = [NSMutableArray arrayWithArray:cell.contentView.subviews];
    while (stack.count) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        budget = 250;
        if (lemGraphHasMarker(v, seen, 0, &budget)) return YES;
        [stack addObjectsFromArray:v.subviews];
    }
    return NO;
}
static void lemCollectCells(UIView *view, NSMutableArray *out) {
    if ([view isKindOfClass:UICollectionViewCell.class]) [out addObject:view];
    for (UIView *sub in view.subviews) lemCollectCells(sub, out);
}
static UIView *lemLargestMediaView(UIView *view, UIView *best, int *bestScore) {
    NSString *cls = NSStringFromClass([view class]);
    BOOL mediaClass = [view isKindOfClass:UIImageView.class] ||
        [cls containsString:@"Image"] || [cls containsString:@"Media"] ||
        [cls containsString:@"Sticker"] || [cls containsString:@"Photo"] ||
        [cls containsString:@"Video"] || [cls containsString:@"Generated"];
    CGFloat w = view.bounds.size.width, h = view.bounds.size.height;
    if (view.tag != kLEMPillTag && w >= 60 && h >= 60 &&
        ![view isKindOfClass:UILabel.class] &&
        ![view isKindOfClass:UIButton.class]) {
        int score = (int)(w * h) + (mediaClass ? 1000000 : 0);
        if ((mediaClass || (w >= 100 && h >= 100)) && score > *bestScore) {
            best = view; *bestScore = score;
        }
    }
    for (UIView *sub in view.subviews)
        best = lemLargestMediaView(sub, best, bestScore);
    return best;
}
static void lemCensusCell(UICollectionViewCell *cell) {
    static int logged = 0;
    if (logged >= 6) return;
    NSMutableArray *parts = [NSMutableArray array];
    NSMutableArray *stack = [NSMutableArray arrayWithObject:cell.contentView];
    while (stack.count && parts.count < 14) {
        UIView *v = stack.lastObject; [stack removeLastObject];
        CGFloat w = v.bounds.size.width, h = v.bounds.size.height;
        if (w >= 40 && h >= 40)
            [parts addObject:[NSString stringWithFormat:@"%@:%dx%d",
                NSStringFromClass([v class]), (int)w, (int)h]];
        [stack addObjectsFromArray:v.subviews];
    }
    if (parts.count) {
        logged++;
        MSGPDiag(@"recall-sql", @"pill census v144 %@ views=%@",
            NSStringFromClass([cell class]),
            [parts componentsJoinedByString:@","]);
    }
}
static void lemScanPills(void) {
    static int scanCount = 0;
    scanCount++;
    BOOL census = (scanCount % 16 == 1); // ~every 10s
    int cells = 0, marker = 0, media = 0, pills = 0;
    NSMutableDictionary *classes = [NSMutableDictionary dictionary];
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        NSMutableArray *found = [NSMutableArray array];
        lemCollectCells(window, found);
        for (UICollectionViewCell *cell in found) {
            cells++;
            NSString *cls = NSStringFromClass([cell class]);
            classes[cls] = @([classes[cls] intValue] + 1);
            UILabel *pill = [cell.contentView viewWithTag:kLEMPillTag];
            BOOL hasMarker = lemAntiUnsendOn() && lemCellHasMarker(cell);
            int score = 0;
            UIView *mediaView =
                lemLargestMediaView(cell.contentView, nil, &score);
            if (hasMarker) marker++;
            if (mediaView) media++;
            if (census && [cls containsString:@"MessageRow"])
                lemCensusCell(cell);
            if (!hasMarker || !mediaView) { [pill removeFromSuperview]; continue; }
            if (!pill) {
                pill = [[UILabel alloc] init];
                pill.tag = kLEMPillTag;
                pill.text = kLEMMarker;
                pill.font = [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
                pill.textColor = UIColor.whiteColor;
                pill.textAlignment = NSTextAlignmentCenter;
                pill.backgroundColor = [UIColor.blackColor colorWithAlphaComponent:0.55];
                pill.layer.cornerRadius = 9;
                pill.layer.masksToBounds = YES;
                pill.userInteractionEnabled = NO;
                [cell.contentView addSubview:pill];
            }
            CGRect mf = [mediaView.superview convertRect:mediaView.frame
                                                  toView:cell.contentView];
            pill.frame = CGRectMake(CGRectGetMinX(mf) + 6,
                                    CGRectGetMaxY(mf) - 24, 84, 18);
            [cell.contentView bringSubviewToFront:pill];
            pills++;
        }
    }
    if (census && cells > 0) {
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *cls in [classes keysSortedByValueUsingSelector:
                 @selector(compare:)].reverseObjectEnumerator) {
            [parts addObject:[NSString stringWithFormat:@"%@:%d", cls,
                              [classes[cls] intValue]]];
            if (parts.count >= 6) break;
        }
        MSGPDiag(@"recall-sql",
            @"pill scan v144 cells=%d marker=%d media=%d pills=%d ids=%d classes=%@",
            cells, marker, media, pills, (int)lemRecalledIds.count,
            [parts componentsJoinedByString:@","]);
    }
}
static void lemInstallBoundHooks(void) {
    // v1.4.3: exact cell classes from device census. Capture the bound
    // row/model argument at bind time (strings: setBoundRow:,
    // setBoundModel:, setMessageRow:) and graph-check it for marker.
    for (NSString *clsName in @[@"MSGMessageRowCell",
            @"MSGMessageListMountableCell",
            @"MSGListContentHostingCollectionViewCell"]) {
        Class c = NSClassFromString(clsName);
        if (!c) continue;
        for (NSString *name in @[@"setBoundRow:", @"setBoundModel:",
                @"setMessageRow:"]) {
            SEL sel = NSSelectorFromString(name);
            Method m = class_getInstanceMethod(c, sel);
            if (!m) continue;
            static NSMutableSet *hooked = nil;
            if (!hooked) hooked = [NSMutableSet set];
            NSString *hk = [NSString stringWithFormat:@"%@/%@",
                clsName, name];
            if ([hooked containsObject:hk]) continue;
            [hooked addObject:hk];
            // Only hook if this class (not superclass) defines it, or
            // shadow it on this class via addMethod.
            IMP orig = method_getImplementation(m);
            IMP repl = imp_implementationWithBlock(
                ^(__unsafe_unretained id cell, id arg) {
                ((void (*)(id, SEL, id))orig)(cell, sel, arg);
                if (arg) {
                    NSMutableSet *seen = [NSMutableSet set];
                    int budget = 400;
                    BOOL hit = lemGraphHasMarker(arg, seen, 0, &budget);
                    objc_setAssociatedObject(cell, kLEMCellMarkerKey,
                        @(hit), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    if (hit) dispatch_async(dispatch_get_main_queue(),
                        ^{ lemScanPills(); });
                }
            });
            if (!class_addMethod(c, sel, repl, method_getTypeEncoding(m)))
                class_replaceMethod(c, sel, repl, method_getTypeEncoding(m));
        }
    }
}
static void lemInstallPill(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lemLoadRecalledIds();
        lemRefreshRecalledIds();
        dispatch_source_t dbTimer = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(dbTimer,
            dispatch_time(DISPATCH_TIME_NOW, 5*NSEC_PER_SEC),
            5*NSEC_PER_SEC, NSEC_PER_SEC);
        dispatch_source_set_event_handler(dbTimer,
            ^{ lemRefreshRecalledIds(); });
        dispatch_resume(dbTimer);
        static dispatch_source_t dbKeepAlive;
        dbKeepAlive = dbTimer;
        (void)dbKeepAlive; // -Werror,-Wunused-but-set-variable
        lemInstallMarkerTextHook();
        lemInstallBoundHooks();
        for (NSNumber *d in @[@2,@6,@15])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(d.doubleValue*NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                    lemInstallMarkerTextHook(); lemInstallBoundHooks(); });
        Class cellClass = UICollectionViewCell.class;
        SEL sel = @selector(prepareForReuse);
        Method m = class_getInstanceMethod(cellClass, sel);
        IMP orig = method_getImplementation(m);
        IMP repl = imp_implementationWithBlock(^(__unsafe_unretained UICollectionViewCell *cell) {
            [[cell.contentView viewWithTag:kLEMPillTag] removeFromSuperview];
            objc_setAssociatedObject(cell, kLEMCellMarkerKey, nil,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            ((void (*)(id, SEL))orig)(cell, sel);
        });
        method_setImplementation(m, repl);
        // Also rescan on layout of any cell (bind/layout point) — cheap:
        // layoutSubviews fires on bind; throttle to one scan per 0.3s.
        SEL lsel = @selector(layoutSubviews);
        Method lm = class_getInstanceMethod(cellClass, lsel);
        IMP lorig = method_getImplementation(lm);
        IMP lrepl = imp_implementationWithBlock(^(__unsafe_unretained UICollectionViewCell *cell) {
            ((void (*)(id, SEL))lorig)(cell, lsel);
            static NSTimeInterval last = 0;
            NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
            if (now - last > 0.3) {
                last = now;
                dispatch_async(dispatch_get_main_queue(), ^{ lemScanPills(); });
            }
        });
        method_setImplementation(lm, lrepl);
        dispatch_source_t timer = dispatch_source_create(
            DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(timer,
            dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
            (uint64_t)(0.6 * NSEC_PER_SEC), (uint64_t)(0.1 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(timer, ^{ lemScanPills(); });
        dispatch_resume(timer);
        static dispatch_source_t keepAlive;
        keepAlive = timer;
        (void)keepAlive; // -Werror,-Wunused-but-set-variable
        MSGPDiag(@"recall-sql", @"pill installed v144 inLem144=1");
    });
}

__attribute__((constructor(102))) static void lemSQLBoot(void) {
    if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.facebook.Messenger"])
        return;
    lemInstallOnce();
    dispatch_async(dispatch_get_main_queue(), ^{ lemInstallPill(); });
    // Model classes may register late; retry a few times.
    for (NSNumber *d in @[@0.5,@2,@6,@15]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(d.doubleValue*NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{ lemInstallModelGetters(); });
    }
}
