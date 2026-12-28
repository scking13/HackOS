#!/usr/bin/env python3
"""
HackOS 95 Package Builder & Multi-Object ELF32 ET_DYN PIE Linker (tools/mkhpk.py)
Pure Python 3 stdlib — zero external dependencies.

Usage:
  Link one or more ELF32 ET_REL objects (ASM or C) into a PIE .hpk:
    python tools/mkhpk.py --elf-obj life95.o hacklibc.o --entry app_init \
        --name life95 --title "Conway's Life 95" --version 1.0.0 --type gui \
        --def-w 360 --def-h 336 --min-w 350 --min-h 320 -o build/repo/life95.hpk

  Pack an already-linked ELF32 (ET_DYN or ET_EXEC):
    python tools/mkhpk.py --elf app.elf ... -o out.hpk

  Pack a flat binary into HXA1 .hpk:
    python tools/mkhpk.py --hxa app.bin --entry-off 0 --bss 0 ... -o out.hpk

  Generate repo.txt + index.html for a directory of .hpk files:
    python tools/mkhpk.py --repo build/repo
"""

import argparse
import hashlib
import html
import os
import struct
import sys

HPK_F_GUI   = 0x0001
HPK_F_CLI   = 0x0002
HPK_F_HLZ4  = 0x0004
HPK_F_ELF32 = 0x0008
HPK_F_HXA1  = 0x0010
HPK_F_KMOD  = 0x0020

# ELF constants
ET_REL  = 1
ET_EXEC = 2
ET_DYN  = 3
EM_386  = 3

PT_LOAD    = 1
PT_DYNAMIC = 2
PF_R, PF_W, PF_X = 4, 2, 1

SHT_PROGBITS = 1
SHT_SYMTAB   = 2
SHT_STRTAB   = 3
SHT_NOBITS   = 8
SHT_REL      = 9
SHF_ALLOC     = 2
SHF_EXECINSTR = 4

SHN_UNDEF  = 0
SHN_ABS    = 0xFFF1
SHN_COMMON = 0xFFF2

STB_LOCAL  = 0
STB_GLOBAL = 1
STB_WEAK   = 2

R_386_NONE     = 0
R_386_32       = 1
R_386_PC32     = 2
R_386_PLT32    = 4
R_386_RELATIVE = 8

DT_NULL   = 0
DT_REL    = 17
DT_RELSZ  = 18
DT_RELENT = 19


def lz4_compress(src: bytes) -> bytes:
    """Block compressor compatible with HackOS HLZ4 (stage2.asm & pkg.asm)."""
    n = len(src)
    out = bytearray()
    head = [-1] * 65536
    chain = [-1] * 65536
    MAX_CHAIN = 64

    def insert(pos: int):
        if pos + 4 > n:
            return
        v = struct.unpack_from("<I", src, pos)[0]
        h = ((v * 2654435761) >> 16) & 0xFFFF
        chain[pos & 0xFFFF] = head[h]
        head[h] = pos

    def find_best(pos: int):
        if pos + 4 > n:
            return 0, 0
        v = struct.unpack_from("<I", src, pos)[0]
        h = ((v * 2654435761) >> 16) & 0xFFFF
        prev = head[h]
        steps = 0
        best_len = 0
        best_off = 0
        max_len = min(1024, n - 5 - pos)
        while prev >= 0 and 0 < (pos - prev) <= 65535 and steps < MAX_CHAIN:
            if src[prev:prev + 4] == src[pos:pos + 4]:
                ml = 4
                while ml < max_len and src[prev + ml] == src[pos + ml]:
                    ml += 1
                if ml > best_len:
                    best_len = ml
                    best_off = pos - prev
                    if best_len >= 1024:
                        break
            nxt = chain[prev & 0xFFFF]
            if nxt >= prev:
                break
            prev = nxt
            steps += 1
        return best_len, best_off

    anchor = 0
    i = 0
    while i < n - 12:
        ml, off = find_best(i)
        insert(i)
        if ml >= 4:
            if i + 1 < n - 12:
                ml2, _ = find_best(i + 1)
                if ml2 > ml + 1:
                    i += 1
                    continue
            lit_len = i - anchor
            tok = (min(lit_len, 15) << 4) | min(ml - 4, 15)
            out.append(tok)
            if lit_len >= 15:
                rem = lit_len - 15
                while rem >= 255:
                    out.append(255)
                    rem -= 255
                out.append(rem)
            out += src[anchor:i]
            out += struct.pack("<H", off)
            if ml - 4 >= 15:
                rem = ml - 4 - 15
                while rem >= 255:
                    out.append(255)
                    rem -= 255
                out.append(rem)
            end_m = i + ml
            for k in range(i + 1, min(end_m, n - 12)):
                insert(k)
            i = end_m
            anchor = i
            continue
        i += 1

    last_lit = n - anchor
    out.append(min(last_lit, 15) << 4)
    if last_lit >= 15:
        rem = last_lit - 15
        while rem >= 255:
            out.append(255)
            rem -= 255
        out.append(rem)
    out += src[anchor:]
    return bytes(out)


