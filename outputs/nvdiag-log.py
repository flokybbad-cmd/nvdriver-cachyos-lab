"""Persist each diagnostic output chunk before displaying it on the console."""
import os
import sys
from pathlib import Path


def write_all(fd, data):
    while data:
        written = os.write(fd, data)
        data = data[written:]


path = Path(sys.argv[1])
with path.open("ab", buffering=0) as log:
    directory = os.open(path.parent, os.O_DIRECTORY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)
    while chunk := os.read(0, 65536):
        write_all(log.fileno(), chunk)
        os.fdatasync(log.fileno())
        write_all(1, chunk)
