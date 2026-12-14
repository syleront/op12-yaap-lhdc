// lhdcpatch: finds and removes the LHDC v5 gate in AOSP's Bluetooth stack (libbluetooth_jni.so, arm64).
//
// AOSP 17 packages/modules/Bluetooth, system/stack/a2dp/a2dp_codec_config.cc, A2dpCodecs::init():
//     if (!com_android_bluetooth_flags_lhdc_codec_support() &&
//         codec_index == BTAV_A2DP_CODEC_INDEX_SOURCE_LHDCV5) {          // index 7
//       codec_priority = BTAV_A2DP_CODEC_PRIORITY_DISABLED;
//       log::info("LHDCv5 codec disabled");
//     }
// With the flag built as disabled this compiles to (YAAP CP2A.260605.016, 0x7c0ed4):
//     bl   <flag getter>             ; shared "return false" stub, cannot be patched itself
//     cmp  wN, #0x7                  ; codec_index == LHDCV5 ?
//     b.ne SKIP
//     tbnz w0, #0, SKIP              ; flag true -> keep the codec      <- patched to: b SKIP
//     ... adrp/add "LHDCv5 codec disabled" ... SKIP:
// The site is accepted only if it matches exactly that shape (cmp #7, b.ne and tbnz w0 to the same forward
// target, a reference to the log string between the tbnz and the target) and exactly once in the file.
//
//   lhdcpatch find  <lib>          prints OFFSET=<dec> STOCK_BYTES=<hex> PATCHED_BYTES=<hex> (file bytes, LE)
//   lhdcpatch patch <lib> <out>    writes a patched copy (4 bytes differ), re-reads and checks it
// Exit: 0 ok, 1 error, 2 log string absent (the branch is compiled out: flag built in as enabled, or the code
// changed), 3 string present but no unique site of the expected shape (unknown build: do not patch).
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static const char NEEDLE[] = "LHDCv5 codec disabled";

typedef struct { uint8_t *d; size_t n; } buf_t;

static int load(const char *p, buf_t *b) {
    int fd = open(p, O_RDONLY | O_CLOEXEC);
    if (fd < 0) { fprintf(stderr, "open %s: %s\n", p, strerror(errno)); return -1; }
    struct stat st;
    if (fstat(fd, &st) || st.st_size <= 0) { close(fd); fprintf(stderr, "stat %s failed\n", p); return -1; }
    b->n = (size_t)st.st_size; b->d = malloc(b->n);
    size_t got = 0;
    while (b->d && got < b->n) {
        ssize_t r = read(fd, b->d + got, b->n - got);
        if (r <= 0) break;
        got += (size_t)r;
    }
    close(fd);
    if (!b->d || got != b->n) { fprintf(stderr, "read %s failed\n", p); return -1; }
    return 0;
}

static uint32_t rd32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static int64_t sext(uint64_t v, int bits) { uint64_t m = 1ull << (bits - 1); return (int64_t)((v ^ m) - m); }

typedef struct { uint64_t off, addr, size; int exec; } sec_t;

typedef struct {
    sec_t sec[512]; int nsec;
    uint64_t str_va;
    uint64_t site_off, site_va, target_va;
    uint32_t stock, patched;
} res_t;