def lz4_decompress(comp: bytes, raw_len: int) -> bytes:
    dst = bytearray()
    si = 0
    end = len(comp)
    while si < end:
        tok = comp[si]
        si += 1
        lit = tok >> 4
        if lit == 15:
            while True:
                b = comp[si]
                si += 1
                lit += b
                if b != 255:
                    break
        dst += comp[si:si + lit]
        si += lit
        if si >= end:
            break
        off = struct.unpack_from("<H", comp, si)[0]
        si += 2
        if off == 0 or off > len(dst):
            raise ValueError(f"Bad LZ4 offset {off} at dst={len(dst)}")
        ml = tok & 15
        if ml == 15:
            while True:
                b = comp[si]
                si += 1
                ml += b
                if b != 255:
                    break
        ml += 4
        for _ in range(ml):
            dst.append(dst[-off])
    if len(dst) != raw_len:
        raise ValueError(f"LZ4 size mismatch: {len(dst)} vs {raw_len}")
    return bytes(dst)


def align_up(val: int, align: int) -> int:
    if align <= 1:
        return val
    return (val + align - 1) & ~(align - 1)


def _get_str(tbl: bytes, off: int) -> str:
    end = tbl.find(b"\x00", off)
    return tbl[off:end if end != -1 else len(tbl)].decode("ascii", "replace")


def _parse_et_rel(obj_bytes: bytes, label: str):
    if len(obj_bytes) < 52 or obj_bytes[:4] != b"\x7fELF":
        raise ValueError(f"{label}: Not an ELF file")
    ei_class, ei_data = obj_bytes[4], obj_bytes[5]
    e_type, e_machine = struct.unpack_from("<HH", obj_bytes, 16)
    e_shoff = struct.unpack_from("<I", obj_bytes, 32)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", obj_bytes, 46)
    if ei_class != 1 or ei_data != 1 or e_type != ET_REL or e_machine != EM_386:
        raise ValueError(f"{label}: Expected 32-bit LE i386 ET_REL ELF object")

    sections = []
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        sh = struct.unpack_from("<IIIIIIIIII", obj_bytes, off)
        sections.append({
            "idx": i, "name_off": sh[0], "type": sh[1], "flags": sh[2],
            "addr": sh[3], "offset": sh[4], "size": sh[5], "link": sh[6],
            "info": sh[7], "addralign": max(1, sh[8]), "entsize": sh[9],
        })

    shstr_sec = sections[e_shstrndx]
    shstr = obj_bytes[shstr_sec["offset"]:shstr_sec["offset"] + shstr_sec["size"]]
    for s in sections:
        s["name"] = _get_str(shstr, s["name_off"])

    symtab_sec = next((s for s in sections if s["type"] == SHT_SYMTAB), None)
    if symtab_sec is None:
        raise ValueError(f"{label}: ELF object has no symbol table")
    strtab_sec = sections[symtab_sec["link"]]
    strtab = obj_bytes[strtab_sec["offset"]:strtab_sec["offset"] + strtab_sec["size"]]
    syms = []
    num_syms = symtab_sec["size"] // max(1, symtab_sec["entsize"])
    for i in range(num_syms):
        off = symtab_sec["offset"] + i * symtab_sec["entsize"]
        st_name, st_value, st_size, st_info, st_other, st_shndx = struct.unpack_from("<IIIBBH", obj_bytes, off)
        syms.append({
            "name": _get_str(strtab, st_name),
            "value": st_value, "size": st_size,
            "bind": st_info >> 4, "type": st_info & 0x0F,
            "shndx": st_shndx,
        })

    return {"label": label, "bytes": obj_bytes, "sections": sections, "syms": syms}


