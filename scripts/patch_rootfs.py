#!/usr/bin/env python3
"""Edit a stock unsquashfs -pf pseudo file: rename/replace/add entries in the header,
leaving the compressed data block untouched."""
import sys


def main():
    if len(sys.argv) != 8:
        sys.exit(
            'Usage: patch_rootfs.py <stock.pf> <out.pf> <dropbearmulti> '
            '<telemetry-http> <rc36> <inetd.conf> <services>'
        )

    src, dst, multi, telemetry, rc36, inetd_conf, services = sys.argv[1:8]
    with open(src, 'rb') as f:
        d = f.read()

    marker = b'# START OF DATA - DO NOT MODIFY\n'
    idx = d.index(marker)
    header, data = d[:idx].decode(), d[idx:]

    lines = header.splitlines()
    names = {line.split(' ', 1)[0] for line in lines if line and not line.startswith('#')}
    if 'bin/dropbearmulti' in names:
        sys.exit('ERROR: input rootfs already contains bin/dropbearmulti')

    ts = '1663932979'
    out = []
    seen = set()

    for line in lines:
        name = line.split(' ', 1)[0]
        if name == 'bin/dropbear':
            out.append(line.replace('bin/dropbear ', 'bin/dropbear-0.48 ', 1))
            out.append(f'bin/dropbearmulti F {ts} 755 0 0 cat {multi}')
            for link in ('dropbear', 'dropbearkey', 'scp'):
                out.append(f'bin/{link} S {ts} 777 0 0 dropbearmulti')
            out.append(f'bin/telemetry-http F {ts} 755 0 0 cat {telemetry}')
            seen.add(name)
            continue
        if name == 'etc/inetd.conf':
            mode = line.split()[3]
            out.append(f'{name} F {ts} {mode} 0 0 cat {inetd_conf}')
            seen.add(name)
            continue
        if name == 'etc/services':
            mode = line.split()[3]
            out.append(f'{name} F {ts} {mode} 0 0 cat {services}')
            seen.add(name)
            continue
        if name == 'etc/init.d/rc36':
            # Replace if present (will be emitted right after rc34)
            continue
        if name == 'etc/init.d/rc34':
            out.append(line)
            out.append(f'etc/init.d/rc36 F {ts} 755 0 0 cat {rc36}')
            seen.add(name)
            continue
        out.append(line)

    required = {'bin/dropbear', 'etc/inetd.conf', 'etc/services', 'etc/init.d/rc34'}
    missing = required - seen
    if missing:
        sys.exit(f'ERROR: expected stock entries not found in rootfs: {sorted(missing)}')

    with open(dst, 'wb') as f:
        f.write(('\n'.join(out) + '\n').encode() + data)


if __name__ == '__main__':
    main()