// 0 ok, else exit code
static int analyse(const buf_t *b, res_t *r) {
    memset(r, 0, sizeof *r);
    if (b->n < sizeof(Elf64_Ehdr)) { fprintf(stderr, "not an ELF file\n"); return 1; }
    const Elf64_Ehdr *eh = (const Elf64_Ehdr *)b->d;
    if (memcmp(eh->e_ident, ELFMAG, SELFMAG) || eh->e_ident[EI_CLASS] != ELFCLASS64 ||
        eh->e_ident[EI_DATA] != ELFDATA2LSB || eh->e_machine != EM_AARCH64) {
        fprintf(stderr, "not a 64-bit little-endian AArch64 ELF\n"); return 1;
    }
    if (eh->e_shentsize != sizeof(Elf64_Shdr) || eh->e_shnum == 0 || eh->e_shnum > 512 ||
        eh->e_shoff + (uint64_t)eh->e_shnum * sizeof(Elf64_Shdr) > b->n) {
        fprintf(stderr, "bad section headers\n"); return 1;
    }
    const Elf64_Shdr *sh = (const Elf64_Shdr *)(b->d + eh->e_shoff);
    for (int i = 0; i < eh->e_shnum; i++) {
        if (sh[i].sh_type != SHT_PROGBITS || !(sh[i].sh_flags & SHF_ALLOC)) continue;
        if (sh[i].sh_offset + sh[i].sh_size > b->n) { fprintf(stderr, "section %d out of file\n", i); return 1; }
        sec_t *s = &r->sec[r->nsec++];
        s->off = sh[i].sh_offset; s->addr = sh[i].sh_addr; s->size = sh[i].sh_size;
        s->exec = (sh[i].sh_flags & SHF_EXECINSTR) != 0;
    }

    // 1. the log string, exactly once, in a non-executable allocated section
    size_t nl = sizeof NEEDLE - 1; int hits = 0;
    for (size_t o = 0; o + nl <= b->n; o++) {
        if (b->d[o] != 'L' || memcmp(b->d + o, NEEDLE, nl)) continue;
        for (int i = 0; i < r->nsec; i++) {
            const sec_t *s = &r->sec[i];
            if (!s->exec && o >= s->off && o < s->off + s->size) { r->str_va = s->addr + (o - s->off); hits++; }
        }
    }
    if (hits == 0) { fprintf(stderr, "string \"%s\" not found\n", NEEDLE); return 2; }
    if (hits > 1) { fprintf(stderr, "string found %d times\n", hits); return 3; }

    // 2. adrp xd, page(str) ; (within 8 insns) add xd', xd, #lo12(str)  -> xref. Walk back from it to the site.
    int sites = 0;
    for (int i = 0; i < r->nsec; i++) {
        const sec_t *s = &r->sec[i];
        if (!s->exec) continue;
        const uint8_t *base = b->d + s->off;
        uint64_t n = s->size / 4;
        for (uint64_t k = 0; k < n; k++) {
            uint32_t in = rd32(base + 4 * k);
            if ((in & 0x9F000000) != 0x90000000) continue;                  // ADRP
            uint64_t pc = s->addr + 4 * k;
            int64_t imm = sext(((uint64_t)((in >> 5) & 0x7FFFF) << 2) | ((in >> 29) & 3), 21) << 12;
            if ((pc & ~0xFFFull) + imm != (r->str_va & ~0xFFFull)) continue;
            uint32_t rd = in & 31;
            for (uint64_t j = k + 1; j < n && j <= k + 8; j++) {
                uint32_t a = rd32(base + 4 * j);
                if ((a & 0xFFC00000) != 0x91000000) continue;                // ADD Xd, Xn, #imm12 (no shift)
                if (((a >> 5) & 31) != rd || ((a >> 10) & 0xFFF) != (r->str_va & 0xFFF)) continue;
                uint64_t xref = s->addr + 4 * j;
                // back up to 48 instructions for: cmp wN,#7 ; b.ne T ; tbnz w0,#0,T  with T > xref
                for (uint64_t t = j; t >= 2 && t + 48 > j; t--) {
                    uint32_t tb = rd32(base + 4 * t);
                    if ((tb & 0xFFF8001F) != 0x37000000) continue;           // TBNZ W0, #0
                    uint64_t tva = s->addr + 4 * t;
                    uint64_t T = tva + 4 * sext((tb >> 5) & 0x3FFF, 14);
                    uint32_t bne = rd32(base + 4 * (t - 1)), cmp = rd32(base + 4 * (t - 2));
                    if (T <= xref || T >= s->addr + s->size) continue;
                    if ((bne & 0xFF00001F) != 0x54000001) continue;          // B.NE
                    if (tva - 4 + 4 * sext((bne >> 5) & 0x7FFFF, 19) != T) continue;
                    if ((cmp & 0xFFFFFC1F) != 0x71001C1F) continue;          // CMP Wn, #7
                    if (sites && r->site_va == tva) break;                   // same site via another xref
                    sites++;
                    r->site_va = tva; r->target_va = T;
                    r->site_off = s->off + 4 * t;
                    r->stock = tb;
                    r->patched = 0x14000000 | (uint32_t)(((T - tva) >> 2) & 0x03FFFFFF);
                    break;
                }
            }
        }
    }
    if (sites != 1) { fprintf(stderr, "%d sites of the expected shape (need exactly 1)\n", sites); return 3; }
    return 0;
}