def link_elf32_pie(obj_list, entry_name: str) -> bytes:
    """Link one or more 32-bit x86 ET_REL ELF objects into a single ET_DYN PIE ELF32."""
    objs = [_parse_et_rel(b, lbl) for (lbl, b) in obj_list]

    # Collect ALLOC sections across all objects: progbits first, then nobits
    prog_items = []
    bss_items = []
    for oi, obj in enumerate(objs):
        for s in obj["sections"]:
            if not (s["flags"] & SHF_ALLOC):
                continue
            if s["type"] == SHT_NOBITS:
                bss_items.append((oi, s))
            else:
                prog_items.append((oi, s))

    # Executable sections first, then read-only/data
    prog_items.sort(key=lambda it: (0 if (it[1]["flags"] & SHF_EXECINSTR) else 1, it[0], it[1]["idx"]))

    BASE_OFF = 128
    cursor = BASE_OFF
    image = bytearray(BASE_OFF)
    sec_vaddr = {}  # (obj_idx, sh_idx) -> vaddr

    for oi, s in prog_items:
        cursor = align_up(cursor, max(4, s["addralign"]))
        while len(image) < cursor:
            image.append(0)
        sec_vaddr[(oi, s["idx"])] = cursor
        data = objs[oi]["bytes"][s["offset"]:s["offset"] + s["size"]]
        image += data
        cursor += s["size"]

    # Reserve .rel.dyn and .dynamic right after progbits (file-backed)
    rel_count_est = 0
    for oi, obj in enumerate(objs):
        for rs in obj["sections"]:
            if rs["type"] == SHT_REL and (oi, rs["info"]) in sec_vaddr:
                rel_count_est += rs["size"] // 8

    cursor = align_up(cursor, 4)
    while len(image) < cursor:
        image.append(0)
    rel_dyn_vaddr = cursor
    rel_dyn_space = rel_count_est * 8
    image += b"\x00" * rel_dyn_space
    cursor += rel_dyn_space

    cursor = align_up(cursor, 4)
    while len(image) < cursor:
        image.append(0)
    dyn_vaddr = cursor
    dyn_size = 4 * 8
    image += b"\x00" * dyn_size
    cursor += dyn_size

    filesz_end = cursor
    bss_cursor = align_up(cursor, 16)
    for oi, s in bss_items:
        bss_cursor = align_up(bss_cursor, max(4, s["addralign"]))
        sec_vaddr[(oi, s["idx"])] = bss_cursor
        bss_cursor += s["size"]

    # Allocate SHN_COMMON symbols in .bss
    common_vaddr = {}
    for obj in objs:
        for sym in obj["syms"]:
            if sym["shndx"] == SHN_COMMON and sym["name"]:
                cur_sz, cur_al = common_vaddr.get(sym["name"], (0, 1))
                align = max(1, sym["value"])
                size = max(cur_sz, sym["size"])
                common_vaddr[sym["name"]] = (size, max(cur_al, align))

    common_addr = {}
    for name, (sz, al) in common_vaddr.items():
        bss_cursor = align_up(bss_cursor, max(4, al))
        common_addr[name] = bss_cursor
        bss_cursor += sz

    memsz_end = bss_cursor

    # Build global symbol table (STB_GLOBAL / STB_WEAK)
    global_syms = {}
    for name, addr in common_addr.items():
        global_syms[name] = (STB_WEAK, addr)

    for oi, obj in enumerate(objs):
        for sym in obj["syms"]:
            if sym["bind"] not in (STB_GLOBAL, STB_WEAK) or not sym["name"]:
                continue
            if sym["shndx"] == SHN_UNDEF or sym["shndx"] == SHN_COMMON:
                continue
            if sym["shndx"] == SHN_ABS:
                addr = sym["value"]
            elif (oi, sym["shndx"]) in sec_vaddr:
                addr = sec_vaddr[(oi, sym["shndx"])] + sym["value"]
            else:
                continue
            prev = global_syms.get(sym["name"])
            if prev is None or (prev[0] == STB_WEAK and sym["bind"] == STB_GLOBAL):
                global_syms[sym["name"]] = (sym["bind"], addr)

    def resolve_sym(oi: int, sym_idx: int) -> int:
        sym = objs[oi]["syms"][sym_idx]
        if sym["shndx"] == SHN_ABS:
            return sym["value"]
        if sym["shndx"] == SHN_UNDEF or sym["shndx"] == SHN_COMMON:
            if sym["name"] in global_syms:
                return global_syms[sym["name"]][1]
            raise ValueError(f"{objs[oi]['label']}: Undefined symbol '{sym['name']}'")
        if (oi, sym["shndx"]) not in sec_vaddr:
            if sym["name"] in global_syms:
                return global_syms[sym["name"]][1]
            raise ValueError(f"{objs[oi]['label']}: Symbol '{sym['name']}' in unallocated section {sym['shndx']}")
        return sec_vaddr[(oi, sym["shndx"])] + sym["value"]

    # Apply relocations across all objects (collect all undefined symbols first)
    undefined_syms = set()
    for oi, obj in enumerate(objs):
        raw = obj["bytes"]
        for rs in obj["sections"]:
            if rs["type"] != SHT_REL or (oi, rs["info"]) not in sec_vaddr:
                continue
            n_rel = rs["size"] // 8
            for i in range(n_rel):
                r_off, r_info = struct.unpack_from("<II", raw, rs["offset"] + i * 8)
                r_sym = r_info >> 8
                r_type = r_info & 0xFF
                if r_type == R_386_NONE:
                    continue
                sym = obj["syms"][r_sym]
                if sym["shndx"] == SHN_ABS:
                    continue
                if sym["shndx"] in (SHN_UNDEF, SHN_COMMON):
                    if sym["name"] not in global_syms:
                        undefined_syms.add(sym["name"])
                elif (oi, sym["shndx"]) not in sec_vaddr and sym["name"] not in global_syms:
                    undefined_syms.add(sym["name"])
    if undefined_syms:
        names = ", ".join(sorted(undefined_syms))
        raise ValueError(f"Undefined symbol(s) ({len(undefined_syms)}): {names}")

    dyn_rel_entries = []
    for oi, obj in enumerate(objs):
        raw = obj["bytes"]
        for rs in obj["sections"]:
            if rs["type"] != SHT_REL or (oi, rs["info"]) not in sec_vaddr:
                continue
            target_va = sec_vaddr[(oi, rs["info"])]
            n_rel = rs["size"] // 8
            for i in range(n_rel):
                r_off, r_info = struct.unpack_from("<II", raw, rs["offset"] + i * 8)
                r_sym = r_info >> 8
                r_type = r_info & 0xFF
                place = target_va + r_off
                if r_type == R_386_NONE:
                    continue
                S = resolve_sym(oi, r_sym)
                A = struct.unpack_from("<i", image, place)[0]
                if r_type == R_386_32:
                    val = (S + A) & 0xFFFFFFFF
                    struct.pack_into("<I", image, place, val)
                    dyn_rel_entries.append((place, R_386_RELATIVE))
                elif r_type in (R_386_PC32, R_386_PLT32):
                    val = (S + A - place) & 0xFFFFFFFF
                    struct.pack_into("<I", image, place, val)
                else:
                    sname = obj["syms"][r_sym]["name"]
                    raise ValueError(f"{obj['label']}: Unsupported i386 relocation type {r_type} for '{sname}'")

    # Write actual .rel.dyn entries
    for idx, (r_off, r_type) in enumerate(dyn_rel_entries):
        struct.pack_into("<II", image, rel_dyn_vaddr + idx * 8, r_off, r_type)
    actual_rel_sz = len(dyn_rel_entries) * 8

    # Write .dynamic table
    dyn_entries = [
        (DT_REL,    rel_dyn_vaddr),
        (DT_RELSZ,  actual_rel_sz),
        (DT_RELENT, 8),
        (DT_NULL,   0),
    ]
    for idx, (tag, val) in enumerate(dyn_entries):
        struct.pack_into("<II", image, dyn_vaddr + idx * 8, tag, val)

    # Resolve entry symbol
    if entry_name in global_syms:
        entry_va = global_syms[entry_name][1]
    else:
        entry_va = None
        for oi, obj in enumerate(objs):
            for sym in obj["syms"]:
                if sym["name"] == entry_name and (oi, sym["shndx"]) in sec_vaddr:
                    entry_va = sec_vaddr[(oi, sym["shndx"])] + sym["value"]
                    break
            if entry_va is not None:
                break
    if entry_va is None:
        raise ValueError(f"Entry symbol '{entry_name}' not found")

    # Write ELF32 header (52 bytes)
    e_ident = b"\x7fELF\x01\x01\x01\x00" + b"\x00" * 8
    ehdr = e_ident + struct.pack(
        "<HHIIIIIHHHHHH",
        ET_DYN, EM_386, 1,
        entry_va,
        52, 0, 0, 52, 32, 2, 0, 0, 0,
    )
    image[0:52] = ehdr

    ph0 = struct.pack("<IIIIIIII", PT_LOAD, 0, 0, 0, filesz_end, memsz_end, PF_R | PF_W | PF_X, 0x1000)
    ph1 = struct.pack("<IIIIIIII", PT_DYNAMIC, dyn_vaddr, dyn_vaddr, dyn_vaddr, dyn_size, dyn_size, PF_R | PF_W, 4)
    image[52:84] = ph0
    image[84:116] = ph1

    print(f"  ELF32 ET_DYN PIE: objs={len(objs)}, entry=0x{entry_va:X}, filesz={filesz_end}, memsz={memsz_end}, relocs={len(dyn_rel_entries)}")
    return bytes(image)


