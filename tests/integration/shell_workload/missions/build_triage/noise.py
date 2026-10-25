import sys

line = (f"{sys.argv[1]} normal build progress " + "." * 200 + "\n").encode()
remaining = 10 * 1024 * 1024
while remaining:
    chunk = (line * 256)[:remaining]
    sys.stdout.buffer.write(chunk)
    remaining -= len(chunk)
