"""Extract a ZIP into an empty, private directory; Linux installation is no-replace."""

import ctypes
import os
from pathlib import Path
import shutil
import stat
import sys
import zipfile

LIMIT = 256 * 1024 * 1024


def extract(archive, staging):
    with zipfile.ZipFile(archive) as source:
        entries = {}
        size = 0
        for member in source.infolist():
            name = member.orig_filename
            parts = tuple(name.rstrip('/').split('/'))
            if ('\x00' in name or '\\' in name or ':' in parts[0]
                    or any(p in ('', '.', '..') for p in parts)):
                raise ValueError(f'unsafe entry: {name!r}')
            kind = stat.S_IFMT(member.external_attr >> 16)
            if kind not in (0, stat.S_IFDIR if member.is_dir() else stat.S_IFREG):
                raise ValueError(f'non-regular entry: {name!r}')
            if parts in entries:
                raise ValueError(f'duplicate entry: {name!r}')
            entries[parts] = member
            size += member.file_size
            if size > LIMIT:
                raise ValueError('uncompressed ZIP exceeds 256 MiB')
        for parts in entries:
            for i in range(1, len(parts)):
                if parts[:i] in entries and not entries[parts[:i]].is_dir():
                    raise ValueError(f'file used as directory: {parts[:i]!r}')
        for parts, member in entries.items():
            target = Path(staging).joinpath(*parts)
            if member.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with source.open(member) as content, target.open('xb') as output:
                    shutil.copyfileobj(content, output)


def install(staging, final):
    rename = ctypes.CDLL(None, use_errno=True).renameat2
    rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    if rename(-100, os.fsencode(staging), -100, os.fsencode(final), 1):
        raise OSError(ctypes.get_errno(), os.strerror(ctypes.get_errno()), final)


if __name__ == '__main__':
    try:
        if sys.argv[1] == '--install':
            install(*sys.argv[2:])
        else:
            extract(*sys.argv[1:])
    except (OSError, ValueError, RuntimeError, zipfile.BadZipFile, AttributeError) as error:
        sys.exit(str(error))