def wrap_hxa1(raw_bin: bytes, entry_off: int, bss_sz: int, relocs=None) -> bytes:
    relocs = relocs or []
    rel_off = 32 + len(raw_bin)
    hdr = struct.pack("<4sIIIIIII", b"HXA1", entry_off, len(raw_bin), bss_sz, rel_off, len(relocs), 0, 0)
    rel_bytes = b"".join(struct.pack("<I", r) for r in relocs)
    return hdr + raw_bin + rel_bytes


def build_hpk(payload: bytes, args) -> bytes:
    # Enforce HackOS runtime limits (dynamic KVMM: 8 MB raw, 4 MB compressed .hpk)
    max_raw = 8388608
    if len(payload) > max_raw:
        raise ValueError(f"{args.name}: uncompressed payload {len(payload)} B exceeds {args.type.upper()} limit {max_raw} B")

    raw_sha = hashlib.sha256(payload).digest()
    flags = HPK_F_GUI if args.type == "gui" else HPK_F_CLI
    flags |= HPK_F_ELF32 if (args.elf or args.elf_obj) else HPK_F_HXA1
    if getattr(args, "kmod", False):
        flags |= HPK_F_KMOD

    comp = lz4_compress(payload)
    if lz4_decompress(comp, len(payload)) != payload:
        raise RuntimeError("HLZ4 round-trip mismatch!")

    if len(comp) < len(payload):
        body = comp
        flags |= HPK_F_HLZ4
    else:
        body = payload

    if len(body) + 128 > 4194304:
        raise ValueError(f"{args.name}: compressed .hpk {len(body) + 128} B exceeds 4 MB limit (PKG_DL_DYN_SZ)")

    name_b = args.name.encode("ascii")[:23].ljust(24, b"\x00")
    title_b = (args.title or args.name).encode("ascii")[:31].ljust(32, b"\x00")
    ver_b = args.version.encode("ascii")[:11].ljust(12, b"\x00")

    hdr = struct.pack(
        "<4sHHI24s32s12sII32sHHHH",
        b"HPK1", 1, int(getattr(args, "abi", 1)), flags,
        name_b, title_b, ver_b,
        len(payload), len(body), raw_sha,
        args.min_w, args.min_h, args.def_w, args.def_h,
    )
    assert len(hdr) == 128
    return hdr + body