static void le_hex(uint32_t v, char out[9]) {
    snprintf(out, 9, "%02x%02x%02x%02x", v & 255, (v >> 8) & 255, (v >> 16) & 255, v >> 24);
}

int main(int argc, char **argv) {
    if (argc < 3 || (strcmp(argv[1], "find") && strcmp(argv[1], "patch")) ||
        (!strcmp(argv[1], "patch") && argc < 4)) {
        fprintf(stderr, "usage: %s find <lib> | patch <lib> <out>\n", argv[0]); return 1;
    }
    buf_t b; res_t r;
    if (load(argv[2], &b)) return 1;
    int rc = analyse(&b, &r);
    if (rc) return rc;
    char sh[9], ph[9];
    le_hex(r.stock, sh); le_hex(r.patched, ph);
    if (!strcmp(argv[1], "find")) {
        printf("OFFSET=%llu STOCK_BYTES=%s PATCHED_BYTES=%s SITE_VA=0x%llx TARGET_VA=0x%llx STRING_VA=0x%llx\n",
               (unsigned long long)r.site_off, sh, ph, (unsigned long long)r.site_va,
               (unsigned long long)r.target_va, (unsigned long long)r.str_va);
        return 0;
    }
    // patch: write to <out>.tmp, fsync, rename; then re-read and compare everything
    uint8_t *p = b.d + r.site_off;
    p[0] = r.patched & 255; p[1] = (r.patched >> 8) & 255; p[2] = (r.patched >> 16) & 255; p[3] = r.patched >> 24;
    size_t ol = strlen(argv[3]) + 5; char *tmp = malloc(ol);
    snprintf(tmp, ol, "%s.tmp", argv[3]);
    int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
    if (fd < 0) { fprintf(stderr, "create %s: %s\n", tmp, strerror(errno)); return 1; }
    size_t put = 0;
    while (put < b.n) { ssize_t w = write(fd, b.d + put, b.n - put); if (w <= 0) break; put += (size_t)w; }
    if (put != b.n || fsync(fd) || close(fd) || rename(tmp, argv[3])) {
        fprintf(stderr, "write %s failed\n", argv[3]); unlink(tmp); return 1;
    }
    buf_t o, s;
    if (load(argv[3], &o) || load(argv[2], &s) || o.n != s.n) { fprintf(stderr, "verify: size\n"); return 1; }
    size_t diff = 0;
    for (size_t i = 0; i < o.n; i++)
        if (o.d[i] != s.d[i] && (i < r.site_off || i >= r.site_off + 4)) { fprintf(stderr, "verify: byte %zu\n", i); return 1; }
        else if (o.d[i] != s.d[i]) diff++;
    if (rd32(o.d + r.site_off) != r.patched || diff == 0) { fprintf(stderr, "verify: patch not in file\n"); return 1; }
    printf("OFFSET=%llu STOCK_BYTES=%s PATCHED_BYTES=%s differing=%zu\n", (unsigned long long)r.site_off, sh, ph, diff);
    return 0;
}