def generate_repo(repo_dir: str):
    import json
    root_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    pkg_root = os.path.join(root_dir, "packages")
    meta_map = {}
    if os.path.isdir(pkg_root):
        for entry in os.listdir(pkg_root):
            pj = os.path.join(pkg_root, entry, "pkg.json")
            if os.path.isfile(pj):
                try:
                    m = json.load(open(pj, "r", encoding="utf-8"))
                    meta_map[m.get("name", entry)] = m
                except Exception:
                    pass

    lines = ["# HackOS 95 Package Repository Index (auto-generated by tools/mkhpk.py)"]
    pkgs = []
    for fname in sorted(os.listdir(repo_dir)):
        if not fname.endswith(".hpk"):
            continue
        path = os.path.join(repo_dir, fname)
        data = open(path, "rb").read()
        if len(data) < 128 or data[:4] != b"HPK1":
            continue
        _, _, _, flags, name_b, title_b, ver_b, raw_sz, _, _, _, _, _, _ = struct.unpack_from(
            "<4sHHI24s32s12sII32sHHHH", data, 0
        )
        name = name_b.split(b"\x00", 1)[0].decode("ascii", "replace")
        title = title_b.split(b"\x00", 1)[0].decode("ascii", "replace")
        ver = ver_b.split(b"\x00", 1)[0].decode("ascii", "replace")
        ptype = "gui" if (flags & HPK_F_GUI) else "cli"
        fmt = "ELF32" if (flags & HPK_F_ELF32) else "HXA1"
        sha = hashlib.sha256(data).hexdigest()
        m = meta_map.get(name, {})
        summary = (m.get("summary") or f"{fmt} package").replace("|", "/").replace("\n", " ")[:90]
        lic = m.get("license", "")
        lines.append(f"{name}|{ver}|{ptype}|{len(data)}|{sha}|{fname}|{title}|{summary}")
        pkgs.append({"name": name, "title": title, "ver": ver, "type": ptype.upper(), "fmt": fmt,
                     "size": len(data), "raw": raw_sz, "sha": sha, "file": fname,
                     "summary": summary, "license": lic})

    out_path = os.path.join(repo_dir, "repo.txt")
    with open(out_path, "w", encoding="ascii", newline="\n") as f:
        f.write("\n".join(lines) + "\n")

    rows = "\n".join(
        f"<tr><td><b>{html.escape(p['name'])}</b></td><td>{html.escape(p['title'])}</td>"
        f"<td>{p['ver']}</td><td>{p['type']}</td><td>{html.escape(p['license'] or p['fmt'])}</td>"
        f"<td>{p['size'] // 1024 or 1} KB</td><td>{html.escape(p['summary'])}</td>"
        f"<td><code>hpkg install {html.escape(p['name'])}</code></td>"
        f"<td><a href='{html.escape(p['file'])}'>.hpk</a></td></tr>"
        for p in pkgs
    )
    index_html = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>HackOS Package Repository</title>
<style>
  body {{ background:#0d1117; color:#dce4ee; font-family:ui-monospace,Consolas,monospace; padding:28px; max-width:1180px; margin:auto; }}
  h1 {{ color:#38bdf8; border-bottom:1px solid #26303f; padding-bottom:10px; font-weight:600; }}
  code {{ background:#161b22; color:#7dd3fc; padding:2px 6px; border:1px solid #26303f; border-radius:3px; }}
  pre code {{ display:inline-block; padding:10px 14px; }}
  table {{ width:100%; border-collapse:collapse; margin-top:18px; font-size:13px; }}
  th, td {{ border:1px solid #26303f; padding:8px 10px; text-align:left; }}
  th {{ background:#161b22; color:#38bdf8; }}
  tr:nth-child(even) {{ background:#0f131a; }}
  a {{ color:#38bdf8; text-decoration:none; }}
  a:hover {{ text-decoration:underline; }}
</style>
</head>
<body>
<h1>HackOS Package Repository</h1>
<p>Direct native installation on IBM ThinkPad X41 Tablet (HackOS Terminal):</p>
<pre><code>hpkg update
hpkg search
hpkg install lua</code></pre>
<p>Raw index: <a href="repo.txt">repo.txt</a> ({len(pkgs)} packages)</p>
<table>
  <tr><th>Package</th><th>Title</th><th>Version</th><th>Type</th><th>License</th><th>Size</th><th>Summary</th><th>Install</th><th>File</th></tr>
  {rows}
</table>
</body>
</html>
"""
    html_path = os.path.join(repo_dir, "index.html")
    with open(html_path, "w", encoding="utf-8", newline="\n") as f:
        f.write(index_html)
    print(f"Generated {out_path} and {html_path} ({len(pkgs)} packages)")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--elf-obj", nargs="+", help="One or more 32-bit ET_REL ELF objects to link as ET_DYN PIE")
    p.add_argument("--elf", help="Pre-linked ELF32 (ET_DYN/ET_EXEC)")
    p.add_argument("--hxa", help="Flat binary to wrap as HXA1")
    p.add_argument("--entry", default="app_init", help="Entry symbol name for --elf-obj")
    p.add_argument("--entry-off", type=int, default=0, help="Entry offset for --hxa")
    p.add_argument("--bss", type=int, default=0, help="BSS bytes for --hxa")
    p.add_argument("--name", default="app")
    p.add_argument("--title", default="")
    p.add_argument("--version", default="1.0.0")
    p.add_argument("--type", choices=["gui", "cli"], default="gui")
    p.add_argument("--abi", type=int, default=1, help="Minimum HackABI version required (default 1)")
    p.add_argument("--kmod", action="store_true", help="Mark package as Ring-0 kernel module (HPK_F_KMOD)")
    p.add_argument("--min-w", type=int, default=280)
    p.add_argument("--min-h", type=int, default=200)
    p.add_argument("--def-w", type=int, default=400)
    p.add_argument("--def-h", type=int, default=320)
    p.add_argument("--summary", default="")
    p.add_argument("-o", "--output", help="Output .hpk path")
    p.add_argument("--repo", help="Generate repo.txt + index.html for directory")
    args = p.parse_args()

    if args.repo:
        generate_repo(args.repo)
        return

    if not args.output:
        p.error("-o/--output is required")

    if args.elf_obj:
        obj_list = [(path, open(path, "rb").read()) for path in args.elf_obj]
        raw = link_elf32_pie(obj_list, args.entry)
    elif args.elf:
        raw = open(args.elf, "rb").read()
    elif args.hxa:
        raw = wrap_hxa1(open(args.hxa, "rb").read(), args.entry_off, args.bss)
    else:
        p.error("Specify one of --elf-obj, --elf, or --hxa")

    hpk = build_hpk(raw, args)
    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "wb") as f:
        f.write(hpk)
    print(f"Wrote {args.output}: raw={len(raw)} B, hpk={len(hpk)} B ({len(hpk) - 128} B payload)")


if __name__ == "__main__":
    main()
